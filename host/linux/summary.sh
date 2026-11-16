# shellcheck shell=bash
# The summary rows and the dry run's report.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

backend_summary() {
    local folder="$LINUX_STORAGE_DIR (disk.qcow2, seed.iso, serial.log)" display
    if [ -d "$LINUX_STORAGE_DIR" ]; then
        folder="$folder, a folder that's there already (it holds no VM's files)"
    else
        folder="$folder, a new folder"
    fi
    linux_pick_render_node
    linux_pick_osinfo
    if [ -n "$LINUX_RENDER_NODE" ]; then
        display="SPICE with 3D acceleration (virgl) on the $LINUX_RENDER_DESC ($LINUX_RENDER_NODE). Code in the VM can reach this host's graphics stack; --no-3d turns it off."
    elif [ "$GPU_ACCEL" != true ]; then
        display="SPICE without 3D acceleration (--no-3d): the VM renders in software"
    else
        display="SPICE without 3D acceleration (no Intel or AMD GPU render node; NVIDIA's isn't used)"
    fi
    row "VM files" "$folder"
    row "Install" "$LINUX_INSTALL_TIME; the installer ISO is cached in $ISO_CACHE_DIR for every VM (--remove keeps it)"
    row "Display" "$display"
    if linux_nested_on; then
        row "Nested KVM" "on, so sb-agent can run VMs and emulators through /dev/kvm. They run on this host's KVM, which reaches parts of this host's kernel that other code in the VM can't. setup.sh has no option to leave it out (docs/linux-host.md, \"What it opens to agents\")."
    else
        row "Nested KVM" "off on this host (see the warning above), so the VM has no /dev/kvm."
    fi
    if [ "$LINUX_OSINFO_INSTALL" = true ]; then
        row "OS id" "$LINUX_OSINFO (setup.sh installs its definition into /etc/osinfo)"
    elif [ "$LINUX_OSINFO" != "$LINUX_OSINFO_WANT" ]; then
        row "OS id" "$LINUX_OSINFO (virt-install doesn't know $LINUX_OSINFO_WANT)"
    fi
}

# What virt-install does with the folder $1 ($2 names it) when it uses a file there (a disk, or the
# --location ISO): uses the libvirt storage pool that has the folder already, else registers one,
# named after the folder, with -1, -2... added when another pool has that name (virtinst's
# diskbackend.manage_path). $3: the name the other folder's new pool would get, if any.
linux_pool_note() {
    local pool
    if pool="$(linux_pool_for_dir "$1")"; then
        printf "uses libvirt's storage pool '%s' for %s %s" "$pool" "$2" "$1"
        return 0
    fi
    pool="$(basename "$1")"
    if [ "$pool" = "${3:-}" ]; then
        # the other folder virt-install registers has the same last part; one of them gets -1
        printf "registers %s %s as libvirt storage pool '%s' or '%s-1'" "$2" "$1" "$pool" "$pool"
    elif linux_virsh_ro pool-info "$pool" >/dev/null 2>&1; then
        printf "registers %s %s as a libvirt storage pool, '%s-1' or the next free name (another pool has '%s')" "$2" "$1" "$pool" "$pool"
    else
        printf "registers %s %s as libvirt storage pool '%s'" "$2" "$1" "$pool"
    fi
}

# What a real run would do, including the exact virt-install command. It only PRINTS that
# command: virt-install defines (and starts and autostarts) a storage pool for a new disk's folder
# while it parses its options, even with --dry-run or --print-xml.
backend_dry_run_report() {
    local iso="$ISO_CACHE_DIR/$ISO_FILENAME" pool_note vm_pool iso_pool
    linux_pick_render_node
    linux_pick_osinfo
    [ -d "$LINUX_STORAGE_DIR" ] || LINUX_DIR_CREATED=true    # as a real run would
    linux_virt_install_args "$iso"
    # The VM's folder and the ISO cache each get a pool unless libvirt has one for it already
    vm_pool=""; iso_pool=""
    linux_pool_for_dir "$LINUX_STORAGE_DIR" >/dev/null || vm_pool="$(basename "$LINUX_STORAGE_DIR")"
    linux_pool_for_dir "$ISO_CACHE_DIR" >/dev/null || iso_pool="$(basename "$ISO_CACHE_DIR")"
    pool_note="virt-install $(linux_pool_note "$LINUX_STORAGE_DIR" "the VM's folder" "$iso_pool")"
    if [ "$LINUX_DIR_CREATED" = true ]; then
        pool_note="$pool_note, which --remove deletes with the folder"
    else
        pool_note="$pool_note, which --remove keeps, like the folder that was there before"
    fi
    [ -z "$iso_pool" ] \
        || pool_note="$pool_note, and $(linux_pool_note "$ISO_CACHE_DIR" "the ISO cache" "$vm_pool"), which stays for the next VMs"

    info "A real run would now:"
    note "ask for your sudo password (sudo -v)"
    if [ -f "$iso" ]; then
        note "use the cached installer ISO $iso (shared by every VM; after checking it against SHA256SUMS)"
    else
        note "download $ISO_FILENAME (about $ISO_ROOM_GIB GiB) from $ISO_URL_BASE into the shared cache $ISO_CACHE_DIR (--remove keeps it) and check it against SHA256SUMS"
    fi
    if [ -d "$LINUX_STORAGE_DIR" ]; then
        note "put the VM's files into the existing folder $LINUX_STORAGE_DIR (it holds no VM's files)"
    else
        note "create the folder $LINUX_STORAGE_DIR (root's, mode 0755)"
    fi
    [ "$LINUX_OSINFO_INSTALL" != true ] \
        || note "install $LINUX_OSINFO_XML as /etc/osinfo/os/ubuntu.com/$(basename "$LINUX_OSINFO_XML") (virt-install doesn't know $LINUX_OSINFO_WANT yet)"
    # Building the seed disc changes nothing, so do it (in the dry run's temporary folder) to check it.
    if [ -n "${TEMP_DIR:-}" ] && [ -d "$TEMP_DIR" ] && [ -d "${SEED_STAGE:-}" ]; then
        linux_build_seed_iso "$SEED_STAGE" "$TEMP_DIR/seed.iso"
        note "install the seed disc (label cidata; built and checked just now: $(( $(wc -c <"$TEMP_DIR/seed.iso") / 1024 )) KiB) as $LINUX_STORAGE_DIR/seed.iso"
    else
        note "build the seed disc (label cidata) from the rendered seed files and install it as $LINUX_STORAGE_DIR/seed.iso"
    fi
    note "run this ($pool_note):"
    linux_print_command "sudo virt-install" "${LINUX_VI_ARGS[@]}"
    note "then eject the seed disc and start the VM ($LINUX_VIRSH start $VM_NAME)"
}
