# shellcheck shell=bash
# Host facts for host/common.sh's sizing: CPUs, the running VMs, RAM and disk.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# HOST_CPUS: the host's online CPUs. Not plain nproc: it counts only the CPUs the calling shell
# may use (it follows OMP_NUM_THREADS, OMP_THREAD_LIMIT and the CPU affinity, e.g. under taskset),
# while the VM's QEMU is started by libvirtd and can use all of them.
linux_host_cpus() {
    HOST_CPUS="$(getconf _NPROCESSORS_ONLN 2>/dev/null)" || HOST_CPUS=""
    if ! [[ "$HOST_CPUS" =~ ^[1-9][0-9]*$ ]]; then
        HOST_CPUS="$(env -u OMP_NUM_THREADS -u OMP_THREAD_LIMIT nproc --all 2>/dev/null)" || HOST_CPUS=""
    fi
    [[ "$HOST_CPUS" =~ ^[1-9][0-9]*$ ]] || die "Couldn't count this host's CPUs (getconf _NPROCESSORS_ONLN)."
}

# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_host_facts() {
    local mem_avail_kib
    linux_check_vm_name
    linux_host_cpus
    HOST_RAM_MIB=$(( $(awk '/^MemTotal:/ {print $2}' /proc/meminfo) / 1024 ))
    mem_avail_kib="$(awk '/^MemAvailable:/ {print $2}' /proc/meminfo)"
    linux_running_vm_facts "$mem_avail_kib"
    linux_scan_domain_files
    LINUX_STORAGE_DIR="$(linux_storage_dir "$VM_NAME")"
    linux_check_storage_dir
    linux_disk_facts
}

# VMS_RUNNING, VMS_VCPUS, RAM_FREE_MIB and RAM_FREE_DESC from MemAvailable ($1, KiB) and the
# running VMs. MemAvailable already leaves out what each VM's QEMU process holds now, but a VM can
# still take the rest of its memory as the guest uses it: actual (its memory size) minus what it
# holds (rss plus whatever of that is swapped out). The guest's own unused/available figures are
# left out on purpose: without a balloon stats period they're stale (days old).
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
linux_running_vm_facts() {
    local avail_kib="$1" uuid name dominfo_out stats actual rss swap pid growth vcpus
    local growth_kib=0 n=0 held="" growers="" running
    VMS_RUNNING=0
    VMS_VCPUS=0
    running="$(linux_list_domains)" || exit 1
    while read -r uuid name; do
        [ -n "$uuid" ] || continue
        dominfo_out="$(linux_virsh_ro dominfo "$uuid" 2>/dev/null)" || dominfo_out=""
        vcpus="$(awk -F: '/^CPU\(s\):/ {gsub(/ /, "", $2); print $2}' <<<"$dominfo_out")"
        [[ "$vcpus" =~ ^[0-9]+$ ]] || vcpus=0
        stats="$(linux_virsh_ro dommemstat "$uuid" 2>/dev/null)" || stats=""
        actual="$(awk '$1 == "actual" {print $2}' <<<"$stats")"
        rss="$(awk '$1 == "rss" {print $2}' <<<"$stats")"
        [[ "$actual" =~ ^[0-9]+$ ]] \
            || actual="$(awk -F: '/^Used memory:/ {gsub(/[^0-9]/, "", $2); print $2}' <<<"$dominfo_out")"
        [[ "$actual" =~ ^[0-9]+$ ]] || actual=0
        swap=0
        pid=""
        if [ -r "/run/libvirt/qemu/$name.pid" ]; then
            pid="$(cat "/run/libvirt/qemu/$name.pid" 2>/dev/null)" || pid=""
        fi
        # (|| ...: the VM may stop meanwhile, and under set -e a failed read would end setup.sh)
        if [[ "$pid" =~ ^[0-9]+$ ]] && [ -r "/proc/$pid/status" ]; then
            swap="$(awk '/^VmSwap:/ {print $2}' "/proc/$pid/status" 2>/dev/null)" || swap=0
            [[ "$rss" =~ ^[0-9]+$ ]] \
                || rss="$(awk '/^VmRSS:/ {print $2}' "/proc/$pid/status" 2>/dev/null)" || rss=""
        fi
        [[ "$swap" =~ ^[0-9]+$ ]] || swap=0
        if [[ "$rss" =~ ^[0-9]+$ ]]; then
            growth=$(( actual - rss - swap ))
            (( growth > 0 )) || growth=0
        else
            growth=$actual      # can't see what it holds: assume it may still take all of it
            warn "Couldn't measure the memory the running VM '$name' holds; counting all of its $(fmt_kib "$actual") as still to come."
        fi
        VMS_RUNNING=$(( VMS_RUNNING + 1 ))
        VMS_VCPUS=$(( VMS_VCPUS + vcpus ))
        growth_kib=$(( growth_kib + growth ))
        n=$(( n + 1 ))
        linux_append held "$name ($(fmt_kib "$actual"))"
        (( growth < 102400 )) || linux_append growers "$name: $(fmt_kib "$growth")"
    done <<<"$running"
    RAM_FREE_MIB=$(( (avail_kib - growth_kib) / 1024 ))
    (( RAM_FREE_MIB > 0 )) || RAM_FREE_MIB=0
    if (( n == 0 )); then
        RAM_FREE_DESC="$(fmt_kib "$avail_kib") is available now, and no VMs are running"
    elif [ -n "$growers" ]; then
        RAM_FREE_DESC="$(fmt_kib "$avail_kib") is available now, less $(fmt_kib "$growth_kib") that running VMs can still take as they use more of their memory ($growers)"
    elif (( n == 1 )); then
        RAM_FREE_DESC="$(fmt_kib "$avail_kib") is available now; the running VM $held already holds all of its memory"
    else
        RAM_FREE_DESC="$(fmt_kib "$avail_kib") is available now; the running VMs ($held) already hold all of their memory"
    fi
}

# DISK_FREE_GIB, DISK_FREE_DESC and ISO_SPACE_GIB for the filesystem of the VM's folder. The new
# disk is sparse, like the other VMs' disks: each may still grow to its full size, so the room they
# can still grow into on that filesystem doesn't count as free.
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
linux_disk_facts() {
    local probe free="" dev="" entry uuid name device target path blk cap alloc g i growth=0 counted=""
    local paths=() growths=() owners=() devs=() growers="" cache_probe cache_free="" cache_dev=""
    probe="$(linux_existing_parent "$LINUX_STORAGE_DIR")"
    read -r free dev <<<"$(linux_free_and_dev "$probe")" || true
    if ! [[ "$free" =~ ^[0-9]+$ ]]; then
        linux_fact_problem "Couldn't read the free space at $probe."
        free=0
    fi
    # Room left for every defined VM's file disk to grow: capacity - allocation (domblkinfo; it
    # works for shut-off VMs too). domstats' block.N.allocation is something else (highest offset).
    for entry in ${LINUX_DOM_FILES[@]+"${LINUX_DOM_FILES[@]}"}; do
        IFS=$'\t' read -r uuid name device target path <<<"$entry"
        [ "$device" = disk ] || continue
        # A target listed twice (another disk there in the config the VM starts with next) counts once
        case "$counted" in *" $uuid/$target "*) continue ;; esac
        counted="$counted $uuid/$target "
        blk="$(linux_virsh_ro domblkinfo "$uuid" "$target" 2>/dev/null)" || continue
        cap="$(awk '/^Capacity:/ {print $2}' <<<"$blk")"
        alloc="$(awk '/^Allocation:/ {print $2}' <<<"$blk")"
        [[ "$cap" =~ ^[0-9]+$ && "$alloc" =~ ^[0-9]+$ ]] || continue
        g=$(( cap - alloc ))
        (( g > 0 )) || g=0
        paths+=("$path"); growths+=("$g"); owners+=("$name")
    done
    if (( ${#paths[@]} > 0 )); then
        while IFS= read -r g; do devs+=("$g"); done < <(python3 -I -c "$LINUX_PY_DEVS" "${paths[@]}")
        for (( i = 0; i < ${#paths[@]}; i++ )); do
            [ "${devs[i]:-}" = "$dev" ] || continue
            growth=$(( growth + growths[i] ))
            (( growths[i] < 104857600 )) || linux_append growers "${owners[i]}: $(fmt_bytes "${growths[i]}")"
        done
    fi
    DISK_FREE_GIB=$(( (free - growth) / 1073741824 ))
    (( DISK_FREE_GIB > 0 )) || DISK_FREE_GIB=0
    DISK_FREE_DESC="$(fmt_bytes "$free") is free where the VM's folder $LINUX_STORAGE_DIR goes"
    if (( growth >= 104857600 )); then
        DISK_FREE_DESC="$DISK_FREE_DESC, less $(fmt_bytes "$growth") that other VMs' disks there can still grow into${growers:+ ($growers)}"
    fi

    # The installer ISO needs ISO_ROOM_GIB in the cache unless it's there already: fetch_iso downloads
    # it there, to a .part file it renames once it's checked. That counts against the VM's disk only
    # on the same filesystem; on another one it just has to fit there.
    ISO_SPACE_GIB=0
    [ ! -f "$ISO_CACHE_DIR/${ISO_FILENAME:-none}" ] || return 0
    cache_probe="$(linux_existing_parent "$ISO_CACHE_DIR")"
    read -r cache_free cache_dev <<<"$(linux_free_and_dev "$cache_probe")" || true
    if [ "$cache_dev" = "$dev" ]; then
        ISO_SPACE_GIB=$ISO_ROOM_GIB
    elif [[ "$cache_free" =~ ^[0-9]+$ ]] && (( cache_free < ISO_ROOM_GIB * 1073741824 )); then
        linux_fact_problem "Not enough free space to download the installer ISO into $ISO_CACHE_DIR: $(fmt_bytes "$cache_free") free on its filesystem, and it needs about $ISO_ROOM_GIB GiB. Free up space there and run setup.sh again."
    fi
}
