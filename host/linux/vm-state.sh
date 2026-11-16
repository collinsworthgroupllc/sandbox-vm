# shellcheck shell=bash
# Existing VMs: their address, whether one exists or is running, how to shut one down.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# linux_vm_ip NAME: VM NAME's IPv4 address (see host/linux/vm-ipv4.sh); fails if it has none yet.
linux_vm_ip() {
    local uuid
    uuid="$(linux_domain_uuid "$1")" || return 1
    linux_vm_ipv4 "$uuid"
}

# --remove runs without backend_preconditions, so first make sure libvirt answers at all:
# otherwise every VM would look missing.
backend_vm_exists() {
    local err=""
    command -v virsh >/dev/null 2>&1 \
        || die "virsh isn't installed, so setup.sh can't see libvirt's VMs. Run $(linux_prepare_cmd) first."
    if ! err="$(linux_virsh_ro uri 2>&1 >/dev/null)"; then
        err="$(echo "${err:-no answer}" | tr '\n' ' ')"
        die "Can't reach libvirt ($LINUX_URI): $err. Start it with: $LINUX_START_LIBVIRT"
    fi
    linux_domain_uuid "$1" >/dev/null
}

# The name of a libvirt VM whose name differs from $1 only in upper/lower case, on stdout (for
# --remove's "no VM named ..."); fails if there's none.
backend_similar_name() {
    local uuid name want domains
    want="$(lowercase "$1")"
    domains="$(linux_list_domains --all)" || exit 1
    while read -r uuid name; do
        [ -n "$uuid" ] || continue
        if [ "$name" != "$1" ] && [ "$(lowercase "$name")" = "$want" ]; then
            echo "$name"
            return 0
        fi
    done <<<"$domains"
    return 1
}

# Prints the IPv4 address of VM $1, or fails. Never starts or changes the VM.
backend_vm_address() {
    local uuid
    uuid="$(linux_domain_uuid "$1")" || return 1
    linux_vm_ipv4 "$uuid"
}

# Anything but "shut off" counts as running (paused, suspended, shutting down...): setup.sh never
# deletes a VM that might still be in use. A state it can't read counts as running too.
backend_vm_running() {
    local uuid state=""
    uuid="$(linux_domain_uuid "$1")" || return 1
    # The first line, taken without "| head -n 1": under pipefail, head closing the pipe early
    # could make a shut-off VM look running.
    state="$(linux_virsh_ro domstate "$uuid" 2>/dev/null)" || return 0
    state="${state%%$'\n'*}"
    [ "$state" != "shut off" ]
}

# backend_vm_paused NAME: succeeds if the VM is paused or suspended, printing how to wake it. Its
# guest agent can't answer then, so --verify can't find its address.
backend_vm_paused() {
    local uuid state=""
    uuid="$(linux_domain_uuid "$1")" || return 1
    state="$(linux_virsh_ro domstate "$uuid" 2>/dev/null)" || return 1
    case "${state%%$'\n'*}" in
      paused) echo "resume it in Virtual Machine Manager, or run: $LINUX_VIRSH resume $uuid" ;;
      pmsuspended) echo "wake it in Virtual Machine Manager, or run: $LINUX_VIRSH dompmwakeup $uuid" ;;
      *) return 1 ;;
    esac
}

# How to shut a VM down, for common.sh's "it's running; shut it down first (...)". A name virsh
# would read as an Id or UUID gets the VM's UUID instead, so pasting the hint can't stop another VM.
backend_shutdown_hint() {
    local ref="$1"
    if linux_ambiguous_name "$1"; then
        ref="$(linux_domain_uuid "$1")" || ref=""
    fi
    if [ -n "$ref" ]; then
        echo "choose Shut Down in the VM, or run: $LINUX_VIRSH shutdown $ref"
    else
        echo "choose Shut Down in the VM, or in Virtual Machine Manager"
    fi
}
