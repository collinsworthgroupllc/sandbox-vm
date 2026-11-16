# shellcheck shell=bash
# The host checks: the preconditions, libvirt's default network, VM names.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# --help's host section can always be shown: nothing here has to be started for it, unlike UTM on a
# Mac
backend_help_ready() {
    return 0
}

backend_preconditions() {
    local cmd missing="" user groups_now groups_db g err="" v=""
    if [ "$(id -u)" -eq 0 ]; then
        linux_problem "setup.sh is running as root. Run it as your normal user: it asks for your sudo password when it needs it, and the VM gets your SSH keys from your ~/.ssh."
    fi
    if [ "$HOST_ARCH" != x86_64 ]; then
        linux_problem "This host's CPU is $HOST_ARCH; on Linux, setup.sh supports x86_64 hosts only."
    fi
    if [ ! -e /dev/kvm ]; then
        linux_problem "/dev/kvm is missing, so KVM can't run VMs. Turn on virtualization (Intel VT-x, or AMD-V/SVM) in the computer's BIOS/UEFI setup; kvm-ok (sudo apt install cpu-checker) shows what's missing."
    elif [ ! -r /dev/kvm ] || [ ! -w /dev/kvm ]; then
        linux_problem "You can't use /dev/kvm. Run $(linux_prepare_cmd) (it adds you to the kvm group), then log out and back in."
    fi
    # qemu-img: libvirt needs it to create the qcow2 disk (qemu-system-x86 only recommends it)
    for cmd in virsh virt-install qemu-img xorriso python3 curl sudo ip; do
        command -v "$cmd" >/dev/null 2>&1 || missing="$missing $cmd"
    done
    if [ -n "$missing" ]; then
        linux_problem "Missing commands:$missing. Run $(linux_prepare_cmd) to install them, then log out and back in (it doesn't install python3, sudo or ip: they come with Ubuntu, in the packages python3, sudo and iproute2)."
    fi

    # id -nG lists this login session's groups; id -nG USER reads /etc/group now. A group you were
    # just added to only reaches your programs after you log in again.
    user="$(id -un)"
    groups_now=" $(id -nG) "
    groups_db=" $(id -nG "$user" 2>/dev/null) "
    for g in libvirt kvm; do
        case "$groups_now" in *" $g "*) continue ;; esac
        case "$groups_db" in
          *" $g "*) linux_problem "You're in the $g group, but this login session doesn't have it yet. Log out and back in (or reboot), then run setup.sh again." ;;
          *)        linux_problem "You're not in the $g group. Run $(linux_prepare_cmd) (it adds you), then log out and back in." ;;
        esac
    done

    # sudo, for the ISO cache, the VM's folder and virt-install: not run here (a dry run runs no
    # sudo), so only the groups Ubuntu's (and Fedora's) sudoers allow are looked for, and only for
    # a warning: the right can also come from a rule for this user (/etc/sudoers.d, LDAP).
    case "$groups_now$groups_db" in
      *" sudo "*|*" admin "*|*" wheel "*) ;;
      *) warn "You're not in the sudo group, and setup.sh needs sudo for the ISO cache, the VM's folder and virt-install. If sudo doesn't let you in, $(linux_sudo_hint)." ;;
    esac

    # Ask libvirt itself, not systemctl: libvirtd is socket-activated and exits when idle.
    if command -v virsh >/dev/null 2>&1 && [[ "$groups_now" == *" libvirt "* ]]; then
        if err="$(linux_virsh uri 2>&1 >/dev/null)"; then
            LINUX_LIBVIRT_OK=true
        else
            err="$(echo "${err:-no reason given}" | tr '\n' ' ')"
            linux_problem "Can't connect to libvirt ($LINUX_URI): $err. If libvirt isn't installed, run $(linux_prepare_cmd); otherwise start it with: $LINUX_START_LIBVIRT"
        fi
    fi

    # 4.0 is the first virt-install with --osinfo that builds --location ISOs with xorriso.
    if command -v virt-install >/dev/null 2>&1; then
        v="$(virt-install --version 2>/dev/null)" || v=""
        case "$v" in
          [4-9].*|[1-9][0-9].*) ;;
          *) linux_problem "virt-install ${v:-(unknown version)} is too old: setup.sh needs 4.0 or newer (Ubuntu 22.04 and later have it). Upgrade the host, then run $(linux_prepare_cmd)." ;;
        esac
    fi

    if [ "$LINUX_LIBVIRT_OK" = true ] && [ "${NETWORK_MODE:-nat}" = nat ]; then
        linux_check_default_network
    fi

    # Nested virtualization lets the VM run VMs of its own (the Android emulator). Ubuntu turns it
    # on by default; only warn, rather than change the host's kernel module settings.
    if [ -e /dev/kvm ] && ! linux_nested_on; then
        warn "Nested virtualization is off on this host, so KVM won't work inside the VM (the Android emulator needs it). To turn it on: echo 'options kvm_intel nested=1' | sudo tee /etc/modprobe.d/kvm-nested.conf (kvm_amd on AMD), then reboot."
    fi
    return 0
}

# Whether this host's kvm module lets a VM run KVM itself (nested virtualization)
linux_nested_on() {
    case "$(cat /sys/module/kvm_intel/parameters/nested /sys/module/kvm_amd/parameters/nested 2>/dev/null || true)" in
      Y*|1*) return 0 ;;
      *) return 1 ;;
    esac
}

# NAT uses libvirt's network "default": it must exist and run (and should start at boot).
linux_check_default_network() {
    local net_info="" active="" autostart=""
    if ! net_info="$(linux_virsh_ro net-info default 2>/dev/null)"; then
        linux_problem "libvirt has no network named 'default', which --network nat uses. Create it with: $LINUX_VIRSH net-define /usr/share/libvirt/networks/default.xml; $LINUX_VIRSH net-start default; $LINUX_VIRSH net-autostart default"
        return 0
    fi
    active="$(awk '/^Active:/ {print $2}' <<<"$net_info")"
    autostart="$(awk '/^Autostart:/ {print $2}' <<<"$net_info")"
    if [ "$active" != yes ]; then
        linux_problem "libvirt's 'default' network (used by --network nat) isn't running. Start it, and have it start at boot, with: $LINUX_VIRSH net-start default; $LINUX_VIRSH net-autostart default"
    elif [ "$autostart" != yes ]; then
        warn "libvirt's 'default' network doesn't start at boot, so after a reboot the VM can't start until you run: $LINUX_VIRSH net-start default. To fix that for good: $LINUX_VIRSH net-autostart default"
    fi
}

# Succeeds if $1 exists and isn't an empty folder: a file, a symbolic link (to whatever: the files
# would land in its target), a folder with anything in it, or one that can't be looked into.
linux_in_use() {
    [ ! -L "$1" ] || return 0
    [ -e "$1" ] || return 1
    [ -d "$1" ] && [ -r "$1" ] && [ -x "$1" ] || return 0
    [ -n "$(ls -A "$1" 2>/dev/null)" ]
}

# The libvirt VM named exactly $1 ("exact NAME"), else one whose name gives the same hostname
# ("hostname NAME": it differs only in case, '.', '_' or a trailing '-', and the guest's hostname is
# hostname_of NAME, in host/common/vm-name.sh); fails if there's neither.
linux_name_clash() {
    local uuid name want same="" domains
    want="$(hostname_of "$1")"
    domains="$(linux_list_domains --all)" || exit 1
    while read -r uuid name; do
        [ -n "$uuid" ] || continue
        if [ "$name" = "$1" ]; then
            echo "exact $name"
            return 0
        fi
        [ -n "$same" ] || [ "$(hostname_of "$name")" != "$want" ] || same="$name"
    done <<<"$domains"
    [ -n "$same" ] || return 1
    echo "hostname $same"
}

# Taken: libvirt has a VM of that name, or one whose name gives the same hostname (two VMs called
# xubuntu26-sb1 on one network are easy to mix up, and to --remove the wrong one), or (without
# --storage) the name's default folder /mnt/<NAME> isn't empty, so it may hold a VM's files or
# leftovers, or it's a drive's mount point. An empty one, e.g. left by a run that stopped early, is
# used again. With --storage, backend_host_facts checks that folder instead.
backend_name_taken() {
    local dir
    linux_name_clash "$1" >/dev/null && return 0
    [ -z "${OPT_STORAGE:-}" ] || return 1
    dir="$(linux_default_storage_dir "$1")"
    linux_in_use "$dir" || linux_mount_point "$dir" || return 1
    # backend_name_taken_why then asks which VMs keep files there, from a subshell (common.sh's
    # $(...)), where a scan wouldn't be kept for the next name: scan here, once
    [ -n "${LINUX_DOM_SCAN:-}" ] || linux_scan_domain_files
}

# Why the name $1 is taken although libvirt has no VM of exactly that name, and how to free it
# (common.sh asks, and adds "pick another name"; it doesn't point at --remove, which works only on
# VMs): another VM's name gives the same hostname, or its default folder /mnt/<NAME> is a link, a
# mount point or not empty. --storage can put any VM into such a folder, so deleting the folder is
# suggested only when libvirt was asked and no VM keeps files there.
backend_name_taken_why() {
    local dir listing="" entry shown="" n=0 what clash users="" known=true owner files k=0 vms="" one=""
    local leftovers=true
    if clash="$(linux_name_clash "$1")" && [ "${clash%% *}" = hostname ]; then
        echo "libvirt has a VM named '${clash#* }', and '$1' would get the same hostname ($(hostname_of "$1")), so the two would be easy to mix up (and to --remove the wrong one)."
        return 0
    fi
    dir="$(linux_default_storage_dir "$1")"
    users="$(linux_folder_users "$dir")" || known=false
    if [ -n "$users" ]; then
        while IFS=$'\t' read -r owner files; do
            [ -n "$owner" ] || continue
            k=$((k + 1))
            vms="${vms:+$vms and }'$owner' ($files)"
            one="the VM '$owner' keeps files there ($files)"
        done <<<"$users"
        if (( k == 1 )); then
            vms="another VM: $one"
        else
            vms="other VMs: the VMs $vms keep files there"
        fi
        echo "libvirt has no VM named '$1', but its folder $dir belongs to $vms. setup.sh never puts a new VM into another VM's folder (--storage DIR puts it into another one)."
        return 0
    fi
    if [ -L "$dir" ]; then
        echo "libvirt has no VM named '$1', but $dir, where its folder would go, is a symbolic link (to $(readlink "$dir" 2>/dev/null || echo '?')), so setup.sh won't put a new VM there (--storage DIR puts it into another folder)."
        return 0
    fi
    if linux_mount_point "$dir"; then
        echo "libvirt has no VM named '$1', but $dir, where its folder would go, is a drive's mount point (mounted now, or listed in /etc/fstab), so setup.sh won't put a new VM there (--storage DIR puts it into another folder)."
        return 0
    fi
    if [ ! -d "$dir" ]; then
        what="there's a file at $dir, where its folder would go"
    elif ! listing="$(ls -A "$dir" 2>/dev/null)" || [ ! -x "$dir" ]; then
        what="setup.sh can't look into $dir, where its folder would go"
    else
        while IFS= read -r entry; do
            [ -n "$entry" ] || continue
            n=$((n + 1))
            if (( n <= 4 )); then shown="${shown:+$shown, }$entry"; fi
            case "$entry" in disk.qcow2|seed.iso|serial.log) ;; *) leftovers=false ;; esac
        done <<<"$listing"
        (( n <= 4 )) || shown="$shown, ..."
        what="$dir, where its folder would go, isn't empty (it holds $shown)"
    fi
    if [ "$known" != true ]; then
        echo "libvirt has no VM named '$1', but $what, and setup.sh couldn't ask libvirt whether one of its VMs keeps files there, so it won't put a new VM there (--storage DIR puts it into another folder)."
        return 0
    fi
    # /mnt/<NAME> may be anyone's folder: deleting is suggested only for what a run of setup.sh
    # that didn't finish leaves there, file by file (never rm -r, which would also go into a drive
    # mounted below it)
    if [ "$leftovers" = true ] && [ -n "$shown" ]; then
        echo "libvirt has no VM named '$1', but $what, so setup.sh won't put a new VM there." \
            "No VM libvirt knows uses those files: if an earlier run that didn't finish left them and none is needed (check with: ls -la $dir)," \
            "delete them (sudo rm -f $dir/disk.qcow2 $dir/seed.iso $dir/serial.log && sudo rmdir $dir) to free the name."
    else
        echo "libvirt has no VM named '$1', but $what, so setup.sh won't put a new VM there."
    fi
}

# virsh and virt-viewer read a VM name made only of digits as a running VM's Id, and one shaped
# like a UUID as a UUID, before they look for names: while some VM runs as Id 33,
# "virsh shutdown 33" stops that VM even when another one is named "33".
linux_ambiguous_name() {
    local hex="${1//-/}"
    case "$1" in *[!0-9]*) ;; *) return 0 ;; esac
    # libvirt accepts 32 hex digits with dashes anywhere between them as a UUID
    [ ${#hex} -eq 32 ] && [[ "$hex" =~ ^[0-9A-Fa-f]+$ ]]
}

# A new VM's name must not be one of those, or commands for it (yours, and the ones setup.sh
# prints) could reach another VM.
linux_check_vm_name() {
    linux_ambiguous_name "$VM_NAME" || return 0
    linux_fact_problem "The name '$VM_NAME' can't be used on Linux: virsh and virt-viewer read a name made only of digits as a running VM's Id (and a UUID-shaped one as a UUID) before they look for names, so a command like \"virsh shutdown $VM_NAME\" could stop another VM. Pick another name, e.g. -n sb-$VM_NAME."
}
