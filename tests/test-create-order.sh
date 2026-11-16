#!/bin/bash
# setup.sh changes nothing on this host until its last checks pass: a real run checks Ubuntu's
# signature on SHA256SUMS before it makes the SSH key, and a dry run makes the same checks (the
# signature, and that ssh-keygen is there) without making the key.
#
# Nothing here creates a VM or changes the host. It loads setup.sh's libraries, which only define
# functions, and replaces each step with a stand-in that logs its name.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stand-ins
# shellcheck disable=SC2034,SC2329
# PATH is set to an empty folder on purpose, to hide ssh-keygen
# shellcheck disable=SC2123

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
die() { echo "die: $*" >>"$T/log"; exit 3; }

STEPS="check_xubuntu_arm64_iso check_ssh_keygen verify_release_sums ensure_ssh_key render_seed backend_create_vm next_steps backend_dry_run_report"
for step in $STEPS; do
    eval "$step() { echo $step >>\"\$T/log\"; }"
done

# ran FUNCTION: the steps it ran, in order, on one line
ran() { : >"$T/log"; ( "$1" ) >/dev/null 2>&1; tr '\n' ' ' <"$T/log"; }

SSH_KEY_NEEDED=true TEMP_DIR="$T/temp" VM_START_PROBLEM=""
mkdir -p "$T/temp"
order="$(ran create_vm)"
case "$order" in
    *verify_release_sums*ensure_ssh_key*render_seed*) ;;
    *) bad "a real run doesn't check the signature before it makes the key and renders the seed: $order" ;;
esac
mkdir -p "$T/temp"
order="$(ran dry_run)"
[ "$order" = "check_xubuntu_arm64_iso check_ssh_keygen verify_release_sums render_seed backend_dry_run_report " ] ||
    bad "the dry run's steps: $order"
case "$order" in *ensure_ssh_key*) bad "the dry run makes the SSH key" ;; esac

# --- The real check_ssh_keygen and make_temp_dir ---
unset -f check_ssh_keygen
eval "$(sed -n '/^check_ssh_keygen() {$/,/^}$/p' "$REPO_DIR/host/common/seed.sh")"
mkdir "$T/empty-path"
: >"$T/log"
( PATH="$T/empty-path"; SSH_KEY_NEEDED=true; check_ssh_keygen ) >/dev/null 2>&1
grep -q '^die: ssh-keygen not found' "$T/log" || bad "check_ssh_keygen doesn't stop without ssh-keygen"
: >"$T/log"
( PATH="$T/empty-path"; SSH_KEY_NEEDED=false; check_ssh_keygen ) >/dev/null 2>&1 || bad "check_ssh_keygen stops when no key is needed"
(
    TEMP_DIR="" CLEANUP_PATHS=() TMPDIR="$T"
    make_temp_dir; first="$TEMP_DIR"
    make_temp_dir
    [ -d "$first" ] && [ "$TEMP_DIR" = "$first" ] && [ ${#CLEANUP_PATHS[@]} -eq 1 ]
) || bad "make_temp_dir doesn't keep its folder"

# A TEMP_DIR in the environment is never taken for setup.sh's own folder, which goes when it exits
mkdir "$T/mine"
# shellcheck disable=SC2016  # for the child shell
out="$(TEMP_DIR="$T/mine" "$BASH" -c 'set -euo pipefail; REPO_DIR="$1"; . "$1/host/common.sh"; set_cleanup_traps; make_temp_dir
    printf "%s\n" "$TEMP_DIR" "${CLEANUP_PATHS[*]}"' _ "$REPO_DIR" 2>&1)"
made="$(head -n 1 <<<"$out")"
[ "$made" != "$T/mine" ] && [ "$(sed -n 2p <<<"$out")" = "$made" ] ||
    bad "setup.sh took the environment's TEMP_DIR for its own folder: $out"
[ -d "$T/mine" ] || bad "setup.sh removed the environment's TEMP_DIR"
[ ! -e "$made" ] || { bad "setup.sh's own temp folder stayed after it exited: $made"; rm -rf "$made"; }
# Nor a VM_LIST_WARNED, which would hide the warning that hostnames weren't checked
# shellcheck disable=SC2016  # for the child shell
out="$(VM_LIST_WARNED=true "$BASH" -c 'set -euo pipefail; REPO_DIR="$1"; . "$1/host/common.sh"; printf "[%s]" "$VM_LIST_WARNED"' _ "$REPO_DIR" 2>&1)"
[ "$out" = "[]" ] || bad "setup.sh took VM_LIST_WARNED from the environment: $out"

[ "$FAILED" -eq 0 ] && echo "the order of setup.sh's checks: ok"
exit "$FAILED"
