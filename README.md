# claude-bootstrap

One-liner to mirror my Claude Code config onto a new machine.

## Windows

Run in PowerShell:

```powershell
irm https://raw.githubusercontent.com/walkerreeve-glitch/claude-bootstrap/main/install.ps1 | iex
```

Dry-run mode (preview without changes):

```powershell
& ([scriptblock]::Create((irm https://raw.githubusercontent.com/walkerreeve-glitch/claude-bootstrap/main/install.ps1))) -DryRun
```

## macOS / Linux

```bash
curl -fsSL https://raw.githubusercontent.com/walkerreeve-glitch/claude-bootstrap/main/install.sh | bash
```

Dry-run:

```bash
curl -fsSL https://raw.githubusercontent.com/walkerreeve-glitch/claude-bootstrap/main/install.sh | bash -s -- --dry-run
```

## What it installs

- Git, GitHub CLI, gitleaks (via winget on Windows / Homebrew on macOS). Claude Code is installed via winget on Windows; on macOS it's pointed to the official installer.
- Clones three private repos from `walkerreeve-glitch`: `claude-skills-user`, `claude-skills-vault`, `vault-personal`.
- Creates canonical-path symlinks so `~/.claude/skills`, `~/Vault/.claude/skills`, and `~/Vault/<subdirs>` resolve into the repo working copies.
- Sets `core.hooksPath .githooks` on `vault-personal` so its `pre-commit` (5MB image filter) and `pre-push` (sentinel check) hooks run.
- Drops a `claude-sync-pull.cmd` shortcut in the Windows Startup folder (no admin needed) — or a launchd job on macOS / cron entry on Linux — that runs `git pull --ff-only` on all three repos at logon.
- Drops a `claude-sync` shim in `~/bin` so manual pulls are one command from any shell.

`vault-personal` is **pull-only** on every machine except the one with a `.source-of-truth` sentinel file at the repo root. The `pre-push` hook in the repo refuses pushes from clones without it.

## After install

Run `claude-sync` anytime to pull all three repos manually.

## Undo

Symlinks: remove them with `cmd /c rmdir <link>` on Windows or `unlink <link>` on macOS/Linux. The backups created during the initial install live at `<original-path>-backup-<yyyyMMdd>` — rename them back if you want the originals returned.

Logon auto-pull: delete `%APPDATA%\Microsoft\Windows\Start Menu\Programs\Startup\claude-sync-pull.cmd` (Windows). On macOS, `launchctl bootout gui/$(id -u) ~/Library/LaunchAgents/com.walkerreeve-glitch.claude-sync.plist` then delete the plist. On Linux, remove the cron entry: `crontab -e`.

Cloned repos: `rmdir /S /Q %USERPROFILE%\github-sync` (Windows) or `rm -rf ~/github-sync` (macOS/Linux).

## Promote a machine to source-of-truth

Only one machine should be authoritative for memory at a time. To switch:

```cmd
type nul > %USERPROFILE%\github-sync\vault-personal\.source-of-truth
```

(or `touch ~/github-sync/vault-personal/.source-of-truth` on macOS/Linux)

Make sure the previous source-of-truth machine has the sentinel **deleted** before you do this on the new one.
