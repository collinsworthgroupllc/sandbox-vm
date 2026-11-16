# shellcheck shell=bash
# Existing VMs: their state, whether one exists or is running, how to shut one down.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

# How to shut down VM $1, for "shut it down first (…)". A paused or suspended
# VM has to be resumed first.
backend_shutdown_hint() {
    local uuid status
    IFS=$'\t' read -r uuid status <<< "$(mac_utm_entries "$1")"
    case "$status" in
      paused|pausing)
        printf '%s' "resume it in UTM, then log out and choose Shut Down in it, or run sudo poweroff in it as sb-admin" ;;
      *)
        printf '%s' "log out and choose Shut Down in the VM, or run sudo poweroff in it as sb-admin; UTM then shows it as stopped" ;;
    esac
}

# "is running", "is paused", ...: UTM's state $1 (started, paused, stopping, ...)
# as messages say it
mac_state_text() {
    case "$1" in
      started|starting|resuming) printf '%s' "is running" ;;
      paused|pausing)            printf '%s' "is paused" ;;
      stopping)                  printf '%s' "is still shutting down" ;;
      *)                         printf '%s' "is $1" ;;
    esac
}

# The name of a VM UTM lists whose name differs from $1 only in upper/lower
# case, on stdout (for --remove's "no VM named ..."); fails if there's none.
backend_similar_name() {
    local want uuid status name
    want="$(lowercase "$1")"
    while IFS=$'\t' read -r uuid status name; do
        [ -n "$uuid" ] || continue
        if [ "$name" != "$1" ] && [ "$(lowercase "$name")" = "$want" ]; then
            printf '%s\n' "$name"
            return 0
        fi
    done <<< "$MAC_UTM_LIST"
    return 1
}

backend_vm_exists() {
    mac_utm_list_or_die
    [ -n "$(mac_utm_entries "$1")" ]
}

# Prints the IPv4 address of VM $1, or fails. Never starts or changes the VM.
backend_vm_address() {
    local out
    out="$("$UTMCTL" ip-address "$1" 2>/dev/null)" || return 1
    mac_first_ipv4 <<< "$out"
}

# backend_vm_paused NAME: succeeds if UTM says the VM is paused, printing how to resume it. Its
# guest agent can't answer then, so --verify can't find its address.
backend_vm_paused() {
    local uuid status
    mac_utm_list_or_die
    while IFS=$'\t' read -r uuid status; do
        case "$status" in
          paused|pausing) echo "resume it in UTM"; return 0 ;;
        esac
    done <<< "$(mac_utm_entries "$1")"
    return 1
}

# Running unless UTM says "stopped": paused and suspended VMs still hold their
# disk and memory.
backend_vm_running() {
    local uuid status
    mac_utm_list_or_die
    while IFS=$'\t' read -r uuid status; do
        if [ -n "$uuid" ] && [ "$status" != stopped ]; then return 0; fi
    done <<< "$(mac_utm_entries "$1")"
    return 1
}
