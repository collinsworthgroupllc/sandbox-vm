#!/bin/bash
# Claude Code for sb-agent, with the native installer: lives in ~/.local and updates itself in the
# background. Safe to rerun: skips the install if Claude Code is already there.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run, if CLAUDE=true in /etc/sb-dev-tools.conf.
# To run it by hand, as sb-agent: /usr/local/lib/sandbox-vm/dev-tools-claude.sh
# The installer picks the build for this CPU (x86_64 or arm64).
# The Claude desktop app only comes as a system package, so dev-tools-system.sh installs it (as
# root) when CLAUDE=true.
# Claude Code's sandbox dependencies (bubblewrap, socat, AppArmor profile) are in system-setup.sh.

set -euo pipefail

# ShellCheck checks vm/tool-set-lib.sh as part of this script (.shellcheckrc lets it follow this)
# shellcheck source-path=SCRIPTDIR source=vm/tool-set-lib.sh disable=SC1091
. "$(dirname "$0")/tool-set-lib.sh"

require_sb_agent "AI agents"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

if ! command -v curl >/dev/null; then
    echo "Error: 'curl' not found. As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
    exit 1
fi

# --- Claude Code ---
echo "== Claude Code"
if [ -x "$HOME/.local/bin/claude" ]; then
    echo "Claude Code is installed ($("$HOME/.local/bin/claude" --version 2>/dev/null || echo "version unknown")); it updates itself"
else
    # Saved first, not piped to bash: a download that stops partway doesn't run
    curl -fsSL -o "$WORK_DIR/install.sh" https://claude.ai/install.sh
    bash "$WORK_DIR/install.sh"
fi
confirm_installed "Claude Code" "$HOME/.local/bin/claude"

# --- Shell environment ---
# The installer puts claude in ~/.local/bin. ~/.profile only adds that to PATH if it existed at
# login, which it doesn't on the first login, so add it here. Rewritten on every run; placed before
# dev-tools-android.sh's block, which must stay last (SDKMAN).
echo "== Environment in ~/.bashrc"
bashrc_block "sb dev-tools claude" \
    "case \":\$PATH:\" in *\":\$HOME/.local/bin:\"*) ;; *) export PATH=\"\$HOME/.local/bin:\$PATH\" ;; esac"

# --- Claude desktop app ---
# Only sb-agent can run it (dev-tools-system.sh restricts its folder to sb-agent)
if [ -x /usr/bin/claude-desktop ]; then
    echo "The Claude desktop app is installed for sb-agent (sb-admin updates it with apt)"
else
    echo "Note: the Claude desktop app isn't installed. As sb-admin, run:"
    echo "  sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
fi

record_stamp

echo ""
echo "Claude Code is installed. Open a new terminal and run: claude"
