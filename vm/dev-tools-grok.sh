#!/bin/bash
# Grok Build, xAI's coding agent CLI (grok), for sb-agent, installed in ~/.grok (no sudo) with the
# official installer. It updates itself. Safe to rerun: skips the install if grok is already there.
# Only the CLI: the "Grok Build Desktop" apps around are unofficial, so none is installed.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run, if GROK=true in /etc/sb-dev-tools.conf.
# To run it by hand, as sb-agent: /usr/local/lib/sandbox-vm/dev-tools-grok.sh
# The installer picks the build for this CPU (x86_64 or arm64).
# Grok's optional sandbox (grok --sandbox workspace) uses Landlock, plus bubblewrap (set up in
# system-setup.sh) to keep its own settings read-only.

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

# --- Grok Build ---
echo "== Grok Build"
GROK_BIN="$HOME/.grok/bin"
if [ -x "$GROK_BIN/grok" ]; then
    echo "Grok Build is installed ($("$GROK_BIN/grok" --version 2>/dev/null || echo "version unknown")); it updates itself"
else
    curl -fsSL -o "$WORK_DIR/install.sh" https://x.ai/cli/install.sh
    # The installer puts grok (and the same binary as 'agent') in ~/.grok/bin. With that already on
    # PATH and SHELL not bash, it doesn't also link them into ~/.local/bin or append a PATH block to
    # ~/.bashrc, which would land after dev-tools-android.sh's block; the block below does that.
    PATH="$GROK_BIN:$PATH" SHELL=/bin/sh bash "$WORK_DIR/install.sh"
fi
confirm_installed "Grok Build" "$GROK_BIN/grok"
# Also in ~/.local/bin, which ~/.profile puts on the desktop session's PATH (from the next login), so
# editors started from the menu find it (e.g. for ACP: grok agent stdio). Not 'agent'; see below.
mkdir -p "$HOME/.local/bin"
ln -sfn "$GROK_BIN/grok" "$HOME/.local/bin/grok"

# --- Shell environment ---
# ~/.grok/bin goes at the end of PATH, so grok's 'agent' doesn't shadow another tool's (Cursor's CLI
# is also 'agent'). Rewritten on every run; placed before dev-tools-android.sh's block, which must
# stay last (SDKMAN).
echo "== Environment in ~/.bashrc"
bashrc_block "sb dev-tools grok" \
    "case \":\$PATH:\" in *\":\$HOME/.grok/bin:\"*) ;; *) export PATH=\"\$PATH:\$HOME/.grok/bin\" ;; esac
if [ -r \"\$HOME/.grok/completions/bash/grok.bash\" ]; then . \"\$HOME/.grok/completions/bash/grok.bash\"; fi"
# Also drops the block the installer adds when run by hand
bashrc_drop_block "grok installer"

record_stamp

echo ""
echo "Grok signs in through the browser (or: grok login --device-auth)."
echo "Grok Build is installed. Open a new terminal, cd to a project and run: grok"
