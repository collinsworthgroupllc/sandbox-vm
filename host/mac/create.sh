# shellcheck shell=bash
# Creating the VM: its UTM config, its disk and the seed ISO, creating and starting it in UTM, and
# the next steps.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

# Renders host/mac/template.plist into $1 for this VM, with UUID $2, then lints
# it, and prints the settings it wrote (with --no-sound, no sound card). Only the keys render-plist.py sets change;
# everything else (display, hypervisor, …) stays as UTM's wizard made it.
mac_render_plist() {
    local dest="$1" uuid="$2"
    # shellcheck disable=SC2153  # VM_CPUS, VM_RAM_MIB come from host/common.sh
    python3 -I "$MAC_DIR/render-plist.py" --template "$MAC_DIR/template.plist" --dest "$dest" \
        --name "$VM_NAME" --uuid "$uuid" \
        --disk-id "$(mac_uuid)" --iso-id "$(mac_uuid)" --seed-id "$(mac_uuid)" \
        --ram-mib "$VM_RAM_MIB" --cpus "$VM_CPUS" --arch "$GUEST_ARCH" --target "$UTM_TARGET" \
        --net-mode "$MAC_NET_MODE" --bridge "${MAC_BRIDGE_IF:-}" --clipboard "$CLIPBOARD" --sound "$SOUND" \
        --notes "$MAC_VM_TAG Delete it with: $(full_setup_cmd) --remove $VM_NAME" || return 1
    if ! plutil -convert xml1 "$dest" || ! plutil -lint "$dest" >/dev/null; then
        warn "The rendered $dest failed plutil -lint."
        return 1
    fi
}

# Writes host/mac/empty-disk.qcow2 to $1 with its virtual size set to $2 GiB.
# An empty qcow2 is a header, refcount table/block and a zeroed L1 table at the
# end; only the size and the L1 table's length depend on the virtual size, so
# this writes the same bytes "qemu-img create -f qcow2 FILE SIZE" does (one L1
# cluster maps up to 4 TiB, hence the 4096 GiB disk limit).
mac_make_disk() {
    python3 -I "$MAC_DIR/make-disk.py" "$MAC_DIR/empty-disk.qcow2" "$1" "$2"
}

# Builds the cidata seed CD $2 from the rendered seed folder $1 (user-data,
# meta-data, vendor-data and sb/): ISO 9660 (with Rock Ridge, so names are
# kept) + Joliet, labeled cidata, which the installer finds by label.
mac_build_seed_iso() {
    local stage="$1" iso="$2"
    if [ ! -f "$stage/user-data" ] || [ ! -f "$stage/meta-data" ]; then
        die "The seed folder $stage has no user-data or meta-data (host/common/render-seed.py writes them)."
    fi
    rm -f "$iso"   # hdiutil won't overwrite
    hdiutil makehybrid -quiet -o "$iso" -iso -joliet \
        -default-volume-name cidata \
        -iso-volume-name      CIDATA \
        -joliet-volume-name   cidata \
        "$stage" \
        || die "hdiutil couldn't build the seed ISO $iso from $stage (see above)."
    [ -s "$iso" ] || die "hdiutil didn't write the seed ISO $iso."
}

backend_create_vm() {
    local bundle="$UTM_DOCS/$VM_NAME.utm" staged_root="$BUILD_DIR/staged-bundle"
    local stage="$BUILD_DIR/staged-bundle/$VM_NAME.utm" iso i
    mkdir -p "$BUILD_DIR" || die "Couldn't create $BUILD_DIR."
    fetch_iso "$ISO_CACHE_DIR"
    iso="${ISO_PATH:-$ISO_CACHE_DIR/$ISO_FILENAME}"
    [ -f "$iso" ] || die "The installer ISO isn't at $iso after the download."

    # The complete bundle is staged first: UTM must never see a partial one.
    info "Staging the VM bundle at $(tilde "$stage")..."
    # Only this VM's: another setup.sh run may be staging its own VM next to it
    rm -rf "$stage"
    mkdir -p "$stage/Data" || die "Couldn't create $stage."
    mac_build_seed_iso "$SEED_STAGE" "$stage/Data/seed.iso"
    ok "Seed ISO built ($(mac_du "$stage/Data/seed.iso"))."
    mac_make_disk "$stage/Data/disk.qcow2" "$VM_DISK_GIB" \
        || die "Couldn't create the disk image (see above)."
    ok "$VM_DISK_GIB GiB disk image created."
    # A blank UEFI variable store: the same template UTM copies into a new VM.
    if ! cp "$EFI_VARS_SRC" "$stage/Data/efi_vars.fd" \
            || ! chmod u+w "$stage/Data/disk.qcow2" "$stage/Data/efi_vars.fd"; then
        die "Couldn't copy UTM's UEFI variable store $EFI_VARS_SRC into the bundle."
    fi
    # A hard link saves copying the ISO (the cache is in BUILD_DIR too); cp only
    # if the filesystem has no hard links. If BUILD_DIR is on another volume than
    # UTM's folder, the mv below copies the ISO into the bundle anyway.
    ln "$iso" "$stage/Data/ubuntu.iso" 2>/dev/null || cp "$iso" "$stage/Data/ubuntu.iso" \
        || die "Couldn't put the installer ISO into the bundle (is $(tilde "$BUILD_DIR")'s volume full?)."

    MAC_VM_UUID="$(mac_uuid)"
    mac_render_plist "$stage/config.plist" "$MAC_VM_UUID" \
        || die "Rendering host/mac/template.plist failed (see above); nothing was added to UTM."
    ok "config.plist rendered and passes plutil -lint."
    # Quarantine and other attributes from the download would follow the files
    # into UTM's sandbox.
    xattr -cr "$stage" || die "Couldn't clear the extended attributes of $stage (xattr -cr)."

    # The name was free when setup.sh started; never replace a VM that
    # appeared since (the ISO download can take a while).
    if [ -e "$bundle" ] || "$UTMCTL" status "$VM_NAME" >/dev/null 2>&1; then
        die "A VM named '$VM_NAME' appeared in UTM while setup.sh was running, so nothing was moved into UTM. The staged bundle is at $(tilde "$stage"); run setup.sh again with another name."
    fi
    info "Moving the bundle into UTM's folder ($(tilde "$bundle"))..."
    { mkdir -p "$UTM_DOCS" && mv "$stage" "$bundle"; } \
        || die "Couldn't move the staged bundle into $(tilde "$UTM_DOCS") (if macOS asked whether your terminal may access other apps' data, allow it and run setup.sh again)."
    rmdir "$staged_root" 2>/dev/null || true

    # From here on the VM's bundle is in UTM's folder: a problem starting it
    # goes into VM_START_PROBLEM, so common.sh still shows the next steps.
    info "Opening it with UTM..."
    if ! open -a "$UTM_APP" "$bundle"; then
        VM_START_PROBLEM="UTM couldn't open $(tilde "$bundle"); open it in Finder to add it to UTM, then start it there."
        return 0
    fi
    i=0
    until "$UTMCTL" status "$MAC_VM_UUID" >/dev/null 2>&1; do
        i=$(( i + 1 ))
        if (( i >= MAC_REGISTER_TRIES )); then
            VM_START_PROBLEM="UTM didn't list it after $(( MAC_REGISTER_TRIES * 2 ))s. Its bundle is at $(tilde "$bundle"): open it in Finder to add it to UTM, then start it there."
            return 0
        fi
        sleep 2
    done
    ok "UTM lists the VM '$VM_NAME'."

    info "Starting the VM..."
    if ! "$UTMCTL" start "$MAC_VM_UUID"; then
        VM_START_PROBLEM="utmctl couldn't start it (see above); start '$VM_NAME' in UTM's window instead (▶)."
        return 0
    fi
    mac_wait_started
}

# utmctl start exits 0 even when the VM didn't start (it only prints UTM's
# error), so wait until UTM reports the VM as started (else VM_START_PROBLEM).
mac_wait_started() {
    local i=0 status=""
    while :; do
        status="$("$UTMCTL" status "$MAC_VM_UUID" 2>/dev/null)" || status=""
        status=${status%%$'\n'*}
        status="$(trim "$status")"
        [ "$status" != started ] || break
        i=$(( i + 1 ))
        if (( i >= MAC_START_TRIES )); then
            [ -n "$status" ] || status="in a state utmctl doesn't report"
            VM_START_PROBLEM="UTM didn't start it (after $(( MAC_START_TRIES * 2 ))s it's $status). It's in UTM now: start it in UTM's window (▶), which shows why if it can't start."
            return 0
        fi
        sleep 2
    done
    ok "The VM is running."
}

# The install runs in UTM after setup.sh ends, so how to follow it goes at the bottom. No serial.log
# as on Linux: the VM has no serial port, and the installer's kernel command line (console=ttyS0)
# can't be set without custom QEMU arguments.
backend_last_steps() {
    echo
    important "Follow the install in the VM: open a terminal there (Ctrl+Alt+T) and run:"
    show_command "journalctl -f"
}

backend_next_steps() {
    if [ "$GUEST_ARCH" = x86_64 ]; then
        # The Xubuntu live desktop doesn't open the installer by itself.
        info "In the VM's UTM window, double-click the install icon on the desktop, then click Install"
        note "when the installer asks. The rest is automatic; the VM restarts into Xubuntu's login"
        note "screen when it's done."
    else
        info "In the VM's UTM window, click Install when the installer asks. The rest is automatic"
        note "(the switch to Xubuntu downloads it, so it takes a while); the VM restarts into Xubuntu's"
        note "login screen when it's done."
    fi
    note "Later: start UTM and double-click '$VM_NAME', or run: $UTMCTL start $VM_NAME"
    note "Its address, once it's running: $UTMCTL ip-address $VM_NAME"
}
