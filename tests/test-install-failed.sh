#!/bin/bash
# When virt-install fails before it defines the VM, --remove can't clean up, so setup.sh's hint must
# name all it left: the files, and the storage pool virt-install made for the VM's folder. A pool the
# folder had before the run stays.
#
# Loads setup.sh's Linux libraries, which only define functions, with libvirt's lookups replaced by
# shell functions, so nothing touches libvirt or changes anything.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/linux.sh"
set +e
die() { echo "die: $*"; exit 3; }
SETUP_CMD=./setup.sh
LINUX_VIRSH="virsh -c qemu:///system"
VM_NAME=dev LINUX_STORAGE_DIR=/mnt/dev

# The VM libvirt has (DEFINED=true), and the pool it has for the folder (POOL, or none)
DEFINED=false POOL=""
linux_domain_uuid() { [ "$DEFINED" = true ] && echo 1234; }
linux_pool_for_dir() { [ -n "$POOL" ] && echo "$POOL"; }

# hint NAME WANTED UNWANTED: linux_install_failed must say WANTED, and not UNWANTED (when given)
hint() {
    local out
    out="$( (linux_install_failed 1) 2>&1)"
    case "$out" in
      *"$2"*) ;;
      *) bad "$1: wanted \"$2\", got: $out" ;;
    esac
    case "${3:-}" in
      "") ;;
      *) case "$out" in *"$3"*) bad "$1: shouldn't say \"$3\": $out" ;; esac ;;
    esac
}

DEFINED=true POOL=dev LINUX_DIR_CREATED=true LINUX_POOL_BEFORE=""
hint "a half-made VM" "./setup.sh --remove dev" pool-undefine

DEFINED=false
hint "a new folder" \
    "delete what it left (and the storage pool it made for /mnt/dev): sudo rm -r /mnt/dev; virsh -c qemu:///system pool-destroy dev; virsh -c qemu:///system pool-undefine dev"
# A pool left for this path by an earlier failed run is the sandbox's too
LINUX_POOL_BEFORE=dev
hint "a new folder with a pool from before" "sudo rm -r /mnt/dev; virsh -c qemu:///system pool-destroy dev"

LINUX_DIR_CREATED=false LINUX_POOL_BEFORE=""
hint "a folder that was there" "serial.log; virsh -c qemu:///system pool-destroy dev; virsh -c qemu:///system pool-undefine dev"
LINUX_POOL_BEFORE=dev
hint "a folder whose pool was there" "sudo rm -f /mnt/dev/disk.qcow2 /mnt/dev/seed.iso /mnt/dev/serial.log" pool-
POOL=""
hint "no pool" "sudo rm -f /mnt/dev/disk.qcow2" pool-

[ "$FAILED" -eq 0 ] && echo "failed install hint: ok"
exit "$FAILED"
