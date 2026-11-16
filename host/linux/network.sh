# shellcheck shell=bash
# The VM's network: NAT or a host bridge, and the host's LAN addresses for sb-agent's firewall.
# Part of host/linux.sh (setup.sh's Linux backend), which sources it.

# Python that prints the subnet in the libvirt network XML on its stdin. libvirt's default network
# is often 192.168.122.0/24, but not always.
LINUX_PY_NET_CIDR='
import ipaddress, sys
import xml.etree.ElementTree as ET
for ip in ET.fromstring(sys.stdin.read()).findall("ip"):
    mask = ip.get("netmask") or ip.get("prefix")
    if ip.get("address") and mask:
        print(ipaddress.ip_interface(ip.get("address") + "/" + mask).network)
        break
'

# Why bridged mode needs a bridge first, and how to make one ($1: the wired interfaces found).
linux_bridge_help() {
    local wired="$1" first="${1%%[ ,]*}"
    printf '%s\n' \
        "setup.sh doesn't change this host's networking, so create a bridge first, or use the default --network nat (it works on Wi-Fi too)." \
        "  With NetworkManager, at the host's own screen (the network drops for a moment, so not over SSH):" \
        "    sudo nmcli connection add type bridge ifname br0 con-name br0" \
        "    sudo nmcli connection add type bridge-slave ifname ${first:-<wired interface>} master br0" \
        "    sudo nmcli connection up br0" \
        "    sudo nmcli connection up bridge-slave-${first:-<wired interface>}" \
        "  Then turn off autoconnect on the wired interface's old profile (docs/network.md, 'Set up a host bridge (Linux)')." \
        "  Wired interfaces here: ${wired:-none}." \
        "  Wi-Fi can't be bridged (the access point accepts only the host's own MAC address), and macvtap" \
        "  (\"direct\" attachment) reaches the LAN but not this host, so you couldn't SSH from here into the VM."
}

# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_network_check() {
    local net="" kind name a b usable=() uplinks=() bridges="" wired="" i port="" state="" links=""
    local opt_kind="" opt_skip=""
    if [ "${NETWORK_MODE:-nat}" = nat ]; then
        LINUX_NET_ARG="network=default,model=virtio"
        net="$(linux_virsh_ro net-dumpxml default 2>/dev/null | python3 -I -c "$LINUX_PY_NET_CIDR" 2>/dev/null)" || net=""
        NETWORK_DESC="libvirt's 'default' network${net:+, $net}"
        return 0
    fi

    # Bridged: the VM joins an existing host bridge. virt-install doesn't check that the bridge
    # exists (the VM would only fail to start), so check it here.
    links="$(python3 -I "$LINUX_DIR/bridges.py" 2>&1)" \
        || die "Couldn't list this host's network interfaces: $links"
    while IFS=$'\t' read -r kind name a b; do
        case "$kind" in
          link)   [ "$name" != "${OPT_BRIDGE:-}" ] || opt_kind="$a" ;;
          bridge) if [ "$a" = ok ]; then
                      usable+=("$name"); uplinks+=("$b")
                  elif [ "$name" = "${OPT_BRIDGE:-}" ]; then
                      opt_skip="$b"
                  fi ;;
          wired)  if [ "$a" = UP ]; then linux_append wired "$name"; else linux_append wired "$name ($a)"; fi ;;
        esac
    done <<<"$links"
    for (( i = 0; i < ${#usable[@]}; i++ )); do
        linux_append bridges "${usable[i]} (port ${uplinks[i]})"
    done

    if [ -n "${OPT_BRIDGE:-}" ]; then
        [ -n "$opt_kind" ] \
            || die "There's no network interface '$OPT_BRIDGE' on this host. Bridges the VM can use: ${bridges:-none}."
        [ "$opt_kind" != wifi ] \
            || die "'$OPT_BRIDGE' is Wi-Fi, and Wi-Fi can't be bridged."$'\n'"$(linux_bridge_help "$wired")"
        [ "$opt_kind" = bridge ] \
            || die "'$OPT_BRIDGE' is a network interface, not a bridge: the VM needs a bridge that has it as a port."$'\n'"$(linux_bridge_help "$wired")"
        [ -z "$opt_skip" ] \
            || die "The bridge '$OPT_BRIDGE' can't be used for the VM: $opt_skip."$'\n'"$(linux_bridge_help "$wired")"
        LINUX_BRIDGE="$OPT_BRIDGE"
    else
        case "${#usable[@]}" in
          0) die "--network bridged needs a host bridge with a wired port, and this host has none."$'\n'"$(linux_bridge_help "$wired")" ;;
          1) LINUX_BRIDGE="${usable[0]}" ;;
          *) die "This host has several bridges the VM could join: $bridges. Choose one with --bridge NAME." ;;
        esac
    fi
    for (( i = 0; i < ${#usable[@]}; i++ )); do
        [ "${usable[i]}" != "$LINUX_BRIDGE" ] || port="${uplinks[i]}"
    done
    state="$(cat "/sys/class/net/$LINUX_BRIDGE/operstate" 2>/dev/null || true)"
    [ "$state" != down ] || warn "The bridge $LINUX_BRIDGE is down (no cable?): the VM won't get a network until it's up."
    # Docker loads br_netfilter, which sends bridged traffic through the host's iptables FORWARD
    # chain, and sets that chain's policy to DROP when it turns on IP forwarding itself.
    if [ "$(cat /proc/sys/net/bridge/bridge-nf-call-iptables 2>/dev/null || true)" = 1 ]; then
        warn "br_netfilter is loaded (Docker does that), so the host's iptables FORWARD rules also filter the VM's bridged traffic; if their policy is DROP, the VM gets no network. Check with: sudo iptables -S FORWARD"
    fi
    LINUX_NET_ARG="bridge=$LINUX_BRIDGE,model=virtio"
    NETWORK_DESC="on the host bridge $LINUX_BRIDGE, wired port $port"
}
backend_lan_addresses() {
    command -v ip >/dev/null 2>&1 || return 0
    python3 -I "$LINUX_DIR/lan-addresses.py"
}

# The interface this host sends internet traffic through, e.g. wlp2s0 or wg0: the route to 1.1.1.1
# (only looked up; nothing is sent). "ip route get" follows policy routing, as wg-quick sets up, and
# the two half routes (0.0.0.0/1 and 128.0.0.0/1) some VPNs use instead of a default route. Fails if
# there's no route.
backend_internet_interface() {
    local out i
    local -a w
    out="$(ip route get 1.1.1.1 2>/dev/null)" || return 1
    # 1.1.1.1 via 192.168.1.1 dev wlp2s0 src 192.168.1.23 uid 1000
    read -r -a w <<< "$out"
    for (( i = 0; i + 1 < ${#w[@]}; i++ )); do
        if [ "${w[i]}" = dev ]; then
            printf '%s\n' "${w[i+1]}"
            return 0
        fi
    done
    return 1
}
