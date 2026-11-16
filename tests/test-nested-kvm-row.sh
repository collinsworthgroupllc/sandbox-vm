#!/bin/bash
# Every VM on a Linux host gets nested KVM, so setup.sh's summary must say so before you agree to
# create the VM, and say when this host has it off.
#
# Loads setup.sh's libraries, which only define functions, without calling main. The host facts the
# summary reads (the GPU, osinfo, the kvm module) are replaced, so nothing here reads the host.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/linux.sh"
set +e
row() { printf '%s: %s\n' "$1" "$2"; }
linux_pick_render_node() { :; }
linux_pick_osinfo() { :; }
LINUX_STORAGE_DIR="$T/vm" ISO_CACHE_DIR="$T/iso" LINUX_RENDER_NODE="" GPU_ACCEL=true
LINUX_OSINFO_INSTALL=false LINUX_OSINFO=ubuntu24.04 LINUX_OSINFO_WANT=ubuntu24.04

NESTED=0
linux_nested_on() { return "$NESTED"; }

out="$(backend_summary)"
case "$out" in
    *"Nested KVM: on, so sb-agent can run VMs and emulators through /dev/kvm."*) ;;
    *) bad "with nested KVM on, the summary doesn't say so: $out" ;;
esac

NESTED=1
out="$(backend_summary)"
case "$out" in
    *"Nested KVM: off on this host"*) ;;
    *) bad "with nested KVM off on the host, the summary doesn't say so: $out" ;;
esac

# The host check that warns when it's off asks the same function
sed -n '/^backend_preconditions() {$/,/^}$/p' "$REPO_DIR/host/linux/checks.sh" | grep -q '! linux_nested_on' ||
    bad "the host check doesn't use linux_nested_on"

[ "$FAILED" -eq 0 ] && echo "nested KVM row: ok"
exit "$FAILED"
