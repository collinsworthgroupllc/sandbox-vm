# shellcheck shell=bash
# The VM's size: this host's CPU, RAM and disk limits, the choices, and the limits --help
# shows.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# size_limits: each size's maximum and default from the backend's facts (backend_host_facts).
# Problems no setting can get around go into SIZE_PROBLEMS (a run stops; --help lists them), the
# reasons a default was lowered into SIZE_NOTES.
size_limits() {
    SIZE_PROBLEMS=(); SIZE_NOTES=(); CPUS_SHARED=false
    default_sizes
    cpu_limits
    ram_limits
    disk_limits
}

# default_sizes: the defaults before they're lowered to what fits: 3/4 of the CPUs, 1/2 of the memory
# in whole GiB
default_sizes() {
    # shellcheck disable=SC2153
    DEFAULT_CPUS=$(( HOST_CPUS * 3 / 4 ))
    (( DEFAULT_CPUS >= 1 )) || DEFAULT_CPUS=1
    DEFAULT_RAM_MIB=$(( HOST_RAM_MIB / 2 / 1024 * 1024 ))
}

# cpu_limits: MAX_CPUS and the default, REC_CPUS: never all of the host's CPUs (one stays for the
# host), and running VMs' vCPUs count as in use. HOST_CPUS and the other facts come from
# backend_host_facts.
cpu_limits() {
    # shellcheck disable=SC2153
    MAX_CPUS=$(( HOST_CPUS - 1 ))
    FREE_CPUS=$(( HOST_CPUS - VMS_VCPUS - 1 ))
    CPU_USE_TEXT="$HOST_CPUS CPUs"
    if (( VMS_RUNNING > 0 )); then
        CPU_USE_TEXT="$HOST_CPUS CPUs ($VMS_VCPUS in use by $(plural "$VMS_RUNNING" "running VM"))"
    fi
    (( MAX_CPUS >= MIN_CPUS )) \
        || SIZE_PROBLEMS+=("This host has $(plural "$HOST_CPUS" CPU): the VM needs at least $MIN_CPUS, and one always stays for the host.")
    REC_CPUS="$(min "$DEFAULT_CPUS" "$MAX_CPUS")"
    (( REC_CPUS >= MIN_CPUS )) || REC_CPUS=$MIN_CPUS
    if (( REC_CPUS > FREE_CPUS )); then
        if (( FREE_CPUS >= MIN_CPUS )); then
            SIZE_NOTES+=("CPUs: default lowered from $REC_CPUS to $FREE_CPUS: running VMs use $VMS_VCPUS of this host's $HOST_CPUS CPUs, and one stays for the host.")
            REC_CPUS=$FREE_CPUS
        else
            REC_CPUS=$MIN_CPUS
            CPUS_SHARED=true
        fi
    fi
}

# ram_limits: MAX_RAM_MIB and the default, REC_RAM_MIB: what the host can spare now (RAM_FREE_MIB)
# and in total, less its reserve. With RAM_FREE_SOFT (macOS: its backend_init sets it), what's
# free now only lowers the default, and a VM bigger than that gets a warning (choose_memory):
# vm_stat's figure already leaves out what macOS and its apps use, and macOS compresses and swaps
# rather than fail, so taking the reserve off it as a limit would count the reserve twice (an
# 8 GiB Mac could never fit the minimum).
ram_limits() {
    local by_total by_free
    by_total=$(( HOST_RAM_MIB - RAM_RESERVE_MIB ))
    by_free=$(( RAM_FREE_MIB - RAM_RESERVE_MIB ))
    RAM_FIT_NOW_MIB=$by_free
    # RAM_MAX_WHY explains the maximum on its own (for the messages that stop setup.sh);
    # RAM_LOWER_WHY is the shorter reason the summary gives under the facts it already shows
    if (( by_total <= by_free )) || [ "${RAM_FREE_SOFT:-false}" = true ]; then
        MAX_RAM_MIB=$by_total
        RAM_MAX_WHY="this host has $(fmt_gib "$HOST_RAM_MIB") and keeps $(fmt_mib "$RAM_RESERVE_MIB") for itself"
        RAM_LOWER_WHY="$RAM_MAX_WHY"
    else
        MAX_RAM_MIB=$by_free
        RAM_MAX_WHY="${RAM_FREE_DESC%.}; $(fmt_mib "$RAM_RESERVE_MIB") stays for the host"
        RAM_LOWER_WHY="the most that fits in the memory available now (above), less $(fmt_mib "$RAM_RESERVE_MIB") for the host"
    fi
    REC_RAM_MIB=$MIN_RAM_MIB
    if (( by_total < MIN_RAM_MIB )); then
        SIZE_PROBLEMS+=("This host has $(fmt_gib "$HOST_RAM_MIB") of memory: not enough for the VM's $(fmt_mib "$MIN_RAM_MIB") minimum plus the $(fmt_mib "$RAM_RESERVE_MIB") kept for the host.")
    elif (( MAX_RAM_MIB < MIN_RAM_MIB )); then
        SIZE_PROBLEMS+=("Not enough free memory for a new VM: ${RAM_FREE_DESC%.}. The VM needs at least $(fmt_mib "$MIN_RAM_MIB"), and $(fmt_mib "$RAM_RESERVE_MIB") stays for the host. Close apps or shut down other VMs, then run setup.sh again.")
    else
        # Whole GiB, which can't drop below the minimum (itself a whole GiB)
        REC_RAM_MIB=$(( $(min "$DEFAULT_RAM_MIB" "$MAX_RAM_MIB") / 1024 * 1024 ))
        # More than fits now (only with RAM_FREE_SOFT): the most that does, or the minimum
        if (( REC_RAM_MIB > by_free )); then
            if (( by_free >= MIN_RAM_MIB )); then
                REC_RAM_MIB=$(( by_free / 1024 * 1024 ))
                RAM_LOWER_WHY="the most that fits in the memory available now (above), less $(fmt_mib "$RAM_RESERVE_MIB") for the host"
            else
                REC_RAM_MIB=$MIN_RAM_MIB
                RAM_LOWER_WHY="the minimum, though even that is more than fits in the memory available now (above) with $(fmt_mib "$RAM_RESERVE_MIB") kept for the host"
            fi
        fi
        if (( REC_RAM_MIB < DEFAULT_RAM_MIB )); then
            SIZE_NOTES+=("Memory: default lowered from $(fmt_mib "$DEFAULT_RAM_MIB") to $(fmt_mib "$REC_RAM_MIB"): $RAM_LOWER_WHY.")
        fi
    fi
}

# disk_limits: MAX_DISK_GIB and the default, REC_DISK_GIB: the VM's disk file grows up to its full
# size, so all of it must fit, after the growth room of other VMs' disks (in DISK_FREE_GIB), the
# host's reserve and the ISO
disk_limits() {
    local where
    MAX_DISK_GIB=$(( DISK_FREE_GIB - DISK_RESERVE_GIB - ISO_SPACE_GIB ))
    (( MAX_DISK_GIB <= MAX_DISK_LIMIT_GIB )) || MAX_DISK_GIB=$MAX_DISK_LIMIT_GIB
    DISK_MAX_WHY="${DISK_FREE_DESC%.}; $DISK_RESERVE_GIB GiB stays free for the host"
    DISK_LOWER_WHY="the most that fits in the free space (above), less $DISK_RESERVE_GIB GiB kept free for the host"
    if (( ISO_SPACE_GIB > 0 )); then
        DISK_MAX_WHY="$DISK_MAX_WHY, and $ISO_SPACE_GIB GiB is for the installer ISO"
        DISK_LOWER_WHY="$DISK_LOWER_WHY and $ISO_SPACE_GIB GiB for the installer ISO"
    fi
    REC_DISK_GIB=$MIN_DISK_GIB
    if (( MAX_DISK_GIB < MIN_DISK_GIB )); then
        where="Free up space"
        [ "$HOST_KIND" != linux ] || where="Free up space, or put the VM on a bigger disk with --storage DIR,"
        SIZE_PROBLEMS+=("Not enough free disk space: $DISK_MAX_WHY. The VM needs at least $MIN_DISK_GIB GiB. $where then run setup.sh again.")
    else
        REC_DISK_GIB="$(min "$DEFAULT_DISK_GIB" "$MAX_DISK_GIB")"
        if (( REC_DISK_GIB < DEFAULT_DISK_GIB )); then
            SIZE_NOTES+=("Disk: default lowered from $DEFAULT_DISK_GIB GiB to $REC_DISK_GIB GiB: $DISK_LOWER_WHY. Free up space and run setup.sh again for a bigger one.")
        fi
    fi
}

choose_cpus() {
    local digits
    if [ -z "$OPT_CPUS" ]; then
        VM_CPUS=$REC_CPUS
        if [ "$CPUS_SHARED" = true ]; then
            WARNINGS+=("Running VMs use $VMS_VCPUS of this host's $HOST_CPUS CPUs, so the VM gets the minimum $MIN_CPUS, shared with them: it works, but the VMs slow each other down when they're busy.")
        fi
        return 0
    fi
    [[ "$OPT_CPUS" =~ $NUMBER_RE ]] \
        || die "$CPUS_SHOWN isn't a whole number of CPUs. This host allows $MIN_CPUS to $MAX_CPUS (default $REC_CPUS)."
    digits="${OPT_CPUS#"${OPT_CPUS%%[!0]*}"}"   # without leading zeros, so 08 isn't octal
    if (( ${#digits} <= 4 )); then VM_CPUS=$(( 10#${digits:-0} )); else VM_CPUS=99999; fi
    (( VM_CPUS >= MIN_CPUS )) \
        || die "$CPUS_SHOWN is below the minimum of $MIN_CPUS. This host allows $MIN_CPUS to $MAX_CPUS (default $REC_CPUS)."
    (( VM_CPUS <= MAX_CPUS )) \
        || die "$CPUS_SHOWN is more than this host can give: it has $HOST_CPUS CPUs and one always stays for the host, so the most is $MAX_CPUS (default $REC_CPUS)."
    if (( VM_CPUS > FREE_CPUS )); then
        WARNINGS+=("$VM_CPUS CPUs is more than the $(( FREE_CPUS > 0 ? FREE_CPUS : 0 )) that running VMs leave free (they use $VMS_VCPUS of $HOST_CPUS, and one stays for the host): it works, but the VMs slow each other down when they're busy.")
    fi
}

# ram_fit_warning: a warning when the VM's memory is more than fits in what the host has free now,
# less its reserve (RAM_FREE_SOFT only: otherwise that is the maximum)
ram_fit_warning() {
    local less=""
    (( VM_RAM_MIB > RAM_FIT_NOW_MIB )) || return 0
    (( VM_RAM_MIB <= MIN_RAM_MIB )) || less=", or give the VM less memory (-m)"
    WARNINGS+=("The VM's $(fmt_mib "$VM_RAM_MIB") of memory is more than the memory available now, less $(fmt_mib "$RAM_RESERVE_MIB") for the host: ${RAM_FREE_DESC%.}. The VM works, but the host then compresses and swaps memory, so both may be slow; for better speed, quit apps or other VMs first$less.")
}

choose_memory() {
    local hint="" most
    if [ -z "$OPT_MEMORY" ]; then
        VM_RAM_MIB=$REC_RAM_MIB
        ram_fit_warning
        return 0
    fi
    VM_RAM_MIB="$(size_to_mib "$OPT_MEMORY")" \
        || die "$MEMORY_SHOWN isn't a size: use e.g. 16G or 8192M. Default here: $(mib_size "$REC_RAM_MIB")."
    case "$OPT_MEMORY" in
      *[0-9]) hint=" (a bare number means GiB; for MiB write ${OPT_MEMORY}M)" ;;
    esac
    (( VM_RAM_MIB >= MIN_RAM_MIB )) \
        || die "$MEMORY_SHOWN ($(fmt_mib "$VM_RAM_MIB")) is below the $(fmt_mib "$MIN_RAM_MIB") the Ubuntu installer needs. Default here: $(mib_size "$REC_RAM_MIB")."
    # The most as a size you can type, and in GiB when that's in MiB: "17754M (17.3 GiB)"
    most="$(mib_size "$MAX_RAM_MIB")"
    (( MAX_RAM_MIB % 1024 == 0 )) || most="$most ($(fmt_gib "$MAX_RAM_MIB"))"
    (( VM_RAM_MIB <= MAX_RAM_MIB )) \
        || die "$MEMORY_SHOWN ($(fmt_mib "$VM_RAM_MIB"))$hint is more than this host can give: $RAM_MAX_WHY, so the most is $most. Default here: $(mib_size "$REC_RAM_MIB")."
    ram_fit_warning
}

choose_disk() {
    local mib
    if [ -z "$OPT_DISK" ]; then
        VM_DISK_GIB=$REC_DISK_GIB
        return 0
    fi
    mib="$(size_to_mib "$OPT_DISK")" \
        || die "$DISK_SHOWN isn't a size: use e.g. 80G or 1T. Default here: ${REC_DISK_GIB}G."
    (( mib % 1024 == 0 )) \
        || die "$DISK_SHOWN isn't a whole number of GiB ($(fmt_mib "$mib")): use a whole number from ${MIN_DISK_GIB}G to ${MAX_DISK_GIB}G. Default here: ${REC_DISK_GIB}G."
    VM_DISK_GIB=$(( mib / 1024 ))
    (( VM_DISK_GIB >= MIN_DISK_GIB )) \
        || die "$DISK_SHOWN ($VM_DISK_GIB GiB) is below Ubuntu Desktop's $MIN_DISK_GIB GiB minimum. Default here: ${REC_DISK_GIB}G."
    if (( VM_DISK_GIB > MAX_DISK_GIB )); then
        (( VM_DISK_GIB <= MAX_DISK_LIMIT_GIB )) \
            || die "$DISK_SHOWN ($VM_DISK_GIB GiB) is over ${MAX_DISK_LIMIT_GIB}G, the largest disk setup.sh creates. Default here: ${REC_DISK_GIB}G."
        die "$DISK_SHOWN ($VM_DISK_GIB GiB) won't fit: $DISK_MAX_WHY, so the most is ${MAX_DISK_GIB}G. The disk file grows as the VM writes, and if the host's disk fills up first, the VM's writes fail. Default here: ${REC_DISK_GIB}G."
    fi
}

# size_vm: VM_CPUS, VM_RAM_MIB and VM_DISK_GIB, from the options or the defaults, checked against
# this host's limits. Stops with the reason (and the most allowed) when a size doesn't fit.
size_vm() {
    size_limits
    [ ${#SIZE_PROBLEMS[@]} -eq 0 ] || die_list "This host can't fit the VM:" "${SIZE_PROBLEMS[@]}"
    choose_cpus
    choose_memory
    choose_disk
    if [ "$ANDROID" = true ] && { (( VM_RAM_MIB < 16384 )) || (( VM_DISK_GIB < 60 )); }; then
        WARNINGS+=("--android with less than 16 GiB memory or 60 GiB disk: Android Studio, Gradle and the emulators may not fit (24 GiB and 80 GiB recommended).")
    fi
}

# =============================================================================================
# Help
# =============================================================================================

# help_name_lines: --help's name line: the name given with -n (and whether a real run would refuse
# it, as not allowed or taken), or the default one. Then whether a real run would refuse --storage
# DIR (STORAGE in a config file), which --help doesn't stop for (help_storage_refused).
help_name_lines() {
    if [ -n "$OPT_NAME" ] && ! valid_name "$OPT_NAME"; then
        echo "  Name: '$OPT_NAME' isn't allowed, so a real run would stop: $(name_rules_text)."
        echo "  Default name: $VM_NAME"
    elif [ -n "$OPT_NAME" ] && [ "$VM_NAME" = "$OPT_NAME" ]; then
        echo "  Name: $VM_NAME"
        if backend_name_taken "$VM_NAME"; then
            echo "    A real run would refuse it: that name is taken ($(setup_cmd) -n $(shell_quote "$VM_NAME") --dry-run says why)."
        fi
    else
        echo "  Default name: $VM_NAME"
    fi
    if [ -n "${STORAGE_REFUSED:-}" ]; then
        echo "  A real run would refuse $STORAGE_SHOWN: $STORAGE_REFUSED. The limits below are for the default folder."
    fi
}

# help_storage_refused: why a real run would refuse --storage DIR (STORAGE in a config file), in
# STORAGE_REFUSED, as check_option_combinations does: it's for Linux hosts, and needs a full path.
# Then OPT_STORAGE is cleared, so --help checks and sizes the folder a real run would use, not that
# one.
help_storage_refused() {
    STORAGE_REFUSED=""
    [ -n "${OPT_STORAGE:-}" ] || return 0
    if [ "$HOST_KIND" != linux ]; then
        STORAGE_REFUSED="it's for Linux hosts; UTM keeps its VMs in its own folder"
    else
        case "$OPT_STORAGE" in
          /*) return 0 ;;
          *) STORAGE_REFUSED="it needs a full path starting with /" ;;
        esac
    fi
    OPT_STORAGE=""
}

# help_host_limits: this host's defaults and limits, for --help. Works offline, and when a
# precondition fails it lists the problems instead.
help_host_limits() {
    local file p mem_default mem_allowed disk_default disk_allowed
    echo
    if ! file="$(backend_file)"; then
        unsupported_host_text
        return 0
    fi
    if [ ! -f "$file" ]; then
        echo "Missing $file — is this a complete copy of the repo?"
        return 0
    fi
    load_backend
    backend_help_ready || return 0
    PROBLEMS=()
    backend_preconditions
    if [ ${#PROBLEMS[@]} -gt 0 ]; then
        echo "This host: $HOST_OS_DESC."
        echo "A run would stop here:"
        for p in "${PROBLEMS[@]}"; do
            echo "  • $p"
        done
        echo "This host's defaults and limits are shown once these are fixed."
        return 0
    fi
    resolve_release tolerant
    NAME_NOTES=()
    if [ -n "$OPT_NAME" ] && valid_name "$OPT_NAME"; then
        VM_NAME="$OPT_NAME"
    else
        pick_default_name || VM_NAME="xubuntu${RELEASE_YY}-sb1"
    fi
    VM_HOSTNAME="$(hostname_of "$VM_NAME")"
    help_storage_refused
    backend_host_facts
    size_limits

    echo "This host: $HOST_OS_DESC: $CPU_USE_TEXT, $(fmt_gib "$HOST_RAM_MIB") memory."
    if [ "$UBUNTU_RELEASE" = unknown ]; then
        echo "  Couldn't reach cdimage.ubuntu.com, so the newest LTS release isn't known here (names assume $RELEASE_YY.04)."
    else
        echo "  Release: Xubuntu $UBUNTU_RELEASE for $GUEST_ARCH, from $ISO_FILENAME"
    fi
    help_name_lines
    for p in ${NAME_NOTES[@]+"${NAME_NOTES[@]}"}; do
        echo "    $p"
    done
    echo "  Memory: ${RAM_FREE_DESC%.}."
    echo "  Disk: ${DISK_FREE_DESC%.}."
    mem_default="$(mib_size "$REC_RAM_MIB")"; mem_allowed="$(mib_size "$MIN_RAM_MIB")–$(mib_size "$MAX_RAM_MIB")"
    (( MAX_RAM_MIB % 1024 == 0 )) || mem_allowed="$mem_allowed ($(fmt_gib "$MAX_RAM_MIB"))"
    disk_default="${REC_DISK_GIB}G";          disk_allowed="${MIN_DISK_GIB}G–${MAX_DISK_GIB}G"
    (( MAX_RAM_MIB >= MIN_RAM_MIB )) || { mem_default="n/a"; mem_allowed="none"; }
    (( MAX_DISK_GIB >= MIN_DISK_GIB )) || { disk_default="n/a"; disk_allowed="none"; }
    printf '  %-10s %-9s %s\n' "" default allowed \
        --cpus   "$REC_CPUS"     "$MIN_CPUS–$MAX_CPUS" \
        --memory "$mem_default"  "$mem_allowed" \
        --disk   "$disk_default" "$disk_allowed"
    for p in ${SIZE_NOTES[@]+"${SIZE_NOTES[@]}"}; do
        echo "  $p"
    done
    if [ ${#SIZE_PROBLEMS[@]} -gt 0 ]; then
        echo "A run would stop here:"
        for p in "${SIZE_PROBLEMS[@]}"; do
            echo "  • $p"
        done
    fi
}
