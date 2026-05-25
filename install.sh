#!/usr/bin/env bash
# claude-bootstrap install.sh — macOS/Linux equivalent of install.ps1.
# Tested less than the Windows path; report issues at the repo.

set -euo pipefail

DRY_RUN=0
if [ "${1:-}" = "--dry-run" ] || [ "${1:-}" = "-n" ]; then
    DRY_RUN=1
fi

GH_USER='walkerreeve-glitch'
REPOS=(claude-skills-user claude-skills-vault vault-personal)
READONLY_REPOS=(vault-personal)
SYNC_ROOT="$HOME/github-sync"
DATE=$(date +%Y%m%d)

step()   { printf '\n\033[36m==> %s\033[0m\n' "$*"; }
action() {
    local desc="$1"; shift
    if [ "$DRY_RUN" -eq 1 ]; then
        printf '  \033[33m[dry-run]\033[0m %s\n' "$desc"
    else
        printf '  %s\n' "$desc"
        "$@"
    fi
}

ensure_tool() {
    local brew_pkg="$1" cmd="$2"
    if command -v "$cmd" >/dev/null 2>&1; then
        printf '  [ok] %s already installed\n' "$cmd"
        return
    fi
    if ! command -v brew >/dev/null 2>&1; then
        echo "  ERROR: Homebrew required but not installed. Install: https://brew.sh" >&2
        exit 1
    fi
    action "brew install $brew_pkg" brew install "$brew_pkg"
}

ensure_dir() {
    local p="$1"
    [ -d "$p" ] || action "mkdir -p $p" mkdir -p "$p"
}

ensure_symlink() {
    local link="$1" target="$2"
    if [ -L "$link" ]; then
        if [ "$(readlink -f "$link")" = "$(readlink -f "$target")" ]; then
            printf '  [ok] %s -> %s\n' "$link" "$target"
            return
        fi
    fi
    if [ -e "$link" ] && [ ! -L "$link" ]; then
        local backup="${link}-backup-${DATE}"
        [ -e "$backup" ] && { echo "  ERROR: backup exists: $backup" >&2; exit 1; }
        action "backup $link -> $backup" mv "$link" "$backup"
    fi
    local parent
    parent=$(dirname "$link")
    [ -d "$parent" ] || ensure_dir "$parent"
    action "ln -s $target $link" ln -s "$target" "$link"
}

# 1. Tools
step '1. Tool dependencies'
ensure_tool git git
ensure_tool gh gh
ensure_tool gitleaks gitleaks
# Claude Code install on macOS: separate (no official brew formula at the time of this script).
# Fall back to the official installer if not present.
if ! command -v claude >/dev/null 2>&1; then
    echo "  Claude Code not detected. Install separately: https://docs.claude.com/en/docs/claude-code/setup"
fi

# 2. gh auth
step '2. GitHub auth'
if ! gh auth status >/dev/null 2>&1; then
    echo '  ==> Launching GitHub login (browser flow). This is THE login step.'
    action 'gh auth login (https, web)' gh auth login --hostname github.com --git-protocol https --web
else
    echo '  [ok] gh authenticated'
fi

# 3. Sync root
step "3. Sync root: $SYNC_ROOT"
ensure_dir "$SYNC_ROOT"

# 4. Clone or pull
step '4. Clone or pull each repo'
for r in "${REPOS[@]}"; do
    dst="$SYNC_ROOT/$r"
    if [ -d "$dst/.git" ]; then
        action "git -C $dst pull --ff-only" bash -c "git -C '$dst' fetch origin && git -C '$dst' pull --ff-only"
    else
        action "gh repo clone $GH_USER/$r $dst" gh repo clone "$GH_USER/$r" "$dst"
    fi
    if [ "$r" = 'vault-personal' ]; then
        action "git -C $dst config core.hooksPath .githooks" git -C "$dst" config core.hooksPath .githooks
    fi
done

# 5. Parent dirs
step '5. Ensure parent dirs exist'
ensure_dir "$HOME/.claude"
ensure_dir "$HOME/Vault"
ensure_dir "$HOME/Vault/.claude"
ensure_dir "$HOME/Vault/Projects"
auto_mem_parent="$HOME/.claude/projects/-Users-$USER-Vault"   # macOS encoding pattern
ensure_dir "$auto_mem_parent"

# 6. Symlinks
step '6. Symlinks'
ensure_symlink "$HOME/.claude/skills"           "$SYNC_ROOT/claude-skills-user"
ensure_symlink "$HOME/Vault/.claude/skills"     "$SYNC_ROOT/claude-skills-vault"
ensure_symlink "$auto_mem_parent/memory"        "$SYNC_ROOT/vault-personal/claude-memory"

vault_subdirs=(Wiki Memory Notes 'Code Reference' .obsidian \
               Projects/diffuser Projects/irrigation-route-builder Projects/sullivan-field-co \
               Projects/trip-test Projects/trip-test-v2 Projects/wds-signage-loop)
for sub in "${vault_subdirs[@]}"; do
    target="$SYNC_ROOT/vault-personal/$sub"
    [ -e "$target" ] || { printf '  [skip] %s (target missing in repo)\n' "$sub"; continue; }
    ensure_symlink "$HOME/Vault/$sub" "$target"
done

# Single-file symlink
bat_target="$SYNC_ROOT/vault-personal/auto-pull-downtown-studio.bat"
[ -e "$bat_target" ] && ensure_symlink "$HOME/Vault/auto-pull-downtown-studio.bat" "$bat_target"

# 7. Daily pull via launchd (macOS) or cron (Linux)
step '7. Daily pull job'
sync_script="$SYNC_ROOT/claude-sync.sh"
cat > "$sync_script" <<'SYNCSH'
#!/usr/bin/env bash
# claude-sync.sh — auto-generated. vault-personal is pull-only on this machine.
set -e
SYNC_ROOT="$HOME/github-sync"
for r in claude-skills-user claude-skills-vault vault-personal; do
    dst="$SYNC_ROOT/$r"
    [ -d "$dst/.git" ] || continue
    echo "--- $r ---"
    git -C "$dst" fetch origin
    git -C "$dst" pull --ff-only
done
SYNCSH
chmod +x "$sync_script"

if [ "$(uname)" = 'Darwin' ]; then
    plist="$HOME/Library/LaunchAgents/com.walkerreeve-glitch.claude-sync.plist"
    cat > "$plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>Label</key><string>com.walkerreeve-glitch.claude-sync</string>
  <key>ProgramArguments</key><array><string>$sync_script</string></array>
  <key>StartCalendarInterval</key><dict><key>Hour</key><integer>9</integer><key>Minute</key><integer>0</integer></dict>
  <key>RunAtLoad</key><false/>
</dict></plist>
PLIST
    action "launchctl bootstrap $plist" launchctl bootstrap gui/$(id -u) "$plist" 2>/dev/null || true
else
    # Linux: cron
    action 'cron entry for claude-sync' bash -c "(crontab -l 2>/dev/null | grep -v claude-sync.sh ; echo '0 9 * * * $sync_script >> $HOME/.claude-sync.log 2>&1') | crontab -"
fi

# 8. claude-sync shim
step '8. claude-sync shim in PATH'
bin_dir="$HOME/bin"
ensure_dir "$bin_dir"
shim="$bin_dir/claude-sync"
action "write $shim" bash -c "ln -sfn '$sync_script' '$shim'"
case ":$PATH:" in
    *":$bin_dir:"*) echo "  [ok] $bin_dir on PATH" ;;
    *) echo "  Add $bin_dir to your PATH (e.g. add 'export PATH=\"\$HOME/bin:\$PATH\"' to your shell rc)" ;;
esac

# 9. Summary
step 'Done.'
echo "Repos cloned/updated: ${REPOS[*]}"
echo "Manual sync: run 'claude-sync' from any new shell."
echo "vault-personal is PULL-ONLY here. To promote to source-of-truth:"
echo "  touch $SYNC_ROOT/vault-personal/.source-of-truth"
if [ "$DRY_RUN" -eq 1 ]; then
    echo "(This was a dry run. No changes were made.)"
fi
