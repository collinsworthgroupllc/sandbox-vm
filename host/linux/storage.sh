# shellcheck shell=bash
# The storage folder: where the VM's files go (/mnt/NAME or --storage DIR), and checking it.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# The default folder for a VM name: /mnt/<NAME>
linux_default_storage_dir() {
    echo "/mnt/$1"
}

# Succeeds if the folder $1 is a mount point now, or one listed in /etc/fstab: a drive's folder.
linux_mount_point() {
    mountpoint -q -- "$1" 2>/dev/null || findmnt -s -n -M "$1" >/dev/null 2>&1
}

# The folder $1 or the nearest folder above it that /etc/fstab lists as a mount point but has
# nothing mounted now, on stdout; fails if there's none.
linux_unmounted_fstab_dir() {
    local d="$1"
    while :; do
        if findmnt -s -n -M "$d" >/dev/null 2>&1 && ! mountpoint -q -- "$d" 2>/dev/null; then
            echo "$d"
            return 0
        fi
        [ "$d" != / ] && [ "$d" != . ] || return 1
        d="$(dirname "$d")"
    done
}

# The folder the VM named $1 gets: --storage DIR (made absolute, with symlinks resolved, so the
# checks below see the folder the files really go into: a link into another VM's folder, or to
# /mnt, is caught like the folder itself), else the default.
linux_storage_dir() {
    local dir="${OPT_STORAGE:-}"
    if [ -z "$dir" ]; then
        linux_default_storage_dir "$1"
        return 0
    fi
    case "$dir" in /*) ;; *) dir="$PWD/$dir" ;; esac
    python3 -I -c 'import os, sys; print(os.path.realpath(sys.argv[1]))' "$dir"
}

# Folders shared with other things, which are never a VM's own folder.
linux_shared_folder() {
    case "$1" in
      /|/mnt|/media|/home|/root|/tmp|/var|/var/tmp|/var/lib|/var/lib/libvirt|/var/lib/libvirt/images|\
      /var/lib/libvirt/boot|/var/cache|"$LINUX_ISO_CACHE_DIR"|/usr|/usr/*|/etc|/etc/*|/boot|/boot/*|\
      /opt|/srv|/proc|/proc/*|/sys|/sys/*|/dev|/dev/*|/run|/run/*|"${HOME:-/nonexistent}")
        return 0 ;;
    esac
    return 1
}

# The name of the first file in the folder $1 that belongs to a VM (a disk, a seed disc, a serial
# log); fails if there's none.
linux_vm_file_in() {
    local f
    for f in "$1"/*.qcow2 "$1"/*.img "$1"/*.raw "$1"/seed.iso "$1"/*-seed.iso \
             "$1"/serial.log "$1"/*-serial.log; do
        if [ -e "$f" ]; then
            basename "$f"
            return 0
        fi
    done
    return 1
}

# Succeeds if the --storage folder $1 holds a VM's files (common.sh then suggests another folder
# for a new VM next to the old one).
backend_storage_has_vm_files() {
    linux_vm_file_in "$1" >/dev/null
}

# Checks LINUX_STORAGE_DIR can hold this VM: a plain path (virt-install splits its options at
# commas and quotes), not a shared system folder, no other VM's files in it, reachable by QEMU.
linux_check_storage_dir() {
    local dir="$LINUX_STORAGE_DIR" f entry owner="" path="" parent kind="" blocked="" mode="" unmounted
    # The characters listed out (names.sh's ALNUM): a range such as A-Z follows the locale in
    # bash's =~, and in a UTF-8 one it also matches é and other letters.
    local path_re="^/[$ALNUM._+-][$ALNUM._/+-]*\$"
    if ! [[ "$dir" =~ $path_re ]]; then
        linux_fact_problem "The VM's folder '$dir' can only use letters, digits and . _ + - / (virt-install can't take spaces, commas or quotes in paths). Pick another with --storage DIR."
        return 0
    fi
    if linux_shared_folder "$dir"; then
        linux_fact_problem "The VM's folder can't be $dir: that folder is shared with other things. Use a folder of its own, e.g. --storage /mnt/$VM_NAME."
        return 0
    fi
    # A drive's mount point (the folder or one above it) that has nothing mounted now: the files
    # would go onto the filesystem below it and vanish from view (the VM with them) once the drive
    # is mounted.
    if unmounted="$(linux_unmounted_fstab_dir "$dir")"; then
        linux_fact_problem "$unmounted is a mount point in /etc/fstab, but nothing is mounted there now, so the VM's files in $dir would be hidden once the drive is mounted. Mount it first (sudo mount $unmounted), or pick another folder with --storage DIR."
        return 0
    fi
    if [ -e "$dir" ] && [ ! -d "$dir" ]; then
        linux_fact_problem "$dir exists but isn't a folder. Pick another folder with --storage DIR."
        return 0
    fi
    if [ -d "$dir" ]; then
        if [ ! -r "$dir" ] || [ ! -x "$dir" ]; then
            linux_fact_problem "Can't look inside $dir to check it holds no other VM's files. Pick another folder with --storage DIR, or let everyone read it (sudo chmod 755 $dir)."
            return 0
        fi
        # Never reuse another VM's files: a disk or seed disc here belongs to some VM, maybe one
        # still in use.
        if f="$(linux_vm_file_in "$dir")"; then
            linux_fact_problem "$dir already holds a VM's files ($f), and setup.sh never reuses them. Pick another name (-n) or folder (--storage DIR), or delete that VM first ($(setup_cmd) --remove NAME, if setup.sh made it)."
            return 0
        fi
    fi
    # Nor share a folder with another VM, in either direction (a disk in a shared folder such as
    # /var/lib/libvirt/images doesn't make that a VM's own folder). A scan that failed lists no VM's
    # files, so these checks would pass on nothing. (Without libvirt, the preconditions say so.)
    if [ "${LINUX_DOM_SCAN:-}" != ok ] && [ "${LINUX_LIBVIRT_OK:-}" = true ]; then
        linux_fact_problem "libvirt didn't list its VMs and their disks, so setup.sh can't check that no other VM uses $dir. Nothing was created; try again."
        return 0
    fi
    for entry in ${LINUX_DOM_FILES[@]+"${LINUX_DOM_FILES[@]}"}; do
        IFS=$'\t' read -r _ owner _ _ path <<<"$entry"
        parent="$(dirname "$path")"
        case "$path" in
          "$dir"/*)
            linux_fact_problem "The VM '$owner' uses $path, inside $dir. Pick another name (-n) or folder (--storage DIR)."
            return 0 ;;
        esac
        linux_shared_folder "$parent" && continue
        case "$dir/" in
          "$parent"/*)
            linux_fact_problem "$dir would be inside the folder of the VM '$owner' ($parent). Pick a folder of its own with --storage DIR."
            return 0 ;;
        esac
    done
    # QEMU runs as libvirt-qemu and opens the disk itself, so every folder on the way must let it
    # through. Ubuntu's home folders (0750) don't: a VM there fails to start with "Permission
    # denied", and only the Virtual Machine Manager GUI offers to fix that.
    if IFS=$'\t' read -r kind blocked mode < <(python3 -I "$LINUX_DIR/qemu-path-access.py" "$dir"); then
        if [ "$kind" = acl ]; then
            warn "$blocked (mode $mode) has an ACL; if the VM can't start (\"Permission denied\"), let QEMU through with: sudo setfacl -m u:libvirt-qemu:x $blocked"
        else
            linux_fact_problem "QEMU (user libvirt-qemu) can't get through $blocked (mode $mode) to the VM's folder $dir. Use a folder outside your home folder (e.g. the default, under /mnt), or let QEMU through with: sudo setfacl -m u:libvirt-qemu:x $blocked"
        fi
    fi
}
