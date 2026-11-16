#!/bin/bash
# Creates a sandbox VM: Xubuntu (newest LTS, xubuntu-desktop) with an admin account
# (sb-admin) and an account for AI agents (sb-agent, no sudo, behind its own firewall), on this
# host's virtualization:
#   Linux (Ubuntu/Xubuntu x86_64): KVM/libvirt                             (host/linux.sh)
#   macOS (Apple silicon ARM or Intel): UTM, one click on Install          (host/mac.sh)
#
# Usage: ./setup.sh [options]          create a sandbox VM
#        ./setup.sh --remove NAME      delete a sandbox VM made by setup.sh
#        ./setup.sh --verify NAME      check a running VM, as sb-admin and as sb-agent
#                                      (--emulators: also boot sb-agent's Android emulators)
#        ./setup.sh --help             every option, plus this host's defaults and limits
#        ./setup.sh --dry-run [...]    check everything and show what would be done, changing nothing
#
# Everything is checked (names, sizes against this host's limits, tools, network, firewall rules)
# before anything is downloaded or changed, and you confirm a summary before the VM is created.
# The shared steps are in host/common.sh; the VM's own files (autoinstall config, setup scripts,
# firewall, first-login scripts) are in vm/ and go onto the VM's seed disc.

# Plain sh up to here: "sh setup.sh" runs dash (Ubuntu) or bash in POSIX mode (macOS), where the
# bash code below fails with an obscure syntax error.
case "${BASH_VERSION:-none}:${SHELLOPTS:-}:" in
  none:*|*:posix:*)
    echo "Run setup.sh with bash: ./setup.sh (or bash setup.sh), not sh setup.sh." >&2
    exit 1
    ;;
esac
set -euo pipefail

# This script's own folder, following symlinks (a link to it in ~/bin, say), as sandbox-git does.
# readlink without -f, which macOS only has from 12.3.
repo_dir() {
    local path="${BASH_SOURCE[0]}" link dir
    while [ -L "$path" ]; do
        link="$(readlink "$path")"
        case "$link" in /*) path="$link" ;; *) path="$(dirname -- "$path")/$link" ;; esac
    done
    dir="$(CDPATH='' cd -P -- "$(dirname -- "$path")" && pwd -P)" || exit 1
    # Read from stdin (bash < setup.sh), there's no file to go by: the folder found would be the
    # shell's or yours, and a host/common.sh there would run. So the path must be this file. A copy
    # outside the repo has no host/common.sh next to it.
    if [ ! "$path" -ef "$dir/setup.sh" ] || [ ! -f "$dir/host/common.sh" ]; then
        echo "Run setup.sh from the repo by its path, such as ./setup.sh, or through a symbolic link to it (ln -s)." \
            "Read from stdin, or copied out of the repo, it can't find its parts (host/common.sh)." >&2
        exit 1
    fi
    printf '%s\n' "$dir"
}
REPO_DIR="$(repo_dir)"
# ShellCheck checks host/common.sh as part of this script (.shellcheckrc lets it follow this).
# Without that setting it can't, which is all SC1091 says.
# shellcheck source-path=SCRIPTDIR source=host/common.sh disable=SC1091
. "$REPO_DIR/host/common.sh"
main "$@"
