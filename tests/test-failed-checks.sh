#!/bin/bash
# A check that can't run must say so, not answer as if all were well: a virsh that fails isn't "no
# VMs", which would make a taken name look free, and a bridge listing that fails isn't "no bridges".
#
# Loads setup.sh's Linux libraries, which only define functions, with virsh and python3 replaced by
# shell functions, so nothing touches libvirt or changes anything.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stubs
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
# shellcheck source=/dev/null
. "$REPO_DIR/host/linux.sh"
set +e +o pipefail
die() { echo "die: $*" >&2; exit 3; }
LINUX_URI=qemu:///system
LINUX_VIRSH=virsh
SETUP_CMD=./setup.sh

# What virsh prints for "list --all --uuid --name", and whether it fails
VIRSH_OUT="" VIRSH_RC=0
linux_virsh_ro() {
    [ "$VIRSH_RC" -eq 0 ] || return "$VIRSH_RC"
    printf '%s\n' "$VIRSH_OUT"
}

# stops NAME COMMAND...: with virsh failing, COMMAND must stop and say libvirt didn't answer
stops() {
    local name="$1" out
    shift
    if out="$( ("$@") 2>&1)"; then
        bad "$name: carried on when virsh failed"
    fi
    case "$out" in
        *"libvirt didn't answer"*) ;;
        *) bad "$name: wanted a message about libvirt, got: ${out:-nothing}" ;;
    esac
}

VIRSH_RC=1
stops "looking up a VM" linux_domain_uuid vm1
stops "checking a name is free" linux_name_clash vm1
stops "listing VM names" backend_vm_names
stops "looking for a similar name" backend_similar_name vm1

# When virsh works, they behave as before
VIRSH_RC=0
VIRSH_OUT="$(printf '11111111-1111-1111-1111-111111111111 vm1\n22222222-2222-2222-2222-222222222222 vm2')"
[ "$(linux_domain_uuid vm2)" = 22222222-2222-2222-2222-222222222222 ] || bad "linux_domain_uuid didn't find vm2"
if linux_domain_uuid vm3 >/dev/null 2>&1; then bad "linux_domain_uuid found a VM that isn't there"; fi
[ "$(linux_name_clash vm1)" = "exact vm1" ] || bad "linux_name_clash didn't find vm1"
[ "$(backend_vm_names | tr '\n' ' ')" = "vm1 vm2 " ] || bad "backend_vm_names got the names wrong"
[ "$(backend_similar_name VM1)" = vm1 ] || bad "backend_similar_name didn't find vm1"

# A host with no VMs isn't an error, and gives no blank names
VIRSH_OUT=""
if linux_domain_uuid vm1 >/dev/null 2>&1; then bad "no VMs: a VM was found"; fi
if linux_name_clash vm1 >/dev/null 2>&1; then bad "no VMs: a name clashed"; fi
[ -z "$(backend_vm_names)" ] || bad "no VMs: backend_vm_names printed something"

# --- The bridge listing ---
python3() { echo "Traceback: ip wasn't found"; return 1; }
NETWORK_MODE=bridged
out="$( (backend_network_check) 2>&1)"
case "$out" in
    *"ip wasn't found"*) ;;
    *) bad "a failed bridge listing didn't give its reason: $out" ;;
esac
unset -f python3

# --- A name taken by a running VM: its message says how to shut it down ---
backend_name_taken() { return 0; }
backend_vm_exists() { return 0; }
removal_refusal() { echo running; }
backend_shutdown_hint() { echo "HINT FOR $1"; }
# (An array can't be set in front of a command: there it's the string "(-n vm1)".)
out="$(
    OPT_NAME=vm1 OPT_STORAGE="" NAME_WHERE=""
    SETUP_ARGS=(-n vm1 --claude)
    choose_name 2>&1
)"
case "$out" in
    *"HINT FOR vm1"*) ;;
    *) bad "a running VM's message has no shutdown hint: $(printf '%s' "$out" | cut -c1-160)" ;;
esac
case "$out" in
    *"./setup.sh -n NEWNAME --claude"$'\n'*) ;;
    *) bad "a running VM's message doesn't give setup.sh's options with the new name: $out" ;;
esac
case "$out" in
    *"command not found"*) bad "a running VM's message called something that isn't there" ;;
esac

# --- A failed list of VMs for the hostname check: one warning, not silence ---
backend_vm_names() { return 1; }
out="$(
    WARNINGS=()
    load_vm_hostnames
    load_vm_hostnames
    printf '%s\n' "${WARNINGS[@]}"
)"
[ "$(grep -c "couldn't check that no other VM gets the same hostname" <<<"$out")" -eq 1 ] ||
    bad "a failed list of VMs didn't give one warning about hostnames: $out"

# --- Nothing lists VMs from where a failure can't stop setup.sh ---
# A loop that reads a list from < <(...) carries on with no VMs when the list fails
if grep -nE '< <\( *(linux_(list_)?domains|backend_vm_names|linux_virsh_ro +list)( |\)|$)' \
        "$REPO_DIR"/host/linux/*.sh "$REPO_DIR"/host/common/*.sh; then
    bad "these read the VM list where a failure looks like no VMs"
fi
if grep -n 'mac_utm_load_list || true' "$REPO_DIR"/host/mac/*.sh; then
    bad "a Mac check ignores a failed list of VMs"
fi

[ "$FAILED" -eq 0 ] && echo "failed checks: ok"
exit "$FAILED"
