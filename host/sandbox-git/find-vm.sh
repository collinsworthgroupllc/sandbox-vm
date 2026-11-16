# shellcheck shell=bash
# Finding the VM: its address from libvirt or UTM (--vm NAME) or --host, and the sandbox remote.
# Part of sandbox-git, which sources it.

# Prints the IPv4 address of the VM named $1 (looked up the same way on every run, because DHCP can
# hand out a new one), or prints why not on stderr and fails. Never starts or changes the VM.
vm_address() {
    [[ $1 =~ $NAME_RE ]] || { say_error "'$1' isn't a VM name setup.sh would make."; return 1; }
    case "$(uname -s)" in
      Linux)  linux_vm_address "$1" ;;
      Darwin) mac_vm_address "$1" ;;
      *) say_error "--vm only works on Linux (libvirt) and macOS (UTM). Use --host ADDRESS instead."; return 1 ;;
    esac
}

# Linux, as setup.sh's backend finds it (linux_vm_ipv4, in host/linux/vm-ipv4.sh), once the VM is
# found and running. Its own queries (the VMs, the VM's state) use libvirt's read-only socket. The
# VM is looked up by its exact name, then used by UUID: virsh reads a name made of digits as a
# running VM's Id, so "virsh domstate 1" could be another VM.
linux_vm_address() {
    local name="$1" uuid="" line state out addr
    local ro="virsh -r -c qemu:///system"
    if ! command -v virsh >/dev/null 2>&1; then
        say_error "virsh isn't installed, so --vm can't look up '$name'. Use --host ADDRESS instead."
        return 1
    fi
    if ! out="$(LC_ALL=C $ro list --all --uuid --name 2>&1)"; then
        say_error "Can't ask libvirt for its VMs ($(printf '%s' "$out" | tr '\n' ' ')). Is libvirt running? Or give the VM's address with --host ADDRESS."
        return 1
    fi
    while IFS= read -r line; do
        [ "${line#* }" = "$name" ] || continue
        uuid="${line%% *}"
        break
    done <<EOF
$out
EOF
    if [ -z "$uuid" ]; then
        say_error "libvirt has no VM named '$name' (names are case-sensitive). List them with: virsh -c qemu:///system list --all"
        return 1
    fi
    state="$(LC_ALL=C $ro domstate "$uuid" 2>/dev/null)" || state="in an unknown state"
    state="${state%%$'\n'*}"
    if [ "$state" != running ]; then
        say_error "VM '$name' is $state. Start it and wait for it to boot, then try again."
        return 1
    fi
    if addr="$(linux_vm_ipv4 "$uuid")" && is_ipv4 "$addr"; then
        printf '%s\n' "$addr"
        return 0
    fi
    say_error "Couldn't find the IPv4 address of VM '$name' in libvirt's DHCP leases, its guest agent or the ARP table. If it's still booting, wait a minute and try again; otherwise give it with --host ADDRESS (in the VM: ip -4 addr)."
    return 1
}

# macOS: utmctl asks the VM's guest agent. Only a strict IPv4 address is taken from the answer. UTM
# is where setup.sh looks for it: SANDBOX_UTM_APP, or /Applications/UTM.app.
mac_vm_address() {
    local name="$1" utmctl="${SANDBOX_UTM_APP:-/Applications/UTM.app}/Contents/MacOS/utmctl" out addr status
    if [ ! -x "$utmctl" ]; then
        utmctl="$(command -v utmctl 2>/dev/null)" || {
            say_error "UTM isn't installed at ${SANDBOX_UTM_APP:-/Applications/UTM.app}, so --vm can't look up '$name'. Use --host ADDRESS instead."
            return 1
        }
    fi
    status=0
    out="$("$utmctl" ip-address "$name" 2>&1)" || status=$?
    # utmctl exits 0 even when macOS refused its Apple Events, so the text is checked first. A failed
    # event prints "Error from event: <description>", in the Mac's language, so only the code is
    # matched: -1743 is a refused permission, -600 no desktop session (over SSH, say).
    case "$out" in
      *-1743*|*[Nn]"ot authorized"*)
        say_error "macOS didn't let utmctl talk to UTM. Allow it in System Settings → Privacy & Security → Automation (turn on UTM under your terminal app), then try again."
        return 1 ;;
      *"Error from event:"*"-600"[!0-9]*)
        say_error "utmctl can't reach UTM without a desktop session (as over SSH). Run sandbox-git in a terminal on the Mac's desktop, or give the VM's address with --host ADDRESS."
        return 1 ;;
      *"Error from event:"*)
        out="${out#*Error from event: }"
        say_error "utmctl couldn't ask UTM for the address of VM '$name' ($(printf '%s' "${out%%$'\n'*}" | clean)). Open UTM to check it runs, or give the address with --host ADDRESS."
        return 1 ;;
    esac
    if [ "$status" -ne 0 ]; then
        say_error "utmctl couldn't get the address of VM '$name' ($(printf '%s' "$out" | clean)). Is the VM running and fully booted? Otherwise give it with --host ADDRESS."
        return 1
    fi
    addr="$(mac_first_ipv4 <<< "$out")"
    if [ -n "$addr" ] && is_ipv4 "$addr"; then
        printf '%s\n' "$addr"
        return 0
    fi
    say_error "utmctl lists no IPv4 address for VM '$name' yet. If it's still booting, wait a minute and try again; otherwise give it with --host ADDRESS."
    return 1
}

# Reads the 'sandbox' remote into URL_HOST and URL_PATH (both empty if there's no such remote).
# Dies if the remote exists but isn't one sandbox-git made: sandbox-git only ever logs in as sb-agent.
load_remote() {
    local url re
    URL_HOST=""; URL_PATH=""
    url="$(git config --get "remote.$REMOTE.url" 2>/dev/null)" || return 0
    re="^ssh://$VM_USER@(\[[0-9A-Fa-f:.]+\]|[A-Za-z0-9][A-Za-z0-9.-]*)(/[A-Za-z0-9._/~-]+)$"
    if ! [[ $url =~ $re ]]; then
        die "This repo's remote '$REMOTE' ($url) isn't one sandbox-git made (ssh://$VM_USER@ADDRESS/...). Rename it (git remote rename $REMOTE OTHER-NAME) and run sandbox-git init again."
    fi
    URL_HOST="${BASH_REMATCH[1]}"
    URL_PATH="${BASH_REMATCH[2]}"
    URL_HOST="${URL_HOST#\[}"; URL_HOST="${URL_HOST%\]}"
}

# Sets ADDR (the VM's address, no brackets) from --host, --vm, the remembered VM or the remote, and
# remembers --vm/--host for later runs.
resolve_address() {
    local remembered=""
    if [ -n "$OPT_HOST" ]; then
        ADDR="$(valid_host "$OPT_HOST")" ||
            die "'$OPT_HOST' isn't an IP address or host name. Example: --host 192.168.122.45"
        git config --unset "sandbox-git.vm" 2>/dev/null || true
        return 0
    fi
    if [ -n "$OPT_VM" ]; then
        ADDR="$(vm_address "$OPT_VM")" || exit 1
        git config "sandbox-git.vm" "$OPT_VM"
        return 0
    fi
    remembered="$(git config --get "sandbox-git.vm" 2>/dev/null || true)"
    if [ -n "$remembered" ]; then
        if ADDR="$(vm_address "$remembered" 2>/dev/null)"; then
            return 0
        fi
        [ -n "$URL_HOST" ] ||
            die "Couldn't look up the address of VM '$remembered'. Run with --vm $remembered to see why, or use --host ADDRESS."
        warn "Couldn't look up the address of VM '$remembered' (--vm $remembered shows why); trying its last known address, $URL_HOST."
    fi
    [ -n "$URL_HOST" ] ||
        die "Say which VM: --vm NAME (a VM made by setup.sh) or --host ADDRESS. Example: sandbox-git --vm xubuntu26-sb2 init"
    ADDR="$URL_HOST"
}

# Points the remote at ADDR when the VM's address has changed.
update_remote_address() {
    if [ -z "$URL_PATH" ] || [ "$ADDR" = "$URL_HOST" ]; then
        return 0
    fi
    git remote set-url "$REMOTE" "ssh://$VM_USER@$(url_host "$ADDR")$URL_PATH"
    note "The VM's address changed; remote '$REMOTE' now points at $ADDR."
    URL_HOST="$ADDR"
}
