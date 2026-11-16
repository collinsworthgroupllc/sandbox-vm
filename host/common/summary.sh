# shellcheck shell=bash
# The summary of what setup.sh will do, and the confirmation.
# Part of host/common.sh (setup.sh's code for every host), which sources it.

# What a sound card means for this host's microphone: the summary and the end of setup both say it.
# macOS asks once before UTM can use the microphone, and shows its own indicator (docs/network.md,
# "Sound and the microphone").
mic_risk() {
    local shows="The recording indicator in your panel or top bar shows when it does."
    [ "$HOST_KIND" != mac ] ||
        shows="macOS asks only once, the first time UTM uses it. After that, the orange dot in the menu bar shows when it records."
    printf '%s %s' "While the VM's window is open, code in the VM can record from this host's microphone. Nothing in the VM asks you first." "$shows"
}

# What a VPN that carries all of this host's traffic means with NAT (VPN_IF, from detect_firewall):
# the summary and the end of setup both say it. docs/firewall.md, "The VPN caveat", has the rest.
VPN_RISK="With NAT, the VM's traffic goes out through it too. So the public address setup.sh and the VM look up is the VPN's, and your router's real public address isn't blocked for sb-agent. When the VPN is off, agents in the VM can reach your router's admin page through that address, and the ports it forwards to your LAN, until the VM's next hourly lookup blocks it. To block it from the start, find it on your router's status page, or on this host with the VPN off (curl -4 https://api.ipify.org), and create the VM with --block A.B.C.D. In a VM already made, as sb-admin: sudo agent-net block A.B.C.D. More: docs/firewall.md, \"The VPN caveat\"."
vpn_warning() {
    printf 'WARNING: this host sends its internet traffic through %s, which looks like a VPN. %s' "$VPN_IF" "$VPN_RISK"
    # PPPoE from an internet provider also uses ppp interfaces, and then the address found is yours
    case "$VPN_IF" in
      ppp*) printf ' If %s is your internet provider'"'"'s PPPoE link, not a VPN, your address is blocked already.' "$VPN_IF" ;;
    esac
}

# A VM that may get IPv6 (ROUTER_V6, from detect_firewall; LAN_IPV6 when this host has IPv6): the
# router may have a public IPv6 address of its own, outside the /48 that is blocked, and nothing can
# look it up. The summary and the end of setup both say it. docs/firewall.md, "The router's IPv6
# address", has the rest.
router_v6_warning() {
    local lan
    if [ -n "$LAN_IPV6" ]; then
        lan="this host is on a LAN with IPv6, and the VM can get IPv6 too (with bridged networking, or through a Mac's shared network). sb-agent's firewall blocks your IPv6 network, $LAN_IPV6."
    else
        lan="with bridged networking, the VM gets IPv6 if your LAN has it, even though this host has no public IPv6 address. sb-agent's firewall then blocks the VM's IPv6 network."
    fi
    printf '%s' "WARNING: $lan Your router may also have a public IPv6 address of its own, outside that network. That address isn't blocked, so agents in the VM may reach your router's admin page through it. Find the router's internet (WAN) IPv6 address on its status page, and create the VM with --block ADDRESS. In a VM already made, as sb-admin: sudo agent-net block ADDRESS. More: docs/firewall.md, \"The router's IPv6 address\"."
}

# size_columns WHAT VM DEFAULT MAX: one line of the size table
size_columns() { printf '%-9s%-11s%-11s%s' "$@"; }

show_size_rows() {
    local n
    row "Size" "$(size_columns "" VM default max)"
    row "" "$(size_columns CPUs "$VM_CPUS" "$REC_CPUS" "$MAX_CPUS")"
    row "" "$(size_columns memory "$(fmt_mib "$VM_RAM_MIB")" "$(fmt_mib "$REC_RAM_MIB")" "$(fmt_gib "$MAX_RAM_MIB")")"
    row "" "$(size_columns disk "$VM_DISK_GIB GiB" "$REC_DISK_GIB GiB" "$MAX_DISK_GIB GiB")"
    row "" "This host: $CPU_USE_TEXT, $(fmt_gib "$HOST_RAM_MIB") memory."
    row "" "Memory: ${RAM_FREE_DESC%.}."
    row "" "Disk: ${DISK_FREE_DESC%.}."
    for n in ${SIZE_NOTES[@]+"${SIZE_NOTES[@]}"}; do
        row "" "$n"
    done
}

show_network_rows() {
    local where="${NETWORK_DESC:+ ($NETWORK_DESC)}"
    if [ "$NETWORK_MODE" = bridged ]; then
        row "Network" "bridged$where: joins the LAN directly, skipping this host's VPN and filtering: it reaches sites corporate blocks, but NOT corporate VPN resources."
        WARNINGS+=("WARNING: bridged networking: the VM's traffic skips this host's VPN and corporate filtering, and other machines on the LAN can reach the VM. Use the default NAT if that's not what you want.")
    else
        row "Network" "NAT$where: through this host's network, including its VPN and filtering: reaches corporate dev environments, not sites corporate blocks."
        [ -z "${VPN_IF:-}" ] || WARNINGS+=("$(vpn_warning)")
    fi
    [ -z "${ROUTER_V6:-}" ] || WARNINGS+=("$(router_v6_warning)")
    if [ -n "$DNS_SERVERS" ]; then
        row "DNS" "$DNS_SERVERS for every name, in the installer and the VM, instead of the network's DNS server (--dns)."
    fi
    if [ "$CLIPBOARD" = true ]; then
        row "Clipboard" "shared with this host. Code in the VM can read what you copy on the host and put text on your clipboard. Use --no-clipboard if you'll copy anything sensitive on the host, and check before pasting from the VM into a host terminal."
    else
        row "Clipboard" "not shared."
    fi
    if [ "$SOUND" = true ]; then
        row "Sound" "on, so you can talk to AI apps. $(mic_risk) Use --no-sound to leave sound out."
    else
        row "Sound" "off: no sound card, so no use of this host's microphone."
    fi
}

show_ssh_row() {
    local f list=""
    if [ "$SSH_KEY_NEEDED" = true ]; then
        if [ "$SSH_KEYS_SKIPPED" -gt 0 ]; then
            row "SSH" "no usable key in ~/.ssh/id_*.pub (see the warnings below), so $(tilde "$SANDBOX_KEY") (no passphrase) is created after you confirm and installed for sb-admin and sb-agent. Key logins only."
        else
            row "SSH" "no key in ~/.ssh/id_*.pub, so $(tilde "$SANDBOX_KEY") (no passphrase) is created after you confirm and installed for sb-admin and sb-agent. Key logins only."
        fi
        return 0
    fi
    for f in "${SSH_PUBKEYS[@]}"; do
        list="${list:+$list, }$(tilde "$f")"
    done
    row "SSH" "$list, installed for sb-admin and sb-agent. Key logins only."
}

show_firewall_rows() {
    local line what w=14
    # One address column for all of them, as wide as the longest address shown (up to 40: a
    # longer one just gets its two spaces)
    for line in ${FW_RULES[@]+"${FW_RULES[@]}"} ${FW_DETECTED[@]+"${FW_DETECTED[@]}"}; do
        what="$(fw_rule_text "$line" 0)"
        (( ${#what} <= w )) || w=${#what}
    done
    (( w <= 40 )) || w=40
    row "Firewall" "sb-agent (only sb-agent) can't reach these, from the first boot on; change them in the VM with agent-net:"
    for line in ${FW_RULES[@]+"${FW_RULES[@]}"}; do
        case "$line" in block-network\ *|block\ *) row "" "  $(fw_rule_text "$line" "$w")$(fw_opened_note "$line")" ;; esac
    done
    if [ ${#FW_DETECTED[@]} -gt 0 ]; then
        for line in "${FW_DETECTED[@]}"; do
            row "" "  $(fw_rule_text "$line" "$w")$(fw_opened_note "$line")"
        done
        if [ -n "${VPN_IF:-}" ]; then
            row "" "  (probably the VPN's address, not your router's: see the WARNING below)"
        fi
        row "" "  (the VM re-detects its network's public IPv4 address at boot and hourly)"
    else
        row "" "  (this network's public IPv4 address: couldn't detect it here; the VM detects it at boot and hourly)"
    fi
    if [ ${#ALLOW_RULES[@]} -gt 0 ]; then
        row "" "allowed through it:"
        for line in ${FW_RULES[@]+"${FW_RULES[@]}"}; do
            case "$line" in allow*) row "" "  $(fw_rule_text "$line" "$w")$(fw_part_note "$line")" ;; esac
        done
    fi
    if [ "$NETWORK_MODE" = nat ]; then
        row "" "With NAT, corporate resources on private addresses (e.g. reached over this host's VPN) are blocked for sb-agent too, unless you allow them with --allow."
    fi
}

show_tools_row() {
    local tool list=""
    for tool in ${TOOLS_CHOSEN[@]+"${TOOLS_CHOSEN[@]}"}; do
        list="${list:+$list, }$(tool_title "$tool")"
    done
    if [ -z "$list" ]; then
        row "Tools" "none beyond the basics (nvm + Node.js, rootless Podman); add tool sets later in the VM's /etc/sb-dev-tools.conf."
    else
        row "Tools" "$list. AI tools are for sb-agent only: sb-admin can't run the AI apps."
    fi
    [ -z "$ANDROID_CAVEAT" ] || row "Android" "$ANDROID_CAVEAT"
    if [ "${ANDROID:-false}" = true ]; then
        row "Licenses" "with --android, the install accepts Google's licenses for the Android SDK packages it installs, for you. By creating this VM, you agree to them: https://developer.android.com/studio/terms"
    fi
}

show_summary() {
    local w install="from $ISO_FILENAME"
    [ "$SWITCH_TO_XUBUNTU" = false ] || install="$install, switched to Xubuntu during the install"
    echo
    if [ "$DRY_RUN" = true ]; then
        info "Dry run: this is the VM setup.sh would create (nothing is changed):"
    else
        info "setup.sh will create this VM:"
    fi
    row "Host" "$HOST_OS_DESC"
    row "VM" "$VM_NAME$([ "$VM_HOSTNAME" = "$VM_NAME" ] || printf ' (hostname %s)' "$VM_HOSTNAME")"
    for w in ${NAME_NOTES[@]+"${NAME_NOTES[@]}"}; do
        row "" "$w"
    done
    row "System" "Xubuntu $UBUNTU_RELEASE (xubuntu-desktop) for $GUEST_ARCH, $install"
    [ "$SIGNATURE_CHECK" = true ] ||
        WARNINGS+=("WARNING: --no-signature-check: Ubuntu's signature on the ISO's checksums won't be checked, so they rest on HTTPS alone.")
    row "Accounts" "sb-admin (sudo) and sb-agent (no sudo, for AI agents), both with password changeme until their first login"
    show_size_rows
    show_network_rows
    show_ssh_row
    show_firewall_rows
    show_tools_row
    row "Time zone" "$TIMEZONE ($TIMEZONE_NOTE)"
    backend_summary
    for w in ${WARNINGS[@]+"${WARNINGS[@]}"}; do
        warn "$w"
    done
}

# Asks before creating anything; -y skips the question
confirm_create() {
    local reply
    [ "$ASSUME_YES" = false ] || return 0
    [ -t 0 ] || die "There's no terminal to ask whether to create the VM. Re-run with -y to create it without asking (or --dry-run to only check)."
    printf 'Create this VM? [y/N] '
    IFS= read -r reply || reply=""
    case "$reply" in
      [Yy]|[Yy][Ee][Ss]) ;;
      *) die "Canceled; nothing was changed." ;;
    esac
}
