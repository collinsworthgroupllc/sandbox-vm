#!/bin/bash
# sb-agent's first-login setup: its developer tools, installed in its home (no sudo). sb-firstrun
# runs it in a terminal at sb-agent's desktop login while it has work left.
# Runs dev-tools-user.sh (nvm + Node.js, Podman's Docker API socket), then each tool set switched on
# in /etc/sb-dev-tools.conf (CLAUDE: dev-tools-claude.sh, ...), skipping the ones that already
# finished: each script's checksum is recorded in ~/.config/sb-dev-tools/<script>.sha256 when it
# succeeds, so an updated script runs again. Stops at the first failure; that script and the ones
# after it run again at the next login. (VS Code, Cursor and the ChatGPT and Claude desktop apps
# are system packages, installed by dev-tools-system.sh during the VM's install, where a failed
# download doesn't stop the install: a note at the end says if VS Code or Cursor is missing, and
# dev-tools-codex.sh and dev-tools-claude.sh say it for the ChatGPT and Claude apps.)
#   sb-agent.sh --pending   lists the scripts left to run, by what they install; exit 0 if there
#                           are any, 1 if not
#   sb-agent.sh             runs them

set -euo pipefail

USER_NAME="$(id -un)"
SCRIPT_DIR="/usr/local/lib/sandbox-vm"
CONF="/etc/sb-dev-tools.conf"
STAMP_DIR="$HOME/.config/sb-dev-tools"

# These tools include AI agents, which must never run as sb-admin (it has sudo, and sb-agent's
# firewall doesn't apply to it)
if [ "$USER_NAME" != sb-agent ]; then
    echo "Error: these are sb-agent's tools (AI agents among them); run this as sb-agent, never as" \
        "$USER_NAME" >&2
    exit 2
fi

CLAUDE=false
CODEX=false
GROK=false
JETBRAINS=false
ANDROID=false
# (read by name, at the end)
# shellcheck disable=SC2034
VSCODE=false CURSOR=false
if [ -f "$CONF" ]; then
    # shellcheck source=/dev/null
    . "$CONF"
fi

SCRIPTS=(dev-tools-user.sh)
if [ "$CLAUDE" = "true" ]; then
    SCRIPTS+=(dev-tools-claude.sh)
fi
if [ "$CODEX" = "true" ]; then
    SCRIPTS+=(dev-tools-codex.sh)
fi
if [ "$GROK" = "true" ]; then
    SCRIPTS+=(dev-tools-grok.sh)
fi
if [ "$JETBRAINS" = "true" ]; then
    SCRIPTS+=(dev-tools-jetbrains.sh)
fi
if [ "$ANDROID" = "true" ]; then
    SCRIPTS+=(dev-tools-android.sh)
fi

checksum() {
    sha256sum "$1" | cut -d' ' -f1
}

# What a script installs, in plain words, with its file name. Each tool set's title is the one
# setup.sh uses (TOOL_SET_TABLE in host/common.sh). tests/test-tool-sets.sh checks that they match.
describe() {
    local title
    case "$1" in
        dev-tools-user.sh)      title="nvm + Node.js and Podman" ;;
        dev-tools-claude.sh)    title="Claude Code" ;;
        dev-tools-codex.sh)     title="Codex CLI" ;;
        dev-tools-grok.sh)      title="Grok Build" ;;
        dev-tools-jetbrains.sh) title="JetBrains Toolbox" ;;
        dev-tools-android.sh)   title="Android Studio and SDK" ;;
        *)                      echo "$1"; return 0 ;;
    esac
    echo "$title ($1)"
}

# The scripts whose checksum differs from their last successful run
PENDING=()
for name in "${SCRIPTS[@]}"; do
    script="$SCRIPT_DIR/$name"
    if [ ! -f "$script" ]; then
        echo "Warning: $script is missing, so it's skipped. As sb-admin, copy it into place." >&2
        continue
    fi
    if [ "$(cat "$STAMP_DIR/$name.sha256" 2>/dev/null)" != "$(checksum "$script")" ]; then
        PENDING+=("$name")
    fi
done

if [ "${1:-}" = --pending ]; then
    if [ "${#PENDING[@]}" -eq 0 ]; then
        exit 1
    fi
    for name in "${PENDING[@]}"; do
        describe "$name"
    done
    exit 0
fi

if [ "${#PENDING[@]}" -eq 0 ]; then
    echo "Nothing to do: sb-agent's developer tools are up to date."
    exit 0
fi

for name in "${PENDING[@]}"; do
    script="$SCRIPT_DIR/$name"
    sum="$(checksum "$script")"
    echo
    echo "── $(describe "$name") ──"
    if ! bash "$script"; then
        echo
        echo "$name failed (see above). It and the scripts after it run again at your next login;"
        echo "to run it now: bash $script"
        exit 1
    fi
    # The scripts record this themselves; again here, so one that succeeds always counts as done
    mkdir -p "$STAMP_DIR"
    echo "$sum" > "$STAMP_DIR/$name.sha256"
done
echo
echo "sb-agent's developer tools are installed."
for app in "VSCODE|VS Code|code" "CURSOR|Cursor|cursor"; do
    IFS='|' read -r setting title command <<< "$app"
    if [ "${!setting}" = true ] && [ ! -x "/usr/bin/$command" ]; then
        echo "Note: $title isn't installed (its download may have failed while the VM was installed)." \
            "As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
    fi
done
