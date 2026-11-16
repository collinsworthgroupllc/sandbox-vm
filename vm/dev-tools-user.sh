#!/bin/bash
# General per-user developer tools for sb-agent, installed in ~ (no sudo): nvm + Node.js and rootless
# Podman's Docker API socket. Optional sets are in the dev-tools-<set>.sh scripts.
# Safe to rerun: each step skips or updates what is already installed.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run. To run it by hand: /usr/local/lib/sandbox-vm/dev-tools-user.sh
# Needs the apt packages from dev-tools-system.sh. Works on x86_64 and arm64 VMs alike (nvm picks
# the Node.js build for this CPU).

set -euo pipefail

# ShellCheck checks vm/tool-set-lib.sh as part of this script (.shellcheckrc lets it follow this)
# shellcheck source-path=SCRIPTDIR source=vm/tool-set-lib.sh disable=SC1091
. "$(dirname "$0")/tool-set-lib.sh"

# --- Versions (bump to update) ---
NVM_VERSION="v0.40.8"
# The SHA-256 of that tag's install.sh; update it with NVM_VERSION
NVM_INSTALL_SHA256="48a0eee9a60e07422dce0eb5774754c83889570ca1ee2566c516acbe8af03a9e"
NODE_VERSION="lts/*"

WORK_DIR="$(mktemp -d)"
trap 'rm -rf "$WORK_DIR"' EXIT

for cmd in curl unzip git tar; do
    if ! command -v "$cmd" >/dev/null; then
        echo "Error: '$cmd' not found. As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
        exit 1
    fi
done

# --- nvm + Node.js ---
echo "== nvm $NVM_VERSION, Node.js $NODE_VERSION"
export NVM_DIR="$HOME/.nvm"
# nvm's installer refuses a NVM_DIR that doesn't exist, and only adds its lines to a profile that
# already exists
mkdir -p "$NVM_DIR"
touch "$HOME/.bashrc"
# nvm doesn't support set -e or set -u, so relax both while it is loaded and used
set +eu
if [ -s "$NVM_DIR/nvm.sh" ]; then
    # shellcheck disable=SC1091  # installed at run time, by nvm's installer
    . "$NVM_DIR/nvm.sh"
fi
if [ "$(nvm --version 2>/dev/null)" != "${NVM_VERSION#v}" ]; then
    # Installs or upgrades in place; adds the nvm lines to ~/.bashrc if missing
    if ! curl -fsSL -o "$WORK_DIR/nvm-install.sh" \
        "https://raw.githubusercontent.com/nvm-sh/nvm/$NVM_VERSION/install.sh"; then
        echo "Error: downloading nvm $NVM_VERSION's installer failed"
        exit 1
    fi
    if [ "$(sha256sum "$WORK_DIR/nvm-install.sh" | cut -d' ' -f1)" != "$NVM_INSTALL_SHA256" ]; then
        echo "Error: nvm $NVM_VERSION's installer doesn't match its pinned SHA-256: a damaged or altered download"
        exit 1
    fi
    if ! PROFILE="$HOME/.bashrc" bash "$WORK_DIR/nvm-install.sh" || [ ! -s "$NVM_DIR/nvm.sh" ]; then
        echo "Error: installing nvm $NVM_VERSION failed"
        exit 1
    fi
    # shellcheck disable=SC1091  # installed at run time, just above
    . "$NVM_DIR/nvm.sh"
fi
nvm install "$NODE_VERSION" && nvm alias default "$NODE_VERSION"
NVM_STATUS=$?
set -eu
if [ "$NVM_STATUS" -ne 0 ]; then
    echo "Error: installing Node.js $NODE_VERSION with nvm failed"
    exit 1
fi

# --- Podman (rootless) ---
# The Docker API socket lets Docker clients (docker compose, IDE Docker plugins, Testcontainers) use
# podman; DOCKER_HOST below points them at it. Needs a login session (systemd --user).
# Without the socket the setup isn't finished: the rest still runs, then it stops before its stamp, so
# the next login tries again.
echo "== Podman"
PODMAN_OK=false
if command -v podman >/dev/null; then
    if systemctl --user enable --now podman.socket; then
        PODMAN_OK=true
    else
        echo "Warning: couldn't enable podman.socket (no systemd user session?). Rerun this from the desktop."
    fi
else
    echo "Warning: podman not installed. As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
fi

# --- Shell environment ---
# Rewritten on every run so changes here reach ~/.bashrc. Placed before dev-tools-android.sh's
# block, which must stay last (SDKMAN).
echo "== Environment in ~/.bashrc"
bashrc_block "sb dev-tools" "export DOCKER_HOST=\"unix://\$XDG_RUNTIME_DIR/podman/podman.sock\""

if [ "$PODMAN_OK" != true ]; then
    echo "Error: Podman's Docker socket isn't on (see the warning above), so this setup isn't finished." \
        "It runs again at the next login."
    exit 1
fi
record_stamp

echo ""
echo "Developer tools are up to date. Open a new terminal to pick up the PATH changes."
