# shellcheck shell=bash
# Linux backend of setup.sh: builds the sandbox VM with KVM/libvirt (virt-install). host/common.sh
# sources this file on Linux and calls its backend_* functions, which are in its parts in host/linux/
# (one job each, sourced at the end of this file); everything both hosts share
# (options, sizing, release and ISO, the seed's contents, summary, confirmation, the remove flow's
# questions) is in host/common.sh and host/common/.
#
# How a VM is built:
#   - its files live in one folder named after it, /mnt/<NAME>, or --storage DIR. It holds
#     disk.qcow2, seed.iso and serial.log, and setup.sh never puts a VM into a folder that holds
#     another VM's files.
#   - the installer ISO is cached once for all VMs in /var/cache/sandbox-vm, outside every VM's
#     folder, so removing a VM keeps it.
#   - host/common/seed.sh renders the seed (user-data, meta-data, sb/...) and it becomes a small
#     "cidata" disc: cloud-init in the installer reads the autoinstall config from it, and user-data's
#     late-commands copy sb/ into the new system. The seed is local on purpose: fetching user-data
#     over the network (nocloud-net) hangs cloud-init-network.service forever on 26.04, so the
#     install never starts.
#   - virt-install boots the ISO's kernel with "autoinstall" and waits for the install to finish;
#     then the seed disc is ejected and the VM started.
#   - the VM's description in libvirt says setup.sh made it: --remove deletes only such VMs.
#
# Queries go through libvirt's read-only socket (virsh -r), so looking can't change a VM, with two
# exceptions: the guest agent's address for a bridged VM (domifaddr --source agent, which needs the
# read-write socket) and the connection checks (virsh uri). Creating and removing a VM use the
# read-write socket too. Nothing here stops a VM: --remove refuses a running one.
#
# This file runs only on Linux, but tests source it on a Mac too, so it stays bash-3.2 clean (no
# associative arrays, mapfile, ${v,,}, ...).
#
# Globals: common.sh sets the ones this file reads (VM_NAME, NETWORK_MODE, ...) and reads the ones
# it sets (HOST_CPUS, RAM_FREE_MIB, ...); each function that sets some says so to shellcheck (SC2034).

LINUX_DIR="$REPO_DIR/host/linux"         # the parts, their Python programs and the osinfo files
LINUX_URI="qemu:///system"
LINUX_VIRSH="virsh -c $LINUX_URI"         # how messages tell you to run virsh yourself
LINUX_START_LIBVIRT="sudo systemctl start libvirtd.socket"   # how messages tell you to start libvirt
LINUX_INSTALL_TIME="about 6-10 minutes, longer with desktop apps"   # how long the install takes
LINUX_ISO_CACHE_DIR=/var/cache/sandbox-vm
# The first words of the description of every VM setup.sh creates; --remove checks for them.
LINUX_TAG="Created by sandbox-vm setup.sh"
LINUX_TAB=$'\t'

# host/linux/prepare-host.sh as it can be run from the current folder, for "run this" hints: as is
# in the repo's folder, else by its full path
linux_prepare_cmd() {
    if [ "$(pwd -P 2>/dev/null)" = "$REPO_DIR" ]; then
        echo host/linux/prepare-host.sh
    else
        shown_path "$LINUX_DIR/prepare-host.sh"
        echo
    fi
}

# virsh on the read-only socket (anyone may use it; it can't change anything) and on the
# read-write one (libvirt group). LC_ALL=C keeps its output in English, which the parsing expects.
linux_virsh_ro() { LC_ALL=C virsh -r -c "$LINUX_URI" "$@"; }
linux_virsh()    { LC_ALL=C virsh -c "$LINUX_URI" "$@"; }

# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_init() {
    local pretty=""
    HOST_KIND=linux
    HOST_ARCH="$(uname -m)"
    BACKEND_FILES=(host/linux/qemu-path-access.py host/linux/bridges.py host/linux/lan-addresses.py
                   host/linux/domain-xml.py)    # for check_checkout
    GUEST_ARCH=x86_64        # the only arch supported here; backend_preconditions says so otherwise
    if [ -r /etc/os-release ]; then
        pretty="$(sed -n 's/^PRETTY_NAME=//p' /etc/os-release | tr -d '"')"
    fi
    HOST_OS_DESC="${pretty:-Linux} ($HOST_ARCH, KVM/libvirt)"
    # The ISO cache is root's (0755, ISO 0644) and outside every home folder, so QEMU can read it.
    ISO_SUDO=sudo
    ISO_CACHE_DIR=$LINUX_ISO_CACHE_DIR
    LINUX_LIBVIRT_OK=false
    LINUX_STORAGE_DIR=""
    LINUX_DIR_CREATED=false
    LINUX_DOM_FILES=()
    LINUX_DOM_SCAN=""
    LINUX_NET_ARG="network=default,model=virtio"
    LINUX_BRIDGE=""
    LINUX_OSINFO=""
    LINUX_OSINFO_WANT=""
    LINUX_OSINFO_XML=""
    LINUX_OSINFO_LIST=""
    LINUX_OSINFO_INSTALL=false
    LINUX_RENDER_NODE=""
    LINUX_RENDER_DESC=""
    LINUX_VI_ARGS=()
    LINUX_RM_NAME=""
    LINUX_RM_SHOWN=""
}

# The parts, in host/linux/: functions only, apart from the short LINUX_PY_* Python programs
# shellcheck source=host/linux/helpers.sh
. "$LINUX_DIR/helpers.sh"
# shellcheck source=host/linux/domains.sh
. "$LINUX_DIR/domains.sh"
# shellcheck source=host/linux/storage.sh
. "$LINUX_DIR/storage.sh"
# shellcheck source=host/linux/checks.sh
. "$LINUX_DIR/checks.sh"
# shellcheck source=host/linux/host-facts.sh
. "$LINUX_DIR/host-facts.sh"
# shellcheck source=host/linux/network.sh
. "$LINUX_DIR/network.sh"
# shellcheck source=host/linux/virt-install.sh
. "$LINUX_DIR/virt-install.sh"
# shellcheck source=host/linux/summary.sh
. "$LINUX_DIR/summary.sh"
# shellcheck source=host/linux/create.sh
. "$LINUX_DIR/create.sh"
# shellcheck source=host/linux/vm-ipv4.sh
. "$LINUX_DIR/vm-ipv4.sh"
# shellcheck source=host/linux/vm-state.sh
. "$LINUX_DIR/vm-state.sh"
# shellcheck source=host/linux/remove.sh
. "$LINUX_DIR/remove.sh"

