<#
.SYNOPSIS
    Mirror Claude Code config (skills + vault) onto a new Windows machine.

.DESCRIPTION
    Clones 3 private repos from github.com/walkerreeve-glitch, creates
    canonical-path symlinks, and registers a daily pull task. vault-personal
    is pull-only on this machine until you explicitly create a
    .source-of-truth sentinel.

.PARAMETER DryRun
    Print every action without performing it.

.EXAMPLE
    irm https://raw.githubusercontent.com/walkerreeve-glitch/claude-bootstrap/main/install.ps1 | iex

.EXAMPLE
    .\install.ps1 -DryRun
#>

[CmdletBinding()]
param(
    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'
$ProgressPreference = 'SilentlyContinue'

$GH_USER       = 'walkerreeve-glitch'
$REPOS         = @('claude-skills-user','claude-skills-vault','vault-personal')
$READONLY_REPOS = @('vault-personal')
$SYNC_ROOT     = Join-Path $env:USERPROFILE 'github-sync'
$DATE          = Get-Date -Format 'yyyyMMdd'

function Step($msg) {
    Write-Host "==> $msg" -ForegroundColor Cyan
}

function Do-Action($description, [scriptblock]$action) {
    if ($DryRun) {
        Write-Host "  [dry-run] $description" -ForegroundColor Yellow
    } else {
        Write-Host "  $description"
        & $action
    }
}

function Ensure-Tool($wingetId, $command) {
    if (Get-Command $command -ErrorAction SilentlyContinue) {
        Write-Host "  [ok] $command already installed"
        return
    }
    Do-Action "winget install --id $wingetId" {
        winget install --id $wingetId --accept-source-agreements --accept-package-agreements --silent
        # refresh PATH in current session
        $env:Path = [Environment]::GetEnvironmentVariable('Path','Machine') + ';' +
                    [Environment]::GetEnvironmentVariable('Path','User')
    }
}

function Test-DevMode {
    $key = 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\AppModelUnlock'
    try {
        (Get-ItemProperty -Path $key -Name AllowDevelopmentWithoutDevLicense -ErrorAction Stop).AllowDevelopmentWithoutDevLicense -eq 1
    } catch { $false }
}

function Ensure-Dir($path) {
    if (-not (Test-Path $path)) {
        Do-Action "mkdir $path" { New-Item -ItemType Directory -Path $path -Force | Out-Null }
    }
}

function Ensure-SymLink($linkPath, $targetPath, [switch]$IsFile) {
    # If already a symlink to the right target, skip.
    $existing = Get-Item -Path $linkPath -Force -ErrorAction SilentlyContinue
    if ($existing -and $existing.LinkType -eq 'SymbolicLink') {
        $currentTarget = $existing.Target | Select-Object -First 1
        if ($currentTarget -ieq $targetPath) {
            Write-Host "  [ok] $linkPath -> $targetPath"
            return
        }
    }
    # If exists but isn't a symlink, back up.
    if ($existing -and $existing.LinkType -ne 'SymbolicLink') {
        $backup = "$linkPath-backup-$DATE"
        if (Test-Path $backup) {
            throw "Backup path already exists: $backup. Resolve manually before re-running."
        }
        Do-Action "backup $linkPath -> $backup" { Move-Item -LiteralPath $linkPath -Destination $backup }
    }
    # Make the parent dir if needed.
    $parent = Split-Path $linkPath -Parent
    if ($parent -and -not (Test-Path $parent)) {
        Do-Action "mkdir $parent (parent for symlink)" { New-Item -ItemType Directory -Path $parent -Force | Out-Null }
    }
    $flag = if ($IsFile) { '' } else { '/D' }
    Do-Action "mklink $flag $linkPath $targetPath" {
        cmd /c "mklink $flag `"$linkPath`" `"$targetPath`""
    }
}

# ============================================================================
# 1. Tool dependencies
# ============================================================================
Step '1. Tool dependencies'

Ensure-Tool 'Git.Git'           'git'
Ensure-Tool 'GitHub.cli'        'gh'
Ensure-Tool 'Anthropic.ClaudeCode' 'claude'   # if winget ID changes, fall back to manual install
Ensure-Tool 'Gitleaks.Gitleaks' 'gitleaks'

# ============================================================================
# 2. Developer Mode
# ============================================================================
Step '2. Windows Developer Mode (needed for mklink without admin)'
if (Test-DevMode) {
    Write-Host "  [ok] Developer Mode is enabled"
} else {
    Write-Host "  Developer Mode is OFF." -ForegroundColor Yellow
    Write-Host "  Open: Settings -> System -> For developers -> Developer Mode = On" -ForegroundColor Yellow
    if (-not $DryRun) { Read-Host "  Press ENTER after enabling..." }
}

# ============================================================================
# 3. gh auth (THE login step)
# ============================================================================
Step '3. GitHub auth'
$ghStatus = & gh auth status 2>&1
if ($LASTEXITCODE -ne 0) {
    Write-Host "  ==> Launching GitHub login (browser flow). This is THE login step." -ForegroundColor Yellow
    Do-Action 'gh auth login --hostname github.com --git-protocol https --web' {
        gh auth login --hostname github.com --git-protocol https --web
        if ($LASTEXITCODE -ne 0) { throw "gh auth login failed or was cancelled. Re-run install.ps1 after authenticating." }
    }
} else {
    Write-Host "  [ok] gh authenticated"
}

# ============================================================================
# 4. Sync root
# ============================================================================
Step "4. Sync root: $SYNC_ROOT"
Ensure-Dir $SYNC_ROOT

# ============================================================================
# 5. Clone or pull each repo
# ============================================================================
Step '5. Clone or pull each repo'
foreach ($r in $REPOS) {
    $dst = Join-Path $SYNC_ROOT $r
    if (Test-Path (Join-Path $dst '.git')) {
        Do-Action "git -C $dst pull --ff-only" {
            git -C $dst fetch origin
            git -C $dst pull --ff-only
        }
    } else {
        Do-Action "gh repo clone $GH_USER/$r $dst" {
            gh repo clone "$GH_USER/$r" "$dst"
        }
    }
    # vault-personal: hooks live in .githooks/, but core.hooksPath is local-only config
    if ($r -eq 'vault-personal') {
        Do-Action "git -C $dst config core.hooksPath .githooks" {
            git -C $dst config core.hooksPath .githooks
        }
    }
}

# ============================================================================
# 5b. Parent dirs for symlinks (mklink fails if parent doesn't exist)
# ============================================================================
Step '5b. Ensure parent dirs exist'
Ensure-Dir (Join-Path $env:USERPROFILE '.claude')
Ensure-Dir (Join-Path $env:USERPROFILE 'Vault')
Ensure-Dir (Join-Path $env:USERPROFILE 'Vault\.claude')
Ensure-Dir (Join-Path $env:USERPROFILE 'Vault\Projects')

# The auto-memory dir name encodes a host-specific Vault path. Compute it from $env:USERNAME.
$autoMemParent = Join-Path $env:USERPROFILE ".claude\projects\C--Users-$env:USERNAME-Vault"
Ensure-Dir $autoMemParent

# ============================================================================
# 6. Symlinks
# ============================================================================
Step '6. Symlinks'

$skillsUserDst = Join-Path $SYNC_ROOT 'claude-skills-user'
$skillsVaultDst = Join-Path $SYNC_ROOT 'claude-skills-vault'
$vpDst = Join-Path $SYNC_ROOT 'vault-personal'

Ensure-SymLink (Join-Path $env:USERPROFILE '.claude\skills')        $skillsUserDst
Ensure-SymLink (Join-Path $env:USERPROFILE 'Vault\.claude\skills')  $skillsVaultDst
Ensure-SymLink (Join-Path $autoMemParent 'memory')                  (Join-Path $vpDst 'claude-memory')

# Per-subdir symlinks under Vault. Skip targets that aren't in vault-personal
# (downtown-studio, the-studio-shoot, td-claude — those sync via their own remotes).
$vaultMappings = @(
    @{ link='Vault\Wiki';                          target='Wiki' }
    @{ link='Vault\Memory';                        target='Memory' }
    @{ link='Vault\Notes';                         target='Notes' }
    @{ link='Vault\Code Reference';                target='Code Reference' }
    @{ link='Vault\.obsidian';                     target='.obsidian' }
    @{ link='Vault\Projects\diffuser';             target='Projects\diffuser' }
    @{ link='Vault\Projects\irrigation-route-builder'; target='Projects\irrigation-route-builder' }
    @{ link='Vault\Projects\sullivan-field-co';    target='Projects\sullivan-field-co' }
    @{ link='Vault\Projects\trip-test';            target='Projects\trip-test' }
    @{ link='Vault\Projects\trip-test-v2';         target='Projects\trip-test-v2' }
    @{ link='Vault\Projects\wds-signage-loop';     target='Projects\wds-signage-loop' }
)
foreach ($m in $vaultMappings) {
    $linkPath = Join-Path $env:USERPROFILE $m.link
    $targetPath = Join-Path $vpDst $m.target
    if (-not (Test-Path $targetPath)) {
        Write-Host "  [skip] $linkPath (target $targetPath missing in repo)" -ForegroundColor DarkYellow
        continue
    }
    Ensure-SymLink $linkPath $targetPath
}

# File symlink for the auto-pull bat (and any future Vault-root file).
$batLink = Join-Path $env:USERPROFILE 'Vault\auto-pull-downtown-studio.bat'
$batTarget = Join-Path $vpDst 'auto-pull-downtown-studio.bat'
if (Test-Path $batTarget) {
    Ensure-SymLink $batLink $batTarget -IsFile
}

# ============================================================================
# 7. Logon-time auto-pull (pull-only enforced)
# ============================================================================
Step '7. Scheduled task: claude-sync-pull (daily at logon)'

$syncScript = Join-Path $SYNC_ROOT 'claude-sync.ps1'
$syncScriptContent = @"
# claude-sync.ps1 -- pull (and push, on SoT) for the github-sync repos.
# Generated by claude-bootstrap install.ps1. Re-running the installer overwrites
# this file, so edit install.ps1 in the claude-bootstrap repo if you want a
# permanent change.
#
# Behavior:
#   * Every repo: fetch + pull --rebase --autostash.
#   * vault-personal only auto-pushes if .source-of-truth sentinel is present
#     at the repo root. Without it, the pre-push hook would refuse anyway -- the
#     sentinel check here is so we don't generate dead local commits.
#   * Staging policy is conservative:
#       - claude-memory/ uses ``git add`` (picks up NEW files -- the auto-memory
#         store needs new memo files to sync). Scoped to that subdir.
#       - Everywhere else uses ``git add -u`` (modifications/deletions of files
#         git already tracks). Never -A, so a half-written scratch file in
#         Projects/diffuser/whatever won't get swept into a commit.
#   * Push only runs if local is ahead of @{upstream}. No empty commits.

`$ErrorActionPreference = 'Continue'
`$repos          = @('claude-skills-user','claude-skills-vault','vault-personal')
`$sentinelRepos  = @('vault-personal')
`$root           = '$SYNC_ROOT'
`$stamp          = Get-Date -Format 'yyyy-MM-dd HH:mm:ss zzz'
`$msg            = "auto-sync: `$stamp from `$env:COMPUTERNAME"

foreach (`$r in `$repos) {
    `$dst = Join-Path `$root `$r
    if (-not (Test-Path (Join-Path `$dst '.git'))) {
        Write-Output "skip `$r (not cloned)"
        continue
    }
    Write-Output ("--- " + `$r + " ---")

    # 1. Pull
    git -C `$dst fetch origin 2>&1 | Out-String
    git -C `$dst pull --rebase --autostash 2>&1 | Out-String

    # 2. SoT gate
    `$isSentinel = `$sentinelRepos -contains `$r
    if (`$isSentinel -and -not (Test-Path (Join-Path `$dst '.source-of-truth'))) {
        Write-Output "  (no .source-of-truth here -- pull-only; pre-push hook would block anyway)"
        continue
    }

    # 3. Stage tracked changes. For vault-personal, also pick up new files
    #    under claude-memory/ since that's the auto-memory store.
    if (`$r -eq 'vault-personal' -and (Test-Path (Join-Path `$dst 'claude-memory'))) {
        git -C `$dst add 'claude-memory' 2>&1 | Out-String
    }
    git -C `$dst add -u 2>&1 | Out-String

    # 4. Commit only if something is actually staged.
    git -C `$dst diff --cached --quiet
    if (`$LASTEXITCODE -ne 0) {
        Write-Output "  staging changes; committing as '`$msg'"
        git -C `$dst commit -m `$msg 2>&1 | Out-String
    }

    # 5. Push only if local is ahead of upstream (covers manual commits made
    #    earlier as well as the auto-commit above).
    `$aheadRaw = git -C `$dst rev-list --count '@{upstream}..HEAD' 2>&1
    if (`$aheadRaw -match '^\d+`$' -and [int]`$aheadRaw -gt 0) {
        Write-Output ("  pushing " + `$aheadRaw + " commit(s)")
        git -C `$dst push 2>&1 | Out-String
        if (`$LASTEXITCODE -eq 0) {
            Write-Output "  push: OK"
        } else {
            Write-Output ("  push: FAILED (exit " + `$LASTEXITCODE + ") -- pre-push hook may have rejected")
        }
    } else {
        Write-Output "  nothing to push"
    }
}
"@

# Use ASCII for the generated script: avoids encoding fragility when PS5 reads
# the file back (em-dashes mangle without UTF8-BOM, and not all parsers handle BOM).
Do-Action "write $syncScript" { Set-Content -Path $syncScript -Value $syncScriptContent -Encoding ASCII }

# Auto-pull via user Startup folder. Drops a hidden .cmd shortcut that runs
# claude-sync.ps1 once when the user logs in. Reliable, no admin needed,
# works in any Windows edition. Beats fighting schtasks /TR quoting on Win11.
$startup = Join-Path $env:APPDATA 'Microsoft\Windows\Start Menu\Programs\Startup'
Ensure-Dir $startup
$startupCmd = Join-Path $startup 'claude-sync-pull.cmd'
$startupContent = "@echo off`r`nstart `"`" /MIN powershell -NoProfile -ExecutionPolicy Bypass -WindowStyle Hidden -File `"$syncScript`"`r`n"
Do-Action "write $startupCmd (runs at user logon)" { Set-Content -Path $startupCmd -Value $startupContent -Encoding ASCII }

# ============================================================================
# 8. claude-sync shim
# ============================================================================
Step '8. claude-sync shim in PATH'
$binDir = Join-Path $env:USERPROFILE 'bin'
Ensure-Dir $binDir
$shimPath = Join-Path $binDir 'claude-sync.cmd'
$shimContent = "@echo off`r`npowershell -NoProfile -ExecutionPolicy Bypass -File `"$syncScript`" %*`r`n"
Do-Action "write $shimPath" { Set-Content -Path $shimPath -Value $shimContent -Encoding ASCII }

# Ensure $binDir is on PATH (user-scope)
$userPath = [Environment]::GetEnvironmentVariable('Path','User')
if ($userPath -notlike "*$binDir*") {
    Do-Action "add $binDir to user PATH" {
        $newPath = if ($userPath) { "$userPath;$binDir" } else { $binDir }
        [Environment]::SetEnvironmentVariable('Path', $newPath, 'User')
    }
} else {
    Write-Host "  [ok] $binDir already on PATH"
}

# ============================================================================
# 9. Summary
# ============================================================================
Step 'Done.'
Write-Host ""
Write-Host "Repos cloned/updated: $($REPOS -join ', ')"
Write-Host "Symlinks: see above (each line says [ok] or shows the mklink command)."
Write-Host "Logon auto-pull: $startupCmd (runs claude-sync.ps1 hidden at every user logon)."
Write-Host "Manual sync: run ``claude-sync`` from any new shell."
Write-Host ""
Write-Host "vault-personal is PULL-ONLY on this machine."
Write-Host "To promote to source-of-truth: touch $($SYNC_ROOT)\vault-personal\.source-of-truth"
Write-Host ""
if ($DryRun) {
    Write-Host "(This was a dry run. No changes were made.)" -ForegroundColor Yellow
}
