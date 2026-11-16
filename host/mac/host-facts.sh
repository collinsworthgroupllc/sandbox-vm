# shellcheck shell=bash
# Host facts for host/common.sh's sizing: the running VMs, QEMU, RAM and disk.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

backend_host_facts() {
    mac_running_vm_facts
    mac_ram_facts
    mac_disk_facts
}

# VMS_RUNNING (count), VMS_VCPUS and MAC_VMS_GROWTH_MIB (memory the running VMs
# can still take) from the VMs utmctl lists as not stopped (paused ones still
# hold their memory). CPUs and memory come from the VM's config.plist when its
# bundle is in UTM's folder, else from its QEMU command line; the memory it
# already uses is its QEMU process's RSS.
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
mac_running_vm_facts() {
    local uuid status name row folder vname buuid cpus mem rest proc rss pcpus pmem growth
    VMS_RUNNING=0
    VMS_VCPUS=0
    MAC_VMS_GROWTH_MIB=0
    MAC_VMS_HELD=""        # "name (size)" of each running VM whose memory use is known
    MAC_VMS_HELD_N=0
    MAC_VMS_GROWERS=""     # "name: growth" of each one that can still grow
    MAC_VMS_NOTE=""
    if [ "$MAC_UTM_LISTED" != true ] && ! mac_utm_load_list; then
        MAC_VMS_NOTE="UTM couldn't be asked which VMs are running, so they aren't counted"
        return 0
    fi
    [ "$MAC_BUNDLES_LOADED" = true ] || mac_load_bundles
    MAC_PS="$(ps -axww -o pid=,rss=,command= 2>/dev/null | tr '[:upper:]' '[:lower:]')" || MAC_PS=""
    while IFS=$'\t' read -r uuid status name; do
        [ -n "$uuid" ] || continue
        [ "$status" != stopped ] || continue
        VMS_RUNNING=$(( VMS_RUNNING + 1 ))
        cpus=""; mem=""
        if row="$(mac_bundle_of_uuid "$uuid")"; then
            IFS=$'\t' read -r folder vname buuid cpus mem rest <<< "$row"
        fi
        rss=""; pcpus=""; pmem=""
        if proc="$(mac_qemu_process "$uuid")"; then
            read -r rss pcpus pmem <<< "$proc"
        fi
        # CPUCount 0 is UTM's "default" (UTM then picks a host-based count).
        [[ "$cpus" =~ ^[1-9][0-9]*$ ]] || cpus="$pcpus"
        [[ "$cpus" =~ ^[1-9][0-9]*$ ]] || cpus="$HOST_CPUS"
        [[ "$mem" =~ ^[1-9][0-9]*$ ]] || mem="$pmem"
        VMS_VCPUS=$(( VMS_VCPUS + cpus ))
        if [[ "$rss" =~ ^[0-9]+$ && "$mem" =~ ^[0-9]+$ ]]; then
            growth=$(( mem - rss / 1024 ))
            (( growth > 0 )) || growth=0
            MAC_VMS_GROWTH_MIB=$(( MAC_VMS_GROWTH_MIB + growth ))
            MAC_VMS_HELD="${MAC_VMS_HELD:+$MAC_VMS_HELD, }$name ($(fmt_gib "$mem"))"
            MAC_VMS_HELD_N=$(( MAC_VMS_HELD_N + 1 ))
            (( growth < 100 )) \
                || MAC_VMS_GROWERS="${MAC_VMS_GROWERS:+$MAC_VMS_GROWERS, }$name: $(fmt_gib "$growth")"
        else
            # Without its process (still starting?) or its size, its memory
            # counts as in use already, i.e. as already missing from vm_stat.
            MAC_VMS_NOTE="${MAC_VMS_NOTE:+$MAC_VMS_NOTE; }the memory that running VM '$name' uses couldn't be measured, so it counts as in use already"
        fi
    done <<< "$MAC_UTM_LIST"
}

# "RSS_KIB CPUS MEM_MIB" of the QEMU process running the VM with UUID $1, from
# MAC_PS (lowercased ps output). UTM runs each VM in a QEMULauncher process
# whose command line has "-uuid <UUID>" (its -name strips punctuation, so it
# can't be matched), "-smp cpus=N,..." and "-m <MiB>"; CPUS and MEM_MIB are "-"
# when missing. Fails if no process matches.
mac_qemu_process() {
    local want line rss rest cpus=- mem=-
    local smp_re='-smp cpus=([0-9]+)' mem_re=' -m ([0-9]+)( |$)'
    want="-uuid $(lowercase "$1")"
    while read -r _ rss rest; do
        case "$rest" in
          *qemulauncher*"$want") ;;
          *qemulauncher*"$want "*) ;;
          *) continue ;;
        esac
        line=" $rest"
        if [[ "$line" =~ $smp_re ]]; then cpus="${BASH_REMATCH[1]}"; fi
        if [[ "$line" =~ $mem_re ]]; then mem="${BASH_REMATCH[1]}"; fi
        printf '%s %s %s\n' "$rss" "$cpus" "$mem"
        return 0
    done <<< "$MAC_PS"
    return 1
}

# RAM_FREE_MIB / RAM_FREE_DESC: what macOS can hand a new VM now, from vm_stat
# (free + file-backed + purgeable pages: the memory Activity Monitor doesn't
# count as used), less what running VMs can still grow into. memory_pressure's
# "free percentage" counts apps' memory as free, so it isn't used.
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
mac_ram_facts() {
    local out line page=0 free="" filebacked="" purgeable="" avail level
    local page_re='page size of ([0-9]+) bytes' num_re='^ *([0-9]+)\.?$'
    out="$(vm_stat 2>/dev/null)" || out=""
    # "Mach Virtual Memory Statistics: (page size of 16384 bytes)", then
    # "Pages free:      12345." and so on.
    while IFS= read -r line; do
        if [[ "$line" =~ $page_re ]]; then
            page="${BASH_REMATCH[1]}"
            continue
        fi
        [[ "${line#*:}" =~ $num_re ]] || continue
        case "$line" in
          "Pages free:"*)         free="${BASH_REMATCH[1]}" ;;
          "File-backed pages:"*)  filebacked="${BASH_REMATCH[1]}" ;;
          "Pages purgeable:"*)    purgeable="${BASH_REMATCH[1]}" ;;
        esac
    done <<< "$out"
    if (( page == 0 )) || [ -z "$free" ] || [ -z "$filebacked" ] || [ -z "$purgeable" ]; then
        # Without vm_stat, fall back to all RAM; the reserve still applies.
        RAM_FREE_MIB=$HOST_RAM_MIB
        RAM_FREE_DESC="vm_stat couldn't be read, so all of this Mac's $(fmt_mib "$HOST_RAM_MIB") counts as available"
    else
        avail=$(( (free + filebacked + purgeable) * page / 1048576 ))
        RAM_FREE_MIB=$(( avail - MAC_VMS_GROWTH_MIB ))
        (( RAM_FREE_MIB > 0 )) || RAM_FREE_MIB=0
        RAM_FREE_DESC="$(fmt_gib "$avail") of memory is available now (free, file cache and purgeable, from vm_stat)"
        if (( VMS_RUNNING == 0 )); then
            RAM_FREE_DESC="$RAM_FREE_DESC, and no VMs are running"
        elif [ -n "$MAC_VMS_GROWERS" ]; then
            RAM_FREE_DESC="$RAM_FREE_DESC, less $(fmt_gib "$MAC_VMS_GROWTH_MIB") that running VMs can still take as they use more of their memory ($MAC_VMS_GROWERS)"
        elif (( MAC_VMS_HELD_N == 1 )); then
            RAM_FREE_DESC="$RAM_FREE_DESC; the running VM $MAC_VMS_HELD already holds all of its memory"
        elif (( MAC_VMS_HELD_N > 1 )); then
            RAM_FREE_DESC="$RAM_FREE_DESC; the running VMs ($MAC_VMS_HELD) already hold all of their memory"
        fi
    fi
    [ -z "$MAC_VMS_NOTE" ] || RAM_FREE_DESC="$RAM_FREE_DESC; $MAC_VMS_NOTE"

    # 1 normal, 2 warning, 4 critical (hidden from sysctl -a, readable by name).
    level="$(sysctl -n kern.memorystatus_vm_pressure_level 2>/dev/null)" || level=""
    case "$level" in
      2) warn "macOS reports memory pressure (warning level): it is already compressing memory, so a new VM would make the Mac and the VM slow. Quit some apps or VMs first, or give the VM less memory (-m)." ;;
      4) warn "macOS reports critical memory pressure: it is short of memory now, and a new VM would make that worse. Quit some apps or VMs first, or give the VM less memory (-m)." ;;
    esac
}

# DISK_FREE_GIB / DISK_FREE_DESC: free space on the volume of UTM's folder
# (the disk file starts at ~200 KB and grows as the VM writes, up to its full
# size), less what the other VMs' disks there can still grow into: each
# qcow2's virtual size (from its header) minus the blocks it has allocated.
# ISO_SPACE_GIB: room the installer ISO still needs on that volume (none when
# it's already cached in BUILD_DIR on the same volume; the bundle then gets a
# hard link to it).
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
mac_disk_facts() {
    local out first free_b growth_b disks same_dev build_free_b iso_cached
    local folder bytes growers="" msg
    out="$(python3 -I "$MAC_DIR/disk-facts.py" "$UTM_DOCS" "$BUILD_DIR" "${ISO_FILENAME:-}" 2>/dev/null)" || out=""
    first="${out%%$'\n'*}"
    read -r free_b growth_b disks same_dev build_free_b iso_cached <<< "$first"
    ISO_SPACE_GIB=$ISO_ROOM_GIB
    if ! [[ "${free_b:-}" =~ ^[0-9]+$ && "${iso_cached:-}" =~ ^[012]$ ]]; then
        DISK_FREE_GIB=0
        DISK_FREE_DESC="the free space where UTM keeps VMs ($(tilde "$UTM_DOCS")) couldn't be measured"
        return 0
    fi
    # iso_cached: 1 = in BUILD_DIR on UTM's volume, 2 = in BUILD_DIR on another one
    [ "$iso_cached" != 1 ] || ISO_SPACE_GIB=0
    DISK_FREE_GIB=$(( (free_b - growth_b) / 1073741824 ))
    (( DISK_FREE_GIB > 0 )) || DISK_FREE_GIB=0
    DISK_FREE_DESC="$(fmt_bytes "$free_b") is free on the volume of UTM's VM folder ($(tilde "$UTM_DOCS"))"
    if (( growth_b >= 104857600 )); then
        while IFS=$'\t' read -r folder bytes; do
            [ -n "$bytes" ] || continue
            (( bytes < 104857600 )) || growers="${growers:+$growers, }$folder: $(fmt_bytes "$bytes")"
        done <<< "${out#"$first"}"
        DISK_FREE_DESC="$DISK_FREE_DESC, less $(fmt_bytes "$growth_b") that $(plural "$disks" "other VM disk") there can still grow into${growers:+ ($growers)}"
    fi

    # The download lands in BUILD_DIR; when that is on another volume it needs
    # its own room there (the bundle's copy of it is counted above).
    if [ "$same_dev" = 0 ] && [ "$iso_cached" = 0 ] \
            && (( build_free_b < ISO_ROOM_GIB * 1073741824 )); then
        msg="Not enough free space to download the installer ISO: $(fmt_bytes "$build_free_b") free at $(tilde "$BUILD_DIR"), and it needs about $ISO_ROOM_GIB GiB. Free up space on that volume, then run setup.sh again."
        if [ "${SHOW_HELP:-false}" = true ]; then warn "$msg"; else die "$msg"; fi
    fi
}
