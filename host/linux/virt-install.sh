# shellcheck shell=bash
# The display (render node), the OS id (osinfo) and the virt-install command.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# 3D acceleration (virgl) renders on an Intel or AMD GPU's render node, unless it's turned off
# (--no-3d: no node is picked, so the VM gets the same display as a host with no such GPU). It's on
# by default for WebGL, at the cost in docs/linux-host.md, "3D acceleration". by-path names are stable;
# renderD12x numbers can swap between boots. NVIDIA's proprietary driver is skipped: virgl on it is
# unreliable.
linux_pick_render_node() {
    local node vendor rank best_rank=9 bdf path vname
    LINUX_RENDER_NODE=""
    LINUX_RENDER_DESC=""
    [ "${GPU_ACCEL:-true}" = true ] || return 0
    for node in /sys/class/drm/renderD*; do
        [ -r "$node/device/vendor" ] || continue
        vendor="$(cat "$node/device/vendor")"
        case "$vendor" in
          0x8086) rank=1; vname=Intel ;;
          0x1002) rank=2; vname=AMD ;;
          *) continue ;;
        esac
        (( rank < best_rank )) || continue
        bdf="$(basename "$(readlink -f "$node/device")")"
        path="/dev/dri/by-path/pci-$bdf-render"
        [ -e "$path" ] || path="/dev/dri/$(basename "$node")"
        best_rank=$rank
        LINUX_RENDER_NODE="$path"
        LINUX_RENDER_DESC="$vname GPU"
    done
}

# virt-install's OS id tunes the VM's devices for the guest. osinfo-db releases up to 20251212
# don't define ubuntu26.04 (Launchpad #2150521) and virt-install stops on unknown ids, so a real run
# installs the upstream definition from host/linux/osinfo/ as a local override in /etc/osinfo
# (LINUX_OSINFO_INSTALL=true). With no definition at all, a generic recent Linux id is used.
# "after-install" (once that's done) skips the override and re-reads virt-install's list.
linux_osinfo_known() {
    grep -qE "(^|[ ,])${1//./\\.}(,|$)" <<<"$LINUX_OSINFO_LIST"
}
linux_pick_osinfo() {
    local fallback err=""
    [ -z "$LINUX_OSINFO" ] || [ "${1:-}" = after-install ] || return 0
    LINUX_OSINFO_WANT="ubuntu${RELEASE_YY}.04"
    LINUX_OSINFO_XML="$LINUX_DIR/osinfo/ubuntu-${RELEASE_YY}.04.xml"
    LINUX_OSINFO_INSTALL=false
    # "-": the list failed as a whole, not just without the id (a folder under /etc/osinfo that
    # you can't read stops libosinfo from loading anything)
    LINUX_OSINFO_LIST="$(virt-install --osinfo list 2>/dev/null)" || LINUX_OSINFO_LIST="-"
    if linux_osinfo_known "$LINUX_OSINFO_WANT"; then
        LINUX_OSINFO="$LINUX_OSINFO_WANT"
        return 0
    fi
    if [ "${1:-}" != after-install ] && [ -f "$LINUX_OSINFO_XML" ]; then
        LINUX_OSINFO="$LINUX_OSINFO_WANT"
        LINUX_OSINFO_INSTALL=true
        return 0
    fi
    for fallback in linux2024 linux2022 linux2020 generic; do
        if linux_osinfo_known "$fallback"; then
            LINUX_OSINFO="$fallback"
            return 0
        fi
    done
    if [ "$LINUX_OSINFO_LIST" = - ]; then
        err="$(virt-install --osinfo list 2>&1 >/dev/null | tail -n 2 | tr '\n' ' ' | sed 's/ *$//')" || true
        die "virt-install --osinfo list failed: ${err:-no reason given}. If that names a folder under /etc/osinfo, let everyone read it (sudo chmod -R a+rX /etc/osinfo), then run setup.sh again."
    fi
    die "virt-install knows neither $LINUX_OSINFO_WANT nor a generic Linux OS id (see: virt-install --osinfo list). Update the host (sudo apt upgrade) and run setup.sh again."
}

# Installs host/linux/osinfo's definition into /etc/osinfo (sudo) and picks the id again. Each
# folder is named (install -D would give new ones the umask's mode, which sudo keeps: under 077
# they'd be 0700, and virt-install --osinfo list, run as you, then fails outright), and install -d
# also sets existing ones to 0755, which repairs folders an earlier run left unreadable.
linux_install_osinfo() {
    local dest_dir=/etc/osinfo/os/ubuntu.com dest
    dest="$dest_dir/$(basename "$LINUX_OSINFO_XML")"
    info "virt-install doesn't know $LINUX_OSINFO_WANT yet; installing its definition as $dest..."
    sudo sh -c 'umask 022 && install -d -m 0755 /etc/osinfo /etc/osinfo/os "$3" && exec install -m 644 "$1" "$2"' \
        sh "$LINUX_OSINFO_XML" "$dest" "$dest_dir" || die "Couldn't install $dest."
    linux_pick_osinfo after-install
    [ "$LINUX_OSINFO" = "$LINUX_OSINFO_WANT" ] \
        || warn "virt-install still doesn't know $LINUX_OSINFO_WANT after installing $dest; creating the VM as '$LINUX_OSINFO' instead."
}

# The description stored with the VM in libvirt. --remove recognizes setup.sh's VMs by its first
# words, and deletes the folder only if setup.sh made it. No commas or quotes: virt-install splits
# its options at commas.
linux_description() {
    local made=""
    [ "$LINUX_DIR_CREATED" != true ] || made=" (folder made by setup.sh)"
    echo "$LINUX_TAG; files in $LINUX_STORAGE_DIR$made; remove it with setup.sh --remove $VM_NAME"
}

# LINUX_VI_ARGS: virt-install's options: a q35 machine with the host's CPU model, virtio disk,
# network and display, a serial log and the autoinstall boot from the ISO's kernel, plus the
# network mode, clipboard, memory balloon and the description --remove looks for. $1 = the
# installer ISO.
linux_virt_install_args() {
    local iso="$1" dir="$LINUX_STORAGE_DIR" graphics video sound
    # SPICE OpenGL needs a local viewer (virt-manager/virt-viewer on this host), which listen=none implies
    if [ -n "$LINUX_RENDER_NODE" ]; then
        graphics="spice,listen=none,gl.enable=yes,gl.rendernode=$LINUX_RENDER_NODE"
        video="virtio,accel3d=yes"
    else
        graphics="spice,listen=none"
        video="virtio,accel3d=no"
    fi
    [ "${CLIPBOARD:-true}" = true ] || graphics="$graphics,clipboard.copypaste=no"
    # Sound: virt-install adds a sound card by itself, and the viewer then gives the VM this host's
    # microphone whenever the VM records. --no-sound leaves the card out. USB redirection, which
    # virt-install also adds for SPICE, is always left out: nothing in the sandbox uses it.
    if [ "${SOUND:-true}" = true ]; then
        sound=default
    else
        sound=none
    fi
    # virt-install adds the guest agent's channel (org.qemu.guest_agent.0) by itself as long as no
    # --channel is given; linux_vm_ip asks the agent for a bridged VM's address.
    # freePageReporting lets the guest hand memory it frees back to the host.
    # shellcheck disable=SC2054,SC2153  # the commas separate virt-install's sub-options, not array
    # items; VM_CPUS and VM_RAM_MIB come from host/common.sh
    LINUX_VI_ARGS=(
        --connect "$LINUX_URI"
        --name "$VM_NAME"
        --metadata "description=$(linux_description)"
        --vcpus "$VM_CPUS"
        --cpu host-passthrough
        --memory "$VM_RAM_MIB"
        --memballoon virtio,freePageReporting=on
        --osinfo "$LINUX_OSINFO"
        --machine q35
        --disk "path=$dir/disk.qcow2,size=$VM_DISK_GIB,format=qcow2,bus=virtio,discard=unmap"
        --disk "path=$dir/seed.iso,device=cdrom"
        --location "$iso,kernel=casper/vmlinuz,initrd=casper/initrd"
        --network "$LINUX_NET_ARG"
        --graphics "$graphics"
        --video "$video"
        --sound "$sound"
        --redirdev none
        --serial "file,path=$dir/serial.log"
        --extra-args "autoinstall ds=nocloud console=tty1 console=ttyS0,115200 systemd.journald.forward_to_console=1 ---"
        --noautoconsole
        --noreboot
        --wait -1
    )
}
