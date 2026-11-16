# shellcheck shell=bash
# The summary rows and the dry run's report.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

backend_summary() {
    row "UTM" "${UTM_VERSION:-installed} at $UTM_APP; the VM goes in $(tilde "$UTM_DOCS")/$VM_NAME.utm (QEMU, $GUEST_ARCH/$UTM_TARGET, accelerated by Apple's Hypervisor framework)"
    if [ "$GUEST_ARCH" = x86_64 ]; then
        row "Installer" "UTM opens the VM; double-click the install icon on the live desktop, then click Install. The rest is automatic. The ISO is cached in $(tilde "$ISO_CACHE_DIR")."
    else
        row "Installer" "UTM opens the VM; click Install when the installer asks. The rest is automatic. The ISO is cached in $(tilde "$ISO_CACHE_DIR")."
    fi
    [ "$MAC_ROSETTA" != true ] \
        || row "Rosetta" "this shell runs under Rosetta; the VM is still a native arm64 one."
}

# Shows the bundle a real run would create: renders and lints its
# config.plist, sizes its disk image and builds the seed ISO from SEED_STAGE
# (rendered by host/common/seed.sh) in a temporary folder, removed afterwards (by
# common.sh's exit cleanup if something fails). Nothing goes into UTM. (The run
# has already asked UTM for its VMs, which starts UTM if it isn't running.)
backend_dry_run_report() {
    local tmp iso_src
    tmp="$(mktemp -d "${TMPDIR:-/tmp}/sandbox-vm-utm.XXXXXX")" \
        || die "Couldn't create a temporary folder for the dry run."
    CLEANUP_PATHS+=("$tmp")
    info "Dry run: the UTM bundle setup.sh would create (rendered in a temporary folder; nothing is added to UTM):"
    mac_render_plist "$tmp/config.plist" "$(mac_uuid)" \
        || die "Rendering host/mac/template.plist failed (see above)."
    ok "config.plist renders and passes plutil -lint."
    mac_make_disk "$tmp/disk.qcow2" "$VM_DISK_GIB" \
        || die "Creating the $VM_DISK_GIB GiB disk image from host/mac/empty-disk.qcow2 failed (see above)."
    ok "Disk image: $VM_DISK_GIB GiB qcow2 ($(mac_du "$tmp/disk.qcow2") until the VM writes to it)."
    if [ -n "${SEED_STAGE:-}" ] && [ -d "$SEED_STAGE" ]; then
        mac_build_seed_iso "$SEED_STAGE" "$tmp/seed.iso"
        ok "Seed ISO builds with hdiutil ($(mac_du "$tmp/seed.iso"))."
    fi
    rm -rf "$tmp"

    iso_src="$ISO_CACHE_DIR/$ISO_FILENAME"
    note "A real run would:"
    if [ -f "$iso_src" ]; then
        note "  check the cached $(tilde "$iso_src") against SHA256SUMS"
    else
        note "  download $ISO_FILENAME into $(tilde "$ISO_CACHE_DIR")/ and check it against SHA256SUMS"
    fi
    note "  stage $(tilde "$BUILD_DIR")/staged-bundle/$VM_NAME.utm: Data/disk.qcow2 ($VM_DISK_GIB GiB), Data/efi_vars.fd (UTM's $EFI_VARS_TEMPLATE), Data/ubuntu.iso (hard link to the cached ISO), Data/seed.iso, config.plist"
    note "  clear its extended attributes (xattr -cr), move it to $(tilde "$UTM_DOCS")/$VM_NAME.utm,"
    note "  open it with UTM, wait for UTM to list it, and start it (utmctl start)"
}
