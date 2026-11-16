# shellcheck shell=bash
# The VM's network: shared (NAT) or bridged, and the host's LAN addresses for sb-agent's
# firewall.
# Part of host/mac.sh (setup.sh's macOS backend), which sources it.

# mac_route_if DESTINATION: the interface of the route to DESTINATION (e.g. en0), from
# "route -n get DESTINATION"
mac_route_if() {
    local line
    line="$(route -n get "$1" 2>/dev/null | grep 'interface:')" || return 1
    line="${line#*interface:}"
    line="${line// /}"
    [ -n "$line" ] && printf '%s\n' "$line"
}

# The interface of the default route (e.g. en0)
mac_default_route_if() { mac_route_if default; }

# The interface this Mac sends internet traffic through, e.g. en0 or utun4: the route to 1.1.1.1
# (only looked up; nothing is sent). That also finds a VPN that uses two half routes (0.0.0.0/1 and
# 128.0.0.0/1) instead of the default route. Fails if there's no route.
backend_internet_interface() { mac_route_if 1.1.1.1; }

# NETWORK_DESC and the plist's network settings: MAC_NET_MODE (UTM "Shared" =
# Apple's vmnet NAT, "Bridged" = vmnet bridged) and MAC_BRIDGE_IF (empty =
# leave BridgeInterface out, so UTM picks the first interface macOS lists).
# host/common.sh has already refused --bridge without --network bridged.
# shellcheck disable=SC2034  # sets globals that host/common.sh reads
backend_network_check() {
    local defif=""
    MAC_BRIDGE_IF=""
    case "$NETWORK_MODE" in
      nat)
        MAC_NET_MODE=Shared
        NETWORK_DESC="UTM's Shared Network, usually 192.168.64.0/24; only this Mac, and other VMs on it, can reach the VM"
        ;;
      bridged)
        MAC_NET_MODE=Bridged
        if [ -n "${OPT_BRIDGE:-}" ]; then
            case " $(ifconfig -l 2>/dev/null) " in
              *" $OPT_BRIDGE "*) ;;
              *) die "${BRIDGE_SHOWN:---bridge $OPT_BRIDGE}: this Mac has no network interface of that name. Its interfaces: $(ifconfig -l 2>/dev/null). Ethernet and Wi-Fi are en0, en1, … (networksetup -listallhardwareports shows which is which); or leave --bridge out to use the default-route interface." ;;
            esac
            case "$OPT_BRIDGE" in
              en[0-9]*) ;;
              *) warn "${BRIDGE_SHOWN:---bridge $OPT_BRIDGE} isn't an Ethernet or Wi-Fi interface (en0, en1, …); UTM may not be able to bridge onto it." ;;
            esac
            MAC_BRIDGE_IF="$OPT_BRIDGE"
        else
            defif="$(mac_default_route_if)" || defif=""
            case "$defif" in en[0-9]*) MAC_BRIDGE_IF="$defif" ;; esac
        fi
        if [ -n "$MAC_BRIDGE_IF" ]; then
            NETWORK_DESC="UTM's Bridged mode on $MAC_BRIDGE_IF: the VM gets its own address from your LAN"
        else
            NETWORK_DESC="UTM's Bridged mode on the interface UTM picks, usually en0: the VM gets its own address from your LAN"
            warn "The default route goes through ${defif:-no interface} rather than Ethernet or Wi-Fi (a VPN?), so UTM picks the interface to bridge onto (the first one macOS lists, usually en0). To choose it, add --bridge en0 (or en1, …)."
        fi
        ;;
      *)
        die "Unknown network mode '$NETWORK_MODE' — use --network nat or --network bridged."
        ;;
    esac
}

# Prefix length of a netmask as macOS's ifconfig prints it (0xffffff00).
mac_mask_prefix() {
    local mask="$1" n bits=0
    [[ "$mask" =~ ^0x[0-9a-fA-F]{1,8}$ ]] || return 1
    n=$(( 16#${mask#0x} ))
    while (( n & 0x80000000 )); do
        bits=$(( bits + 1 ))
        n=$(( (n << 1) & 0xffffffff ))
    done
    (( n == 0 )) || return 1   # not a contiguous mask
    printf '%s\n' "$bits"
}

# Whether interface $1 is one whose LAN sb-agent's firewall should block: every
# Ethernet/Wi-Fi interface (en*), plus the default-route interface ($2) unless
# it's a tunnel, bridge or other virtual interface.
mac_lan_interface() {
    case "$1" in
      en[0-9]*) return 0 ;;
      lo*|utun*|ipsec*|ppp*|tun*|tap*|gif*|stf*|bridge*|vmenet*|awdl*|llw*|anpi*|ap[0-9]*|feth*|vnet*) return 1 ;;
    esac
    [ "$1" = "$2" ]
}

# The Mac's own addresses with their prefix length (192.168.1.23/24,
# 2001:db8:1:2::5/64), one per line, on its LAN interfaces. Link-local IPv6
# addresses (%zone) are left out; host/common.sh decides what to block.
backend_lan_addresses() {
    local defif out line iface="" take=false i plen
    local -a w
    defif="$(mac_default_route_if)" || defif=""
    out="$(ifconfig 2>/dev/null)" || return 0
    while IFS= read -r line; do
        case "$line" in
          $'\t'*|" "*) ;;   # a detail line of the current interface
          *": flags="*)
            # "en0: flags=8863<UP,...> mtu 1500" starts each interface.
            iface="${line%%:*}"
            if mac_lan_interface "$iface" "$defif"; then take=true; else take=false; fi
            continue ;;
        esac
        [ "$take" = true ] || continue
        read -r -a w <<< "$line"
        [ "${#w[@]}" -ge 4 ] || continue
        case "${w[0]}" in
          inet)
            # inet 192.168.1.23 netmask 0xffffff00 broadcast 192.168.1.255
            # (a /0 "LAN" would block all of sb-agent's IPv4, so it's left out)
            for (( i = 2; i + 1 < ${#w[@]}; i++ )); do
                [ "${w[i]}" = netmask ] || continue
                if plen="$(mac_mask_prefix "${w[i+1]}")" && [ "$plen" -gt 0 ]; then
                    printf '%s/%s\n' "${w[1]}" "$plen"
                fi
                break
            done ;;
          inet6)
            # inet6 2001:db8::5 prefixlen 64 autoconf secured
            case "${w[1]}" in *%*|fe80:*|FE80:*) continue ;; esac
            for (( i = 2; i + 1 < ${#w[@]}; i++ )); do
                [ "${w[i]}" = prefixlen ] || continue
                printf '%s/%s\n' "${w[1]}" "${w[i+1]}"
                break
            done ;;
        esac
    done <<< "$out"
}
