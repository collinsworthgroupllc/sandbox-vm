# shellcheck shell=bash
# macOS backend of setup.sh: builds the sandbox VM in UTM, the scripted
# equivalent of UTM's New VM flow (Linux → QEMU → this Mac's arch → CPUs,
# memory, empty disk → installer ISO → start). host/common.sh sources this file
# on Darwin and calls its backend_* functions, which are in its parts in
# host/mac/ (one job each, sourced below backend_init), and uses common.sh's
# helpers. It must work with macOS's /bin/bash
# 3.2 and BSD tools, and uses python3 (Xcode Command Line Tools, 3.9) for
# plists and binary files.
#
# The host CPU picks the guest, so the VM always runs natively (fast):
#   • Apple silicon (arm64, also when this shell runs under Rosetta) → guest
#     aarch64 / UTM target "virt", installed from the Ubuntu Desktop arm64 ISO
#     and switched to Xubuntu during the install (Xubuntu has no arm64 ISO).
#   • Intel (x86_64) → guest x86_64 / UTM target "q35", from the Xubuntu ISO.
#
# The VM is built as a complete .utm bundle in BUILD_DIR/staged-bundle/ and
# only then moved into UTM's folder and opened: UTM tends to crash, or show
# "Cannot import this VM", when it reads a half-written bundle.
#   Data/disk.qcow2    host/mac/empty-disk.qcow2 with its virtual size set
#   Data/efi_vars.fd   UTM's own blank UEFI variable store (what UTM's wizard copies)
#   Data/ubuntu.iso    the installer ISO, hard-linked to the copy cached in BUILD_DIR
#   Data/seed.iso      the cidata seed CD: hdiutil makehybrid of SEED_STAGE
#   config.plist       host/mac/template.plist, a verbatim config of a VM made
#                      in UTM's wizard (hand-written ones kept hitting UTM
#                      schema rejections), with only the keys render-plist.py
#                      sets rewritten (docs/maintaining.md lists them)
# No custom QEMU arguments: they trigger UTM's "potentially dangerous" dialog.
# That is also why the installer still waits for one click on Install: skipping
# it needs "autoinstall" on the kernel command line.
#
# Test hooks, for running this backend on a fake macOS (never needed on a Mac):
#   SANDBOX_UTM_APP    the UTM.app to use instead of /Applications/UTM.app
#   SANDBOX_UTM_DOCS   UTM's VM folder instead of
#                      ~/Library/Containers/com.utmapp.UTM/Data/Documents

# ── setup ─────────────────────────────────────────────────────────────────────

# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_init() {
    HOST_KIND=mac
    MAC_DIR="$REPO_DIR/host/mac"         # template.plist, empty-disk.qcow2, the Python programs
    BACKEND_FILES=(host/mac/template.plist host/mac/empty-disk.qcow2 host/mac/utm-bundles.py
                   host/mac/disk-facts.py host/mac/render-plist.py host/mac/make-disk.py)   # for check_checkout
    # ISO cache and the staged bundle: outside the repo, so a new copy of the
    # repo keeps the ISO, and in the home folder, like UTM's folder, so the
    # bundle can hard-link the ISO and move there without a copy.
    BUILD_DIR="$HOME/.cache/sandbox-vm"
    ISO_CACHE_DIR="$BUILD_DIR"
    ISO_SUDO=""                          # the cache is the user's own folder
    UTM_APP="${SANDBOX_UTM_APP:-/Applications/UTM.app}"
    UTMCTL="$UTM_APP/Contents/MacOS/utmctl"
    UTM_DOCS="${SANDBOX_UTM_DOCS:-$HOME/Library/Containers/com.utmapp.UTM/Data/Documents}"
    UTM_MIN_MAJOR=4
    UTM_VERSION=""
    # Information.Notes of every VM this script makes. --remove only deletes
    # VMs that carry it, as the Linux backend only deletes VMs it tagged.
    MAC_VM_TAG="Created by sandbox-vm setup.sh."
    # How long to wait for UTM to list a new VM (tries × 2 s), for it to
    # report the VM started (tries × 2 s), and for utmctl delete to remove a
    # bundle (tries × 1 s).
    MAC_REGISTER_TRIES=30
    MAC_START_TRIES=30
    MAC_DELETE_TRIES=15
    MAC_UTM_LISTED=false
    MAC_BUNDLES_LOADED=false

    mac_detect_arch
    EFI_VARS_SRC="$UTM_APP/Contents/Resources/qemu/$EFI_VARS_TEMPLATE"

    HOST_CPUS="$(sysctl -n hw.logicalcpu 2>/dev/null)" || HOST_CPUS=""
    local memsize
    memsize="$(sysctl -n hw.memsize 2>/dev/null)" || memsize=""
    [[ "$HOST_CPUS" =~ ^[0-9]+$ && "$memsize" =~ ^[0-9]+$ ]] \
        || die "Couldn't read this Mac's CPU count and memory size (sysctl hw.logicalcpu, hw.memsize)."
    HOST_RAM_MIB=$(( memsize / 1048576 ))

    # What vm_stat reports free only lowers the default memory (and a VM bigger than that gets a
    # warning): it already leaves out what macOS and its apps use, and macOS compresses and swaps
    # rather than fail. The most is the Mac's memory less the reserve.
    RAM_FREE_SOFT=true

    local os_version
    os_version="$(sw_vers -productVersion 2>/dev/null)" || os_version=""
    if [ "$HOST_ARCH" = arm64 ]; then
        HOST_OS_DESC="macOS ${os_version:-(unknown version)} on Apple silicon (arm64)"
    else
        HOST_OS_DESC="macOS ${os_version:-(unknown version)} on Intel (x86_64)"
    fi
    [ "$MAC_ROSETTA" != true ] || HOST_OS_DESC="$HOST_OS_DESC, this shell under Rosetta"
}

# Sets HOST_ARCH, GUEST_ARCH, UTM_TARGET, EFI_VARS_TEMPLATE and MAC_ROSETTA.
mac_detect_arch() {
    HOST_ARCH="$(uname -m)"
    MAC_ROSETTA=false
    # uname -m reports the shell's architecture, which is x86_64 under Rosetta
    # on Apple silicon; hw.optional.arm64 is 1 on Apple silicon either way (and
    # missing on Intel).
    if [ "$(sysctl -n hw.optional.arm64 2>/dev/null)" = 1 ]; then
        [ "$HOST_ARCH" = arm64 ] || MAC_ROSETTA=true
        HOST_ARCH=arm64
    fi
    case "$HOST_ARCH" in
      arm64|aarch64)
        HOST_ARCH=arm64
        GUEST_ARCH=aarch64
        UTM_TARGET=virt
        EFI_VARS_TEMPLATE=edk2-arm-vars.fd
        ;;
      x86_64)
        GUEST_ARCH=x86_64
        UTM_TARGET=q35
        EFI_VARS_TEMPLATE=edk2-i386-vars.fd
        ;;
      *)
        die "Unsupported Mac architecture '$HOST_ARCH' — setup.sh needs an Apple silicon (arm64) or Intel (x86_64) Mac."
        ;;
    esac
}

# The parts, in host/mac/: functions only
# shellcheck source=host/mac/helpers.sh
. "$REPO_DIR/host/mac/helpers.sh"
# shellcheck source=host/mac/utm.sh
. "$REPO_DIR/host/mac/utm.sh"
# shellcheck source=host/mac/checks.sh
. "$REPO_DIR/host/mac/checks.sh"
# shellcheck source=host/mac/host-facts.sh
. "$REPO_DIR/host/mac/host-facts.sh"
# shellcheck source=host/mac/network.sh
. "$REPO_DIR/host/mac/network.sh"
# shellcheck source=host/mac/summary.sh
. "$REPO_DIR/host/mac/summary.sh"
# shellcheck source=host/mac/create.sh
. "$REPO_DIR/host/mac/create.sh"
# shellcheck source=host/mac/vm-ipv4.sh
. "$REPO_DIR/host/mac/vm-ipv4.sh"
# shellcheck source=host/mac/vm-state.sh
. "$REPO_DIR/host/mac/vm-state.sh"
# shellcheck source=host/mac/remove.sh
. "$REPO_DIR/host/mac/remove.sh"

