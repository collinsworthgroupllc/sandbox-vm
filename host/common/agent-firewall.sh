# shellcheck shell=bash
# sb-agent's first firewall rules: this host's networks and public IPv4 address to
# block, the --allow exceptions and the --block rules; and whether a VPN carries this host's
# traffic, so that the public IPv4 address found is the VPN's.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# fw_rule_key LINE: what a rules-file line applies to, without its kind or label: "NETWORK" or
# "ADDRESS PORT PROTOCOL"
fw_rule_key() {
    printf '%s\n' "$1" | awk '{ if ($1 ~ /-network$/) print $2; else print $2, $3, $4 }'
}

# add_fw_rule LINE: adds a rules-file line to FW_RULES unless the same rule (whatever its label) is
# already there
add_fw_rule() {
    local key
    key="${1%% *} $(fw_rule_key "$1")"
    case "$FW_SEEN" in *"|$key|"*) return 0 ;; esac
    FW_SEEN="$FW_SEEN|$key|"
    FW_RULES+=("$1")
}

# This network's public IPv4 address on stdout; fails if no lookup service answers with one
detect_public_ipv4() {
    local url ip
    for url in "${PUBLIC_IP_URLS[@]}"; do
        ip="$(curl -4 -fsS --max-time 5 "$url" 2>/dev/null | tr -d '[:space:]')" || continue
        [[ "$ip" =~ ^[0-9]{1,3}(\.[0-9]{1,3}){3}$ ]] || continue
        if netrule is-global "$ip" 2>/dev/null; then
            echo "$ip"
            return 0
        fi
    done
    return 1
}

# vpn_interface NAME: whether network interface NAME is a VPN's. On a Mac every VPN uses utun, ipsec
# or ppp. On Linux, by its name: tun and tap (OpenVPN, OpenConnect and most others), wg (WireGuard),
# ppp, cscotun (Cisco), gpd (GlobalProtect), tailscale (with an exit node), nordlynx and nordtun
# (NordVPN), proton (ProtonVPN), CloudflareWARP; or, whatever its name, by its kind: a tun device,
# WireGuard, OpenVPN's kernel offload (ovpn, or ovpn-dco from the older module), or route-based
# IPsec (an XFRM interface or a VTI) (ip -d link). Policy-based IPsec, the
# default for strongSwan and libreswan, adds no interface, so it isn't found.
vpn_interface() {
    local out
    [ -n "$1" ] || return 1
    case "$1" in
      utun*|ipsec*|ppp*|tun*|tap*|wg*|cscotun*|gpd*|tailscale*|nordlynx|nordtun*|proton*|CloudflareWARP) return 0 ;;
    esac
    [ "${HOST_KIND:-}" = linux ] || return 1
    out="$(ip -d -o link show dev "$1" 2>/dev/null)" || return 1
    grep -qE '\\ +(tun|wireguard|ovpn|ovpn-dco|xfrm|vti|vti6)( |$)' <<<"$out"
}

# detect_firewall: sb-agent's first rules (FW_RULES → the VM's /etc/sb-agent-net.conf) and the
# detected public IPv4 (FW_DETECTED → /var/lib/sb-agent-net/detected.conf). Blocked: every private
# network, this host's LAN networks they don't cover, the /48 of its global IPv6 addresses and this
# network's public IPv4; then the --allow exceptions and the --block rules. VPN_IF: with NAT, the
# VPN interface this host's internet traffic goes through, if any. LAN_IPV6: the first of those
# IPv6 /48s, if any. ROUTER_V6: true when the VM may get IPv6, so the summary warns about the
# router's own IPv6 address: always with bridged networking (the VM takes IPv6 from the LAN even
# when this host has it turned off), and on a Mac with IPv6, whose shared network (Apple's vmnet)
# gives the VM IPv6 through NAT66. Linux NAT doesn't: libvirt's default network has no IPv6.
detect_firewall() {
    local net label addr rule out i key
    local private=() allows=() allow_keys=""
    FW_RULES=(); FW_DETECTED=(); FW_SEEN=""; LAN_IPV6=""; ROUTER_V6=""
    out="$(netrule private)" || die "Couldn't run $REPO_DIR/vm/netrule.py (see above)."
    while IFS=$'\t' read -r net label; do
        [ -n "$net" ] || continue
        private+=("$net")
        add_fw_rule "block-network $net $label"
    done <<EOF
$out
EOF

    while IFS= read -r addr; do
        addr="$(trim "$addr")"
        [ -n "$addr" ] || continue
        case "$addr" in
          *:*)
            # A global IPv6 address: block its /48, the most a site usually gets (v6-48 fails for
            # the others, which the private ranges cover)
            net="$(netrule v6-48 "$addr" 2>/dev/null)" || continue
            add_fw_rule "block-network $net your IPv6 network (detected at setup)"
            LAN_IPV6="${LAN_IPV6:-$net}"
            ;;
          *)
            net="$(netrule network-of "$addr" 2>/dev/null)" || { warn "Skipping this host's address '$addr', which isn't an IPv4 address/length."; continue; }
            # No LAN is bigger than a /8: a shorter prefix comes from a wrong netmask, and blocking
            # it (0.0.0.0/0 at worst) would cut sb-agent off from most of the internet
            case "$net" in
              */[0-7])
                warn "Not blocking $net (from this host's address $addr) for sb-agent: that's too big to be a LAN. To block a network yourself: sudo agent-net block NETWORK, in the VM."
                continue
                ;;
            esac
            # A LAN on a private range is blocked already
            if [ ${#private[@]} -gt 0 ] && netrule covered "$net" "${private[@]}" 2>/dev/null; then
                continue
            fi
            add_fw_rule "block-network $net host LAN (detected at setup)"
            ;;
        esac
    done <<EOF
$(backend_lan_addresses)
EOF

    i=0
    while [ "$i" -lt "${#ALLOW_RULES[@]}" ]; do
        rule="${ALLOW_RULES[i]}"
        out="$(netrule rule allow "$rule" 2>&1)" \
            || die "${ALLOW_SHOWN[i]}: ${out#Error: }"
        allows+=("$out")
        add_fw_rule "$out setup --allow"
        allow_keys="$allow_keys|$(fw_rule_key "$out")|"
        i=$((i + 1))
    done

    # An address (and port) is either allowed or blocked, so a --block of what an --allow names is
    # refused. One inside an allowed network gets fw_check_allow's warning below.
    i=0
    while [ "$i" -lt "${#BLOCK_RULES[@]}" ]; do
        rule="${BLOCK_RULES[i]}"
        out="$(netrule rule block "$rule" 2>&1)" \
            || die "${BLOCK_SHOWN[i]}: ${out#Error: }"
        key="$(fw_rule_key "$out")"
        case "$allow_keys" in
          *"|$key|"*) die "${BLOCK_SHOWN[i]}: an --allow (or ALLOW) names the same rule. Keep one of them." ;;
        esac
        add_fw_rule "$out setup --block"
        i=$((i + 1))
    done

    PUBLIC_IPV4=""
    if PUBLIC_IPV4="$(detect_public_ipv4)"; then
        FW_DETECTED+=("block-network $PUBLIC_IPV4 public IPv4 of this network (detected at setup)")
    fi
    # With NAT, a VPN that carries this host's internet traffic carries the VM's too. Then the
    # public IPv4 address found here and in the VM is the VPN's, and the router's own isn't blocked
    # (VPN_RISK). Bridged traffic skips the host's VPN.
    VPN_IF=""
    if [ "$NETWORK_MODE" = nat ]; then
        VPN_IF="$(backend_internet_interface)" || VPN_IF=""
        vpn_interface "$VPN_IF" || VPN_IF=""
    fi

    if [ "$NETWORK_MODE" = bridged ] || { [ -n "$LAN_IPV6" ] && [ "${HOST_KIND:-}" = mac ]; }; then
        ROUTER_V6=true
    fi

    FW_OPENED="" FW_PART=""
    i=0
    while [ "$i" -lt "${#allows[@]}" ]; do
        fw_check_allow "${allows[i]}" "${ALLOW_SHOWN[i]}"
        i=$((i + 1))
    done
}

# fw_check_allow LINE SHOWN: for an --allow (rules-file LINE, given as SHOWN) of a network that
# covers blocked networks, which allowed networks win over: a blocked network that is the same one
# is left out, as agent-net allow does (an address is either allowed or blocked: with both, agent-net
# remove would delete both), and the others it covers get "NETWORK<TAB>SHOWN" lines in FW_OPENED,
# for the summary. Either way with a warning. For an --allow of a port, only a warning: that port is
# open on every device in each blocked network the address covers. An --allow of part of a blocked
# network gets "LINE<TAB>NETWORKS" in FW_PART, for the summary's note. As in agent-net, an IPv4
# block counts in its NAT64 form too (netrule opens).
fw_check_allow() {
    local allow line net opens what n in_rules in_detected opened="" single="" part="" replaced=""
    local kept=() port="" proto="" nets=() detected=()
    case "$1" in
      allow-network\ *) allow="${1#allow-network }" ;;
      allow\ *) read -r _ allow port proto <<<"$1" ;;
      *) return 0 ;;
    esac
    # The blocked networks, and whether each is a detected one (FW_DETECTED)
    n=0
    for line in ${FW_RULES[@]+"${FW_RULES[@]}"} - ${FW_DETECTED[@]+"${FW_DETECTED[@]}"}; do
        if [ "$line" = - ]; then n=1; continue; fi
        case "$line" in block-network\ *) ;; *) continue ;; esac
        net="${line#block-network }"; net="${net%% *}"
        nets+=("$net"); detected+=("$n")
    done
    [ ${#nets[@]} -gt 0 ] || return 0
    opens="$(netrule opens "$allow" "${nets[@]}")" || return 0
    while read -r what net; do
        [ -n "$net" ] || continue
        if [ "$what" = part ]; then
            part="${part:+$part, }$net"
            continue
        fi
        # Each network once (netrule opens names it once), wherever it's blocked: the rules, the
        # detected list, or both
        in_rules=false in_detected=false n=0
        while [ "$n" -lt "${#nets[@]}" ]; do
            if [ "${nets[n]}" = "$net" ] && [ "${detected[n]}" = 0 ]; then in_rules=true; fi
            if [ "${nets[n]}" = "$net" ] && [ "${detected[n]}" = 1 ]; then in_detected=true; fi
            n=$((n + 1))
        done
        if [ -n "$port" ]; then
            case "$net" in */*) opened="${opened:+$opened, }$net" ;; *) single="${single:+$single, }$net" ;; esac
            continue
        fi
        if [ "$net" = "$allow" ] && [ "$in_rules" = true ]; then
            replaced="$net"
            kept=()
            for line in "${FW_RULES[@]}"; do
                case "$line" in "block-network $net "*|"block-network $net") continue ;; esac
                kept+=("$line")
            done
            FW_RULES=(${kept[@]+"${kept[@]}"})
        fi
        if [ "$net" != "$allow" ] || [ "$in_detected" = true ]; then
            opened="${opened:+$opened, }$net"
            FW_OPENED="$FW_OPENED$net"$'\t'"$2"$'\n'
        fi
    done <<EOF
$opens
EOF
    if [ -n "$replaced" ]; then
        WARNINGS+=("$2 takes the place of the rule blocking $replaced, so sb-agent can reach it. Removing that allow later in the VM (sudo agent-net remove $allow) doesn't bring the block back; to block it again: sudo agent-net block $allow")
    fi
    if [ -n "$opened" ] && [ -n "$port" ]; then
        WARNINGS+=("$2 opens port $port/$proto on every device in networks sb-agent's firewall blocks, such as your router's admin page: $opened.")
    elif [ -n "$opened" ]; then
        WARNINGS+=("$2 covers networks sb-agent's firewall blocks, and allowed networks win over blocked ones, so sb-agent can reach these: $opened.")
    fi
    if [ -n "$single" ]; then
        WARNINGS+=("$2 opens port $port/$proto on $single, which sb-agent's firewall blocks.")
    fi
    if [ -n "$part" ]; then
        FW_PART="${FW_PART:-}$1"$'\t'"$part"$'\n'
    fi
}

# fw_part_note LINE: for an allow LINE that opens part of a blocked network (FW_PART), its note
fw_part_note() {
    local rule nets
    while IFS=$'\t' read -r rule nets; do
        [ -n "$rule" ] || continue
        case "$1" in
          "$rule"|"$rule "*)
            printf ' (part of %s: your router too, if it'"'"'s in this range)' "$nets"
            return 0 ;;
        esac
    done <<EOF
${FW_PART:-}
EOF
}

# fw_opened_note LINE: for a block-network LINE an --allow covers (FW_OPENED), " (but SHOWN opens it)"
fw_opened_note() {
    local net allow_net shown
    net="${1#block-network }"; net="${net%% *}"
    while IFS=$'\t' read -r allow_net shown; do
        if [ -n "$allow_net" ] && [ "$allow_net" = "$net" ]; then
            printf ' (but %s opens it)' "$shown"
            return 0
        fi
    done <<EOF
${FW_OPENED:-}
EOF
}

# fw_rule_text LINE [WIDTH]: a rules-file line as the summary shows it: "ADDRESS[ port N/PROTO]",
# padded to WIDTH (default 22) characters, two spaces, then its label. With WIDTH 0, just the
# address part.
fw_rule_text() {
    awk -v w="${2:-22}" '{
        if ($1 ~ /-network$/) { what = $2; first = 3 }
        else { what = $2 " port " $3 "/" $4; first = 5 }
        if (w == 0) { print what; exit }
        label = ""
        for (i = first; i <= NF; i++) label = label (label == "" ? "" : " ") $i
        printf "%-" w "s  %s\n", what, label
    }' <<< "$1"
}

# netrule ARGS...: the firewall's address and rule parser, shared with the VM (vm/netrule.py)
netrule() { python3 -I "$REPO_DIR/vm/netrule.py" "$@"; }
