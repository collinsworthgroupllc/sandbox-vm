#!/bin/bash
# JetBrains Toolbox for sb-agent, installed in ~ (no sudo). Install WebStorm and other JetBrains IDEs
# from its window. Safe to rerun: skips the install if Toolbox is already there.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run, if JETBRAINS=true in /etc/sb-dev-tools.conf.
# To run it by hand, as sb-agent: /usr/local/lib/sandbox-vm/dev-tools-jetbrains.sh
# Works on x86_64 and arm64 VMs (JetBrains makes Toolbox for both).

set -euo pipefail

# ShellCheck checks vm/tool-set-lib.sh as part of this script (.shellcheckrc lets it follow this)
# shellcheck source-path=SCRIPTDIR source=vm/tool-set-lib.sh disable=SC1091
. "$(dirname "$0")/tool-set-lib.sh"

require_sb_agent "JetBrains IDEs include AI agents, which"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

for cmd in curl tar; do
    if ! command -v "$cmd" >/dev/null; then
        echo "Error: '$cmd' not found. As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
        exit 1
    fi
done

# JetBrains' name for this CPU in its download links
case "$(uname -m)" in
    x86_64) TOOLBOX_PLATFORM="linux" ;;
    aarch64) TOOLBOX_PLATFORM="linuxARM64" ;;
    *)
        echo "Error: JetBrains makes Toolbox for x86_64 and arm64 Linux only, not for this VM's $(uname -m) CPU"
        exit 1 ;;
esac

# --- JetBrains Toolbox ---
# Toolbox runs from the folder it is unpacked into (it doesn't copy itself elsewhere), so that folder
# is the install. Its first run adds it to the applications menu and autostart; from then on it
# updates itself. Install WebStorm (and other IDEs) from the Toolbox window.
echo "== JetBrains Toolbox"
TOOLBOX_DIR="$HOME/.local/share/JetBrains/toolbox-setup"
if [ -x "$TOOLBOX_DIR/bin/jetbrains-toolbox" ]; then
    echo "JetBrains Toolbox is installed in $TOOLBOX_DIR; it updates itself"
else
    curl -fsSL -o "$WORK_DIR/toolbox.tar.gz" \
        "https://data.services.jetbrains.com/products/download?platform=$TOOLBOX_PLATFORM&code=TBA"
    mkdir "$WORK_DIR/unpacked"
    tar xzf "$WORK_DIR/toolbox.tar.gz" -C "$WORK_DIR/unpacked"
    # The tarball's one folder is named after the build, and arm64 adds a suffix:
    # jetbrains-toolbox-<build>/ or jetbrains-toolbox-<build>-arm64/
    FOUND=("$WORK_DIR"/unpacked/jetbrains-toolbox-*/bin/jetbrains-toolbox)
    if [ "${#FOUND[@]}" -ne 1 ] || [ ! -x "${FOUND[0]}" ]; then
        echo "Error: the Toolbox download doesn't contain one jetbrains-toolbox-*/bin/jetbrains-toolbox;"
        echo "JetBrains may have changed its layout. Download it by hand from https://www.jetbrains.com/toolbox-app/"
        exit 1
    fi
    rm -rf "$TOOLBOX_DIR"
    mkdir -p "$(dirname "$TOOLBOX_DIR")"
    mv "$(dirname "$(dirname "${FOUND[0]}")")" "$TOOLBOX_DIR"
    if [ -n "${DISPLAY:-}" ]; then
        nohup "$TOOLBOX_DIR/bin/jetbrains-toolbox" >/dev/null 2>&1 &
    else
        echo "No desktop session; start Toolbox from the desktop with: $TOOLBOX_DIR/bin/jetbrains-toolbox"
    fi
fi

record_stamp

echo ""
echo "JetBrains Toolbox is installed. Install WebStorm (or other IDEs) from its window."
