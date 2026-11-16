#!/bin/bash
# On a Mac, --help mustn't start UTM, and asking utmctl for the VM list starts it. So a check has to
# come first, and leave out the host section while UTM isn't running.
#
# This runs only that check, copied out of host/mac/utm.sh, with pgrep replaced by a shell function.
# It doesn't run setup.sh or UTM.

# The copied-out function, which ShellCheck doesn't follow, calls pgrep and setup_cmd and reads these
# variables
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

fn="$(sed -n '/^backend_help_ready() {$/,/^}$/p' "$REPO_DIR/host/mac/utm.sh")"
if [ -z "$fn" ]; then
    bad "the Mac backend doesn't check whether UTM is running"
else
    # Only defines the function: nothing else in utm.sh is copied
    eval "$fn"
    setup_cmd() { echo ./setup.sh; }
    : >"$T/utmctl"
    chmod +x "$T/utmctl"
    UTMCTL="$T/utmctl"
    pgrep() { echo "$*" >>"$T/pgrep"; return "$PGREP_RC"; }

    PGREP_RC=0
    out="$(backend_help_ready)"
    rc=$?
    if [ "$rc" -ne 0 ]; then bad "UTM running: the host section was left out"; fi
    if [ -n "$out" ]; then bad "UTM running: it printed something"; fi
    grep -qx -- '-x UTM' "$T/pgrep" || bad "it didn't look for a process named exactly UTM"

    PGREP_RC=1
    out="$(backend_help_ready)"
    rc=$?
    if [ "$rc" -eq 0 ]; then bad "UTM not running: --help would go on and start it"; fi
    case "$out" in
        *"UTM isn't running"*"--dry-run"*) ;;
        *) bad "UTM not running: it doesn't say why, or what to do" ;;
    esac

    # Nothing to start, and the checks after it say UTM is missing
    UTMCTL="$T/none"
    out="$(backend_help_ready)"
    rc=$?
    if [ "$rc" -ne 0 ]; then bad "UTM not installed: the checks wouldn't get to say so"; fi
    if [ -n "$out" ]; then bad "UTM not installed: it printed something"; fi
fi

# It has to come before anything that asks UTM, which starts with the preconditions
body="$(sed -n '/^help_host_limits() {$/,/^}$/p' "$REPO_DIR/host/common/vm-size.sh")"
ready="$(printf '%s\n' "$body" | grep -n 'backend_help_ready' | head -n 1 | cut -d: -f1)"
checks="$(printf '%s\n' "$body" | grep -n 'backend_preconditions' | head -n 1 | cut -d: -f1)"
if [ -z "$ready" ] || [ -z "$checks" ] || [ "$ready" -ge "$checks" ]; then
    bad "--help doesn't check UTM before it asks UTM anything"
fi
grep -q '^backend_help_ready()' "$REPO_DIR/host/linux/checks.sh" ||
    bad "the Linux backend doesn't define backend_help_ready"

# --help -n NAME calls it the name, not the default, and says when a real run would refuse it
eval "$(sed -n '/^help_name_lines() {$/,/^}$/p' "$REPO_DIR/host/common/vm-size.sh")"
command -v help_name_lines >/dev/null || bad "vm-size.sh has no help_name_lines"
# shellcheck source=/dev/null
. "$REPO_DIR/host/names.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/common/vm-name.sh"
eval "$(sed -n '/^setup_cmd() {/p; /^shown_path() {$/,/^}$/p; /^shell_quote() {$/,/^}$/p' "$REPO_DIR/host/common/helpers.sh")"
SETUP_CMD=./setup.sh
backend_name_taken() { [ "$1" = taken ]; }
out="$(OPT_NAME="" VM_NAME=xubuntu26-sb1 help_name_lines)"
[ "$out" = "  Default name: xubuntu26-sb1" ] || bad "--help without -n: $out"
out="$(OPT_NAME=mine VM_NAME=mine help_name_lines)"
[ "$out" = "  Name: mine" ] || bad "--help -n mine: $out"
out="$(OPT_NAME=taken VM_NAME=taken help_name_lines)"
case "$out" in "  Name: taken"*"A real run would refuse it: that name is taken (./setup.sh -n taken --dry-run says why)"*) ;; *) bad "--help -n of a taken name: $out" ;; esac
# A name a real run refuses isn't shown as the default without a word
out="$(OPT_NAME='bad name' VM_NAME=xubuntu26-sb1 help_name_lines)"
case "$out" in "  Name: 'bad name' isn't allowed, so a real run would stop: "*"  Default name: xubuntu26-sb1") ;; *) bad "--help -n of a name that isn't allowed: $out" ;; esac
# --storage a real run refuses: relative on Linux, any on a Mac. --help checks and sizes the
# folder a real run would use instead, and says so. Run through help_host_limits, with the backend
# stood in for: backend_host_facts logs the --storage it sees.
eval "$(sed -n '/^help_storage_refused() {$/,/^}$/p; /^help_host_limits() {$/,/^}$/p' "$REPO_DIR/host/common/vm-size.sh")"
command -v help_storage_refused >/dev/null || bad "vm-size.sh has no help_storage_refused"
backend_file() { echo "$T/backend"; }
: >"$T/backend"
load_backend() { :; }
backend_help_ready() { :; }
backend_preconditions() { :; }
resolve_release() { RELEASE_YY=26 UBUNTU_RELEASE=26.04 GUEST_ARCH=amd64 ISO_FILENAME=x.iso; }
pick_default_name() { VM_NAME=xubuntu26-sb1; }
hostname_of() { echo "$1"; }
backend_host_facts() { echo "storage=${OPT_STORAGE:-default}" >"$T/facts"; }
size_limits() { REC_RAM_MIB=8192 MIN_RAM_MIB=4096 MAX_RAM_MIB=8192 REC_DISK_GIB=40 MIN_DISK_GIB=25 MAX_DISK_GIB=80 REC_CPUS=2 MIN_CPUS=2 MAX_CPUS=4; SIZE_NOTES=() SIZE_PROBLEMS=(); }
fmt_gib() { echo "$1 MiB"; }
mib_size() { echo "$1M"; }
HOST_OS_DESC=test CPU_USE_TEXT=cpus HOST_RAM_MIB=16384 RAM_FREE_DESC=free DISK_FREE_DESC=free
limits() { (OPT_NAME="" HOST_KIND="$1" OPT_STORAGE="$2" STORAGE_SHOWN="--storage $2" help_host_limits) 2>&1; }
out="$(limits linux vms)"
case "$out" in *"A real run would refuse --storage vms: it needs a full path starting with /. The limits below are for the default folder."*) ;; *) bad "--help --storage with a relative folder: $out" ;; esac
[ "$(cat "$T/facts")" = storage=default ] || bad "--help checked a relative --storage folder a real run refuses: $(cat "$T/facts")"
out="$(limits mac /Users/me/vms)"
case "$out" in *"A real run would refuse --storage /Users/me/vms: it's for Linux hosts; UTM keeps its VMs in its own folder."*) ;; *) bad "--help --storage on a Mac: $out" ;; esac
out="$(limits linux /mnt/vms)"
case "$out" in *"would refuse"*) bad "--help --storage with a full path on Linux: $out" ;; esac
[ "$(cat "$T/facts")" = storage=/mnt/vms ] || bad "--help didn't check the --storage folder given: $(cat "$T/facts")"

[ "$FAILED" -eq 0 ] && echo "--help and UTM: ok"
exit "$FAILED"
