#!/bin/bash
# sandbox-git --vm NAME on a Mac (mac_vm_address in host/sandbox-git/find-vm.sh): utmctl exits 0
# even when macOS refused its Apple Events, so the error text decides. A refused Automation
# permission (-1743) and no desktop session (-600) each get their own advice, not "still booting".
# A stand-in utmctl, found through SANDBOX_UTM_APP, prints what the real one would; nothing talks
# to UTM.

# The copied-out function calls these stand-ins
# shellcheck disable=SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

eval "$(sed -n '/^mac_vm_address() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/find-vm.sh")"
command -v mac_vm_address >/dev/null || { bad "find-vm.sh has no mac_vm_address"; exit 1; }
# shellcheck source=/dev/null
. "$REPO_DIR/host/mac/vm-ipv4.sh"
eval "$(sed -n '/^is_ipv4() {$/,/^}$/p' "$REPO_DIR/host/sandbox-git/helpers.sh")"
say_error() { printf '%s\n' "$*"; }
clean() { cat; }

# The stand-in is UTM's utmctl, through SANDBOX_UTM_APP, so a Mac's real UTM isn't asked. It logs
# each call, to show it was the one asked.
export SANDBOX_UTM_APP="$T/UTM.app"
mkdir -p "$SANDBOX_UTM_APP/Contents/MacOS"
cat >"$SANDBOX_UTM_APP/Contents/MacOS/utmctl" <<STUB
#!/bin/sh
echo "\$*" >>"$T/calls"
printf '%s\n' "\$UTMCTL_OUT"
exit "\${UTMCTL_RC:-0}"
STUB
chmod +x "$SANDBOX_UTM_APP/Contents/MacOS/utmctl"

# lookup OUT RC: what mac_vm_address prints when utmctl prints OUT and exits with RC
lookup() { UTMCTL_OUT="$1" UTMCTL_RC="$2" mac_vm_address sandbox 2>&1; }

out="$(lookup "192.168.64.5" 0)"
[ "$out" = 192.168.64.5 ] || bad "an address: $out"
[ "$(cat "$T/calls" 2>/dev/null)" = "ip-address sandbox" ] || bad "the stand-in utmctl wasn't the one asked: $(cat "$T/calls" 2>/dev/null)"
out="$(lookup "Error from event: The operation couldn’t be completed. (OSStatus error -1743.)" 0)"
case "$out" in *"Privacy & Security → Automation"*) ;; *) bad "a refused Automation permission, exit 0: $out" ;; esac
out="$(lookup "Error from event: Der Vorgang konnte nicht abgeschlossen werden. (OSStatus-Fehler -600.)" 0)"
case "$out" in *"without a desktop session"*) ;; *) bad "no desktop session, exit 0: $out" ;; esac
out="$(lookup "Error from event: a timeout" 0)"
case "$out" in *"couldn't ask UTM"*"a timeout"*) ;; *) bad "another event error, exit 0: $out" ;; esac
for o in "OSStatus error -1743" "Error from event: (OSStatus error -1743.)" "Error from event: (OSStatus error -600.)" "Error from event: a timeout"; do
    case "$(lookup "$o" 0)" in *"still booting"*) bad "an event error was called still booting: $o" ;; esac
done
out="$(lookup "" 0)"
case "$out" in *"lists no IPv4 address"*"still booting"*) ;; *) bad "no address yet: $out" ;; esac
out="$(lookup "OSStatus error -1743" 1)"
case "$out" in *"Privacy & Security → Automation"*) ;; *) bad "a refused Automation permission, exit 1: $out" ;; esac

[ "$FAILED" -eq 0 ] && echo "sandbox-git --vm on a Mac: ok"
exit "$FAILED"
