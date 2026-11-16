#!/bin/bash
# OpenAI's Codex CLI for sb-agent, installed in ~ (no sudo) with the official standalone installer:
# the command is ~/.local/bin/codex, the releases are in ~/.codex/packages. It offers updates when
# it starts (or run: codex update). Safe to rerun: skips the install if codex is already there.
# The Codex desktop app is part of the ChatGPT desktop app, which only comes as a system package, so
# dev-tools-system.sh installs it (as root) when CODEX=true.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run, if CODEX=true in /etc/sb-dev-tools.conf.
# To run it by hand, as sb-agent: /usr/local/lib/sandbox-vm/dev-tools-codex.sh
# The installer picks the build for this CPU (x86_64 or arm64).
# Codex's sandbox uses bubblewrap (/usr/bin/bwrap), set up in system-setup.sh.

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

# --- Codex CLI ---
echo "== Codex CLI"
if [ -x "$HOME/.local/bin/codex" ]; then
    echo "Codex CLI is installed ($("$HOME/.local/bin/codex" --version 2>/dev/null || echo "version unknown")); update it with: codex update"
else
    curl -fsSL -o "$WORK_DIR/install.sh" https://chatgpt.com/codex/install.sh
    # With ~/.local/bin on PATH the installer doesn't append its own PATH block to ~/.bashrc, which
    # would land after dev-tools-android.sh's block; the block below does that. Non-interactive, or
    # it asks whether to start Codex.
    case ":$PATH:" in *":$HOME/.local/bin:"*) ;; *) export PATH="$HOME/.local/bin:$PATH" ;; esac
    CODEX_NON_INTERACTIVE=1 sh "$WORK_DIR/install.sh"
fi
confirm_installed "Codex CLI" "$HOME/.local/bin/codex"

# --- Shell environment ---
# The installer puts codex in ~/.local/bin. ~/.profile only adds that to PATH if it existed at
# login, which it doesn't on the first login, so add it here. Rewritten on every run; placed before
# dev-tools-android.sh's block, which must stay last (SDKMAN).
echo "== Environment in ~/.bashrc"
bashrc_block "sb dev-tools codex" \
    "case \":\$PATH:\" in *\":\$HOME/.local/bin:\"*) ;; *) export PATH=\"\$HOME/.local/bin:\$PATH\" ;; esac"

# --- Codex desktop app ---
# Only sb-agent can run it (dev-tools-system.sh restricts its folder to sb-agent)
if [ -x /usr/bin/chatgpt ]; then
    echo "The ChatGPT desktop app, with Codex, is installed for sb-agent (sb-admin updates it with apt)"
else
    echo "Note: the ChatGPT desktop app, with Codex, isn't installed. As sb-admin, run:"
    echo "  sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
fi

record_stamp

echo ""
echo "Codex signs in with ChatGPT through the browser (or: codex login --device-auth)."
echo "Codex CLI is installed. Open a new terminal, cd to a project and run: codex"
