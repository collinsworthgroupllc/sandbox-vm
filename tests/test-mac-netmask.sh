#!/bin/bash
# mac_mask_prefix in host/mac/network.sh turns the netmask macOS's ifconfig prints (0xffffff00) into
# a prefix length, and refuses anything else. setup.sh uses it for the Mac's LAN networks, which
# sb-agent's firewall blocks.
#
# The function is plain bash, so it's copied out and run here, on any host. Nothing else in the Mac
# code is copied or run.

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

fn="$(sed -n '/^mac_mask_prefix() {$/,/^}$/p' "$REPO_DIR/host/mac/network.sh")"
if [ -z "$fn" ]; then
    echo "FAILED: host/mac/network.sh has no mac_mask_prefix"
    exit 1
fi
eval "$fn"

# gives MASK PREFIX: MASK is PREFIX bits long
gives() {
    local out
    out="$(mac_mask_prefix "$1")" || { bad "$1 was refused; it's /$2"; return; }
    [ "$out" = "$2" ] || bad "$1 gave /$out, not /$2"
}
# refuses MASK: MASK isn't a netmask in ifconfig's form
refuses() {
    local out
    if out="$(mac_mask_prefix "$1")"; then bad "$1 wasn't refused (gave /$out)"; fi
}

gives 0xffffff00 24
gives 0xffffffff 32
gives 0x00000000 0
gives 0xfffffffc 30
gives 0xFFFF0000 16
gives 0xffff8000 17
refuses 0xff00ff00           # the 1 bits must all come first
refuses 255.255.255.0        # ifconfig prints it in hex
refuses 0x
refuses 0x123456789
refuses abc
refuses ""

[ "$FAILED" -eq 0 ] && echo "Mac netmasks: ok"
exit "$FAILED"
