# shellcheck shell=bash
# Creating the VM: the seed ISO, virt-install, a failed install, and the next steps.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# The seed disc: cloud-init's nocloud datasource finds it by its volume label, which must be
# "cidata"; Joliet and Rock Ridge keep the files' names and modes.
linux_build_seed_iso() {
    local stage="$1" iso="$2" out=""
    [ -d "$stage" ] || die "The seed folder $stage doesn't exist."
    rm -f "$iso"
    # xorriso prints its banner even with -quiet, so its output is shown only when it fails.
    out="$(xorriso -as mkisofs -quiet -o "$iso" -V cidata -J -r "$stage" 2>&1)" \
        || die "Couldn't build the seed disc $iso from $stage: $out"
}

# The checks on the name and the VM's folder again, right before a real run uses them (the summary
# may be a while ago, and another setup.sh run may have made a VM since), with a fresh look at
# libvirt's VMs: no VM of that name or hostname, no VM's files in the folder, no drive unmounted
# under it, and the default folder still missing or empty, not a link or a mount point (as for
# backend_name_taken). $1: what's left, for the message. Nothing here suggests deleting anything:
# what changed during this run isn't a leftover of an earlier one.
linux_recheck_storage_dir() {
    local dir="$LINUX_STORAGE_DIR" clash
    linux_scan_domain_files
    if clash="$(linux_name_clash "$VM_NAME")"; then
        die "libvirt has a VM named '${clash#* }' now, made since the summary (by another setup.sh run?), so setup.sh leaves it as it is and stops. $1 Run setup.sh again for another name."
    fi
    linux_check_storage_dir
    if [ -z "${OPT_STORAGE:-}" ] && { linux_in_use "$dir" || linux_mount_point "$dir"; }; then
        die "$dir changed since the summary (it's now a symbolic link, a mount point, or holds files), so setup.sh won't put the VM there. $1 Run setup.sh again for another name."
    fi
}

# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_create_vm() {
    local dir="$LINUX_STORAGE_DIR" seed_tmp uuid target="" rc=0
    info "setup.sh needs sudo for the ISO cache, the VM's folder and virt-install."
    sudo -v || die "sudo failed: a wrong password, or this account may not use sudo. setup.sh needs it for the ISO cache, the VM's folder and virt-install;" \
        "if you may not use it, $(linux_sudo_hint)." \
        "Nothing of the VM was created."
    # The VM's folder again, before anything changes: no other VM's files may have moved in
    # since the summary
    linux_recheck_storage_dir "Nothing of the VM was created."

    # Installer ISO next, before anything of this VM exists: the download takes a while and may
    # be stopped. It's cached for every VM in a root-owned folder outside the VMs' folders (fetch_iso
    # creates it).
    fetch_iso "$ISO_CACHE_DIR"
    # A long download can outlast sudo's remembered password
    sudo -v || die "sudo failed. Nothing of the VM was created yet (the checked ISO stays in $ISO_CACHE_DIR for the next run)."

    linux_recheck_storage_dir "Nothing of the VM was created yet (the checked ISO stays in $ISO_CACHE_DIR for the next run)."   # once more, after the download
    if [ -d "$dir" ]; then
        LINUX_DIR_CREATED=false
    else
        info "Creating $dir..."
        # -m sets only the last folder's mode; missing ones above it get the umask's, which sudo
        # keeps (a 077 umask would make them 0700, and QEMU couldn't reach the disk).
        sudo sh -c 'umask 022 && exec install -d -m 0755 "$1"' sh "$dir" || die "Couldn't create $dir."
        LINUX_DIR_CREATED=true
    fi

    linux_pick_osinfo
    [ "$LINUX_OSINFO_INSTALL" != true ] || linux_install_osinfo

    # Built in common.sh's temporary folder (removed when setup.sh exits), next to the seed files.
    info "Building the seed disc..."
    if [ -n "${TEMP_DIR:-}" ] && [ -d "$TEMP_DIR" ]; then
        seed_tmp="$TEMP_DIR/seed.iso"
    else
        seed_tmp="$(mktemp "${TMPDIR:-/tmp}/sandbox-vm-seed.XXXXXX")" || die "Couldn't create a temporary file."
    fi
    linux_build_seed_iso "$SEED_STAGE" "$seed_tmp"
    if ! sudo install -m 644 "$seed_tmp" "$dir/seed.iso"; then
        rm -f "$seed_tmp"
        die "Couldn't copy the seed disc to $dir/seed.iso."
    fi
    rm -f "$seed_tmp"

    linux_pick_render_node
    [ -n "$LINUX_RENDER_NODE" ] || [ "$GPU_ACCEL" != true ] ||
        warn "No Intel or AMD GPU render node found; creating the VM without 3D acceleration."
    linux_virt_install_args "${ISO_PATH:-$ISO_CACHE_DIR/$ISO_FILENAME}"
    info "Creating a ${VM_DISK_GIB} GiB disk and installing Xubuntu ($LINUX_INSTALL_TIME)..."
    note "The install usually runs by itself in the background. The VM's window (in Virtual Machine Manager, double-click '$VM_NAME') may show only static or a desktop with an install icon the whole time, so its log, not the window, shows whether it's working."
    note "Double-click that install icon only if the log has shown no new lines for a few minutes and the window has no installer open."
    echo
    # Last before virt-install's few lines, so it stays near the bottom of the terminal
    important "Follow the install in its log, in another terminal:"
    show_command "sudo tail -F $(shown_path "$dir/serial.log")"
    echo
    # With sudo, though the libvirt group can use libvirt: as an ordinary user virt-install can't
    # write to /var/lib/libvirt/boot, so it unpacks the installer's kernel under ~/.cache/virt-manager,
    # which QEMU's user (libvirt-qemu) normally can't read
    LINUX_POOL_BEFORE="$(linux_pool_for_dir "$dir")" || LINUX_POOL_BEFORE=""   # for linux_install_failed
    sudo virt-install "${LINUX_VI_ARGS[@]}" || rc=$?
    (( rc == 0 )) || linux_install_failed "$rc"

    uuid="$(linux_domain_uuid "$VM_NAME")" \
        || die "virt-install finished, but libvirt has no VM named '$VM_NAME'. See $dir/serial.log (sudo less $dir/serial.log)."
    # The seed disc is only needed during the install; eject it so cloud-init in the installed
    # system never sees the installer's user-data.
    target="$(linux_virsh_ro domblklist "$uuid" --details 2>/dev/null \
        | awk -v p="$dir/seed.iso" '$2 == "cdrom" && $4 == p {print $3}')" || target=""
    if [ -n "$target" ]; then
        linux_virsh change-media "$uuid" "$target" --eject --config >/dev/null \
            || warn "Couldn't eject the seed disc ($target). It does no harm while it stays, as cloud-init is off in the installed VM, but you can eject it in Virtual Machine Manager."
    else
        warn "Couldn't find the seed disc ($dir/seed.iso) in the VM to eject it. It does no harm if it stays, as cloud-init is off in the installed VM, but you can check in Virtual Machine Manager that no CD holds it."
    fi
    info "Installation complete. Starting $VM_NAME..."
    # The VM is installed: a problem starting it goes into VM_START_PROBLEM, so common.sh still
    # shows the next steps
    linux_virsh start "$uuid" >/dev/null \
        || VM_START_PROBLEM="virsh couldn't start it (see above). Start it in Virtual Machine Manager or with: $LINUX_VIRSH start $VM_NAME"
}

# virt-install failed: say what's left and how to clean it up. Without a VM, --remove can't help:
# the hint names the files, and the storage pool virt-install made for the folder (it defines,
# starts and autostarts one). A pool the folder had before this run stays, as --remove keeps it.
linux_install_failed() {
    local rc="$1" dir="$LINUX_STORAGE_DIR" pool="" pool_cmds=""
    if linux_domain_uuid "$VM_NAME" >/dev/null; then
        die "virt-install failed (exit $rc). The installer's log is $dir/serial.log (sudo less $dir/serial.log). To delete the half-made VM and try again: $(setup_cmd) --remove $VM_NAME"
    fi
    if pool="$(linux_pool_for_dir "$dir")" &&
            { [ "$LINUX_DIR_CREATED" = true ] || [ "$pool" != "${LINUX_POOL_BEFORE:-}" ]; }; then
        pool_cmds="; $LINUX_VIRSH pool-destroy $pool; $LINUX_VIRSH pool-undefine $pool"
    fi
    if [ "$LINUX_DIR_CREATED" = true ]; then
        die "virt-install failed (exit $rc) before it defined the VM. To try again, delete what it left${pool_cmds:+ (and the storage pool it made for $dir)}: sudo rm -r $dir$pool_cmds"
    else
        die "virt-install failed (exit $rc) before it defined the VM. To try again, delete what it left${pool_cmds:+ (and the storage pool it made for $dir)}: sudo rm -f $dir/disk.qcow2 $dir/seed.iso $dir/serial.log$pool_cmds"
    fi
}

# The install is done by now, so there's no log to follow
backend_last_steps() { :; }

backend_next_steps() {
    local ip=""
    info "Open the VM in Virtual Machine Manager (virt-manager): double-click '$VM_NAME'."
    if command -v virt-viewer >/dev/null 2>&1; then
        note "or run: virt-viewer --connect $LINUX_URI $VM_NAME"
    else
        note "or install virt-viewer (sudo apt install virt-viewer) and run: virt-viewer --connect $LINUX_URI $VM_NAME"
    fi
    note "If the desktop doesn't follow the window's size, turn on View → Scale Display → Auto resize VM with window (prepare-host.sh makes that the default); the VM then resizes its desktop itself."
    # Right after the start, a bridged VM's address usually isn't known yet (libvirt keeps no lease
    # for it, and the guest agent isn't up); then say how to look it up once the VM has booted.
    if ip="$(linux_vm_ip "$VM_NAME")"; then
        note "Its address: $ip"
    elif [ "${NETWORK_MODE:-nat}" = nat ]; then
        note "Its address, once it has booted: $LINUX_VIRSH domifaddr $VM_NAME (or in the VM: ip -4 addr)"
    else
        note "Its address, once it has booted: $LINUX_VIRSH domifaddr $VM_NAME --source agent (or in the VM: ip -4 addr)"
    fi
}
