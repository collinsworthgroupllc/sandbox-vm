#!/bin/bash
# With NAT and a VPN that carries all of this host's traffic, the public IPv4 address setup.sh and
# the VM find is the VPN's, so the router's real one isn't blocked: setup.sh warns before the
# confirm and again after create, and --block (BLOCK= in a config file) puts the router's address
# into the VM's first rules. On a LAN with IPv6, bridged networking and a Mac's NAT (which gives
# the VM IPv6) warn about the router's own IPv6 address, in the summary and after create; Linux NAT
# doesn't. Each backend finds the interface of the route to the internet: stand-ins
# for "ip route get" (Linux) and "route -n get" (Mac) give a VPN's interface, the two half routes
# some VPNs use, and no VPN. Bridged never warns. The next steps after create also show each
# setup.sh command ready to paste.
#
# Nothing here creates a VM or changes the host. It loads setup.sh's libraries, which only define
# functions, without calling main. No route is looked up: ip and route are shell functions here.

# The libraries, which ShellCheck doesn't follow here, read these variables and call these stand-ins
# shellcheck disable=SC2034,SC2329

# shellcheck source=tests/lib.sh
. "$(dirname -- "${BASH_SOURCE[0]}")/lib.sh"

# shellcheck source=/dev/null
. "$REPO_DIR/host/common.sh"
SETUP_CMD=./setup.sh
HOST_KIND=linux
die() { echo "die: $*"; exit 3; }

# --- Linux: the interface of "ip route get 1.1.1.1" ---
# linux_if OUTPUT: what the Linux backend finds when ip prints OUTPUT; "none" if it fails
linux_if() {
    (
        # shellcheck source=/dev/null
        . "$REPO_DIR/host/linux/network.sh"
        ROUTE_OUT="$1"
        ip() {
            [ "$*" = "route get 1.1.1.1" ] || { echo "ip called with: $*" >&2; return 2; }
            [ -n "$ROUTE_OUT" ] || { echo "RTNETLINK answers: Network is unreachable" >&2; return 2; }
            printf '%s\n    cache \n' "$ROUTE_OUT"
        }
        backend_internet_interface || echo none
    )
}
got="$(linux_if '1.1.1.1 via 192.168.1.1 dev wlp2s0 src 192.168.1.23 uid 1000 ')"
[ "$got" = wlp2s0 ] || bad "Linux, no VPN: got '$got', wanted wlp2s0"
# wg-quick: policy routing into its own table
got="$(linux_if '1.1.1.1 dev wg0 table 51820 src 10.2.0.2 uid 1000 ')"
[ "$got" = wg0 ] || bad "Linux, WireGuard: got '$got', wanted wg0"
# OpenVPN's two half routes, 0.0.0.0/1 and 128.0.0.0/1: the kernel answers with the one that matches
got="$(linux_if '1.1.1.1 via 10.8.0.1 dev tun0 src 10.8.0.6 uid 1000 ')"
[ "$got" = tun0 ] || bad "Linux, OpenVPN's half routes: got '$got', wanted tun0"
got="$(linux_if '')"
[ "$got" = none ] || bad "Linux, no route: got '$got', wanted a failure"

# --- Mac: the interface of "route -n get 1.1.1.1" ---
mac_if() {
    (
        # shellcheck source=/dev/null
        . "$REPO_DIR/host/mac/network.sh"
        ROUTE_OUT="$1"
        route() {
            [ "$*" = "-n get 1.1.1.1" ] || { echo "route called with: $*" >&2; return 2; }
            [ -n "$ROUTE_OUT" ] || { echo "route: writing to routing socket: not in table" >&2; return 1; }
            printf '%s\n' "$ROUTE_OUT"
        }
        backend_internet_interface || echo none
    )
}
got="$(mac_if '   route to: 1.1.1.1
destination: default
       mask: default
    gateway: 192.168.1.1
  interface: en0
      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING,GLOBAL>')"
[ "$got" = en0 ] || bad "Mac, no VPN: got '$got', wanted en0"
got="$(mac_if '   route to: 1.1.1.1
destination: 0.0.0.0
       mask: 128.0.0.0
    gateway: 10.10.0.1
  interface: utun4
      flags: <UP,GATEWAY,DONE,STATIC,PRCLONING>')"
[ "$got" = utun4 ] || bad "Mac, a VPN's half routes: got '$got', wanted utun4"
got="$(mac_if '')"
[ "$got" = none ] || bad "Mac, no route: got '$got', wanted a failure"

# --- Which interfaces are a VPN's ---
for name in utun4 ipsec0 ppp0 tun0 tap0 wg0 wg0-mullvad cscotun0 gpd0 tailscale0 nordlynx nordtun \
        proton0 CloudflareWARP; do
    vpn_interface "$name" || bad "$name isn't taken for a VPN"
done
# On Linux, a tun device or WireGuard is a VPN's whatever its name, as ip -d link shows them
ip() {
    case "$*" in
      "-d -o link show dev corpvpn") echo '9: corpvpn: <POINTOPOINT,UP> mtu 1500 qdisc fq state UNKNOWN \    link/none  promiscuity 0 \    tun type tun pi off vnet_hdr off persist off' ;;
      "-d -o link show dev mesh0") echo '7: mesh0: <POINTOPOINT,NOARP,UP> mtu 1420 qdisc noqueue state UNKNOWN \    link/none  promiscuity 0 \    wireguard' ;;
      "-d -o link show dev office") echo '11: office: <POINTOPOINT,NOARP,UP,LOWER_UP> mtu 1500 qdisc noqueue state UNKNOWN \    link/none  promiscuity 0 \    ovpn role client' ;;
      "-d -o link show dev corp1") echo '8: corp1@NONE: <NOARP,UP,LOWER_UP> mtu 1400 qdisc noqueue state UNKNOWN \    link/none  promiscuity 0 \    xfrm if_id 0x2a' ;;
      "-d -o link show dev site0") echo '10: site0@NONE: <POINTOPOINT,NOARP,UP> mtu 1480 qdisc noqueue state UNKNOWN \    link/ipip 192.0.2.1 peer 198.51.100.1 promiscuity 0 \    vti remote 198.51.100.1 local 192.0.2.1 ikey 0.0.0.0 okey 0.0.0.0' ;;
      "-d -o link show dev wlp2s0") echo '3: wlp2s0: <BROADCAST,MULTICAST,UP> mtu 1500 qdisc noqueue state UP \    link/ether 00:11:22:33:44:55 brd ff:ff:ff:ff:ff:ff promiscuity 0' ;;
    esac
}
# OpenVPN with kernel offload (office), and route-based IPsec: an XFRM interface (corp1) or a VTI (site0)
for name in corpvpn mesh0 office corp1 site0; do
    HOST_KIND=linux vpn_interface "$name" || bad "Linux: $name, a VPN by its kind, isn't taken for one"
    HOST_KIND=mac vpn_interface "$name" && bad "Mac: $name was taken for a VPN by a Linux check"
done
HOST_KIND=linux vpn_interface wlp2s0 && bad "Linux: wlp2s0 is taken for a VPN"
unset -f ip
for name in en0 en7 wlp2s0 eth0 enp1s0 br0 bridge100 lo0 ""; do
    vpn_interface "$name" && bad "'$name' is taken for a VPN"
done

# --- The warning, from detect_firewall to the summary and the next steps ---
LAN_ADDRS=""
backend_lan_addresses() { [ -z "$LAN_ADDRS" ] || printf '%s\n' "$LAN_ADDRS"; }
detect_public_ipv4() { echo 198.51.100.7; }
# firewall_with MODE INTERFACE [ARGS...]: runs detect_firewall and the summary's rows after parsing
# ARGS, with this host's internet route on INTERFACE; prints the rows, then the WARNINGS
firewall_with() {
    local mode="$1"
    INTERNET_IF="$2"
    shift 2
    (
        backend_internet_interface() { [ -n "$INTERNET_IF" ] && echo "$INTERNET_IF"; }
        parse_command_line "$@" || exit 3
        NETWORK_MODE="$mode" NETWORK_DESC="" WARNINGS=()
        detect_firewall
        show_network_rows
        show_firewall_rows
        printf 'WARNINGS:\n'
        printf '%s\n' ${WARNINGS[@]+"${WARNINGS[@]}"}
        printf 'VPN_IF=%s\n' "$VPN_IF"
    )
}
out="$(firewall_with nat wg0 2>&1)"
case "$out" in
    *"WARNING: this host sends its internet traffic through wg0, which looks like a VPN. $VPN_RISK"*) ;;
    *) bad "NAT on a VPN: no warning: $out" ;;
esac
case "$out" in *"probably the VPN's address"*) ;; *) bad "NAT on a VPN: the firewall rows don't say the address is probably the VPN's: $out" ;; esac
case "$VPN_RISK" in *"--block A.B.C.D"*"sudo agent-net block A.B.C.D"*"The VPN caveat"*) ;; *) bad "the warning doesn't give both fixes and the doc: $VPN_RISK" ;; esac
case "$out" in *"PPPoE"*) bad "NAT on wg0: the warning mentions PPPoE: $out" ;; esac
out="$(firewall_with nat ppp0 2>&1)"
case "$out" in *"looks like a VPN"*"If ppp0 is your internet provider's PPPoE link"*) ;; *) bad "NAT on ppp0: the warning doesn't mention PPPoE: $out" ;; esac
out="$(firewall_with nat wlp2s0 2>&1)"
case "$out" in *"looks like a VPN"*|*"probably the VPN's"*) bad "NAT without a VPN warns: $out" ;; esac
out="$(firewall_with nat "" 2>&1)"
case "$out" in *"looks like a VPN"*) bad "NAT with no route warns: $out" ;; esac
out="$(firewall_with bridged utun4 2>&1)"
case "$out" in *"looks like a VPN"*|*"probably the VPN's"*) bad "bridged warns about the host's VPN: $out" ;; esac
case "$out" in *"VPN_IF="$'\n'*|*"VPN_IF=") ;; *) bad "bridged sets VPN_IF: $out" ;; esac

# On a LAN with IPv6, the router's own IPv6 address isn't blocked: bridged networking and a Mac's
# NAT warn. So does bridged when this host has no IPv6, as the VM may still get it. Linux NAT, or a
# Mac without IPv6, says nothing.
LAN_ADDRS="192.168.1.23/24
2a01:4f8:1:2::5/64"
V6_WARNING="WARNING: this host is on a LAN with IPv6, and the VM can get IPv6 too (with bridged networking, or through a Mac's shared network). sb-agent's firewall blocks your IPv6 network, 2a01:4f8:1::/48."
out="$(firewall_with bridged wlp2s0 2>&1)"
case "$out" in *"$V6_WARNING"*"--block ADDRESS"*"sudo agent-net block ADDRESS"*"The router's IPv6 address"*) ;; *) bad "bridged with IPv6: no warning about the router's IPv6 address: $out" ;; esac
out="$(HOST_KIND=mac firewall_with nat en0 2>&1)"
case "$out" in *"$V6_WARNING"*) ;; *) bad "a Mac's NAT with IPv6: no warning about the router's IPv6 address: $out" ;; esac
out="$(firewall_with nat wlp2s0 2>&1)"
case "$out" in *"LAN with IPv6"*) bad "Linux NAT warns about the router's IPv6 address: $out" ;; esac
LAN_ADDRS="192.168.1.23/24"
out="$(firewall_with bridged wlp2s0 2>&1)"
case "$out" in *"the VM gets IPv6 if your LAN has it, even though this host has no public IPv6 address"*"--block ADDRESS"*) ;; *) bad "bridged with IPv6 off on this host: no warning about the router's IPv6 address: $out" ;; esac
out="$(HOST_KIND=mac firewall_with nat en0 2>&1)"
case "$out" in *"router's IPv6"*) bad "a Mac without IPv6 warns about the router's IPv6 address: $out" ;; esac
LAN_ADDRS=""

# After create, the warning comes again
backend_next_steps() { :; }
backend_last_steps() { echo LAST-STEPS; }
out="$(
    OPT_NAME="" SETUP_ARGS=() VM_NAME=test TOOLS_CHOSEN=() SSH_PUBKEYS=(~/.ssh/id_ed25519.pub)
    VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF=utun4
    next_steps 2>&1
)"
case "$out" in
    *"WARNING: this host sends its internet traffic through utun4, which looks like a VPN. $VPN_RISK"*) ;;
    *) bad "the next steps don't repeat the VPN warning: $out" ;;
esac
out="$(
    OPT_NAME="" SETUP_ARGS=() VM_NAME=test TOOLS_CHOSEN=() SSH_PUBKEYS=(~/.ssh/id_ed25519.pub)
    VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF=""
    next_steps 2>&1
)"
case "$out" in *"looks like a VPN"*) bad "the next steps warn about a VPN with none: $out" ;; esac
out="$(
    OPT_NAME="" SETUP_ARGS=() VM_NAME=test TOOLS_CHOSEN=() SSH_PUBKEYS=(~/.ssh/id_ed25519.pub)
    VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF="" ROUTER_V6=true LAN_IPV6=2a01:4f8:1::/48
    next_steps 2>&1
)"
case "$out" in *"$V6_WARNING"*) ;; *) bad "the next steps don't repeat the router's IPv6 warning: $out" ;; esac
out="$(
    OPT_NAME="" SETUP_ARGS=() VM_NAME=test TOOLS_CHOSEN=() SSH_PUBKEYS=(~/.ssh/id_ed25519.pub)
    VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF="" ROUTER_V6="" LAN_IPV6=2a01:4f8:1::/48
    next_steps 2>&1
)"
case "$out" in *"LAN with IPv6"*) bad "the next steps warn about the router's IPv6 address without ROUTER_V6: $out" ;; esac
# Each setup.sh command in the next steps can be pasted in another terminal: setup.sh by its full
# path, even when it was run as ./setup.sh, quoted when that path has a space, and --config and
# --storage as full paths. REPO_DIR changes only in this subshell.
# shellcheck disable=SC2030
out="$(
    cd "$T" || exit 3
    OPT_NAME="" SETUP_ARGS=(--config my.conf --storage=vms) VM_NAME=test TOOLS_CHOSEN=()
    SSH_PUBKEYS=(~/.ssh/id_ed25519.pub) VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF=""
    SETUP_CMD=./setup.sh REPO_DIR="$HOME/my vms"
    next_steps 2>&1
)"
for cmd in "--verify test" "--remove test" "-n test"; do
    case "$out" in *"~/'my vms/setup.sh' $cmd"*) ;; *) bad "the next steps don't give setup.sh's full path, quoted, before $cmd: $out" ;; esac
done
case "$out" in *"./setup.sh"*) bad "the next steps give setup.sh's relative path: $out" ;; esac
# Step 4's ssh names the key when none has a name plain ssh tries (id_ed25519, id_rsa, ...): by its
# private key, or by its .pub when there's none (a key in ssh-agent only), quoted when it must be.
# In a home folder made here, so this machine's own keys don't count.
steps_with_keys() {
    local k
    HOME="$T/home"
    OPT_NAME="" SETUP_ARGS=() VM_NAME=test TOOLS_CHOSEN=() SSH_PUBKEYS=()
    for k in "$@"; do SSH_PUBKEYS+=("$HOME/.ssh/$k"); done
    VM_START_PROBLEM="" CLIPBOARD=false SOUND=false VPN_IF=""
    next_steps 2>&1
}
mkdir -p "$T/home/.ssh"
case "$(steps_with_keys id_ed25519_work.pub)" in *"ssh -i ~/.ssh/id_ed25519_work.pub sb-agent@"*) ;; *) bad "step 4 doesn't name a key in ssh-agent only by its .pub" ;; esac
: >"$T/home/.ssh/id_ed25519_work"
case "$(steps_with_keys id_ed25519_work.pub)" in *"ssh -i ~/.ssh/id_ed25519_work sb-agent@"*) ;; *) bad "step 4 doesn't name a key with another name by its private key" ;; esac
case "$(steps_with_keys id_ed25519_work.pub id_rsa.pub)" in *"ssh sb-agent@"*) ;; *) bad "step 4 names a key though plain ssh tries id_rsa" ;; esac
: >"$T/home/.ssh/id my key"
keys_out="$(steps_with_keys "id my key.pub")"
case "$keys_out" in *"ssh -i ~/'.ssh/id my key' sb-agent@"*) ;; *) bad "step 4 doesn't quote a key name with a space: $(grep 'SSH (keys only)' <<<"$keys_out")" ;; esac
case "$out" in *" --config $(shown_path "$T/my.conf") --storage=$(shown_path "$T/vms")"*) ;; *) bad "the recreate command doesn't give --config and --storage as full paths: $out" ;; esac
# The --verify command comes last, alone on its own line, after the backend's last steps and the
# warnings
last="$(printf '%s\n' "$out" | sed '/^$/d' | tail -3)"
want="LAST-STEPS
[★] Check the VM once both accounts' first logins have finished (steps 1 and 2). In any terminal on this host:
        ~/'my vms/setup.sh' --verify test"
[ "$last" = "$want" ] || bad "the next steps don't end with the --verify command on its own line: $last"
# A --config=FILE in the home folder comes out as --config=~/..., which no shell expands after the =:
# setup.sh expands it itself, so the pasted command finds the file
cmd="$(
    # shellcheck disable=SC2030  # only for this command
    OPT_NAME=x SETUP_ARGS=(--config="$HOME/my vms/my.conf") VM_NAME=x REPO_DIR="$HOME/my code/sandbox-vm"
    recreate_cmd
)"
case "$cmd" in *" --config=~/'my vms/my.conf'") ;; *) bad "the recreate command's --config= isn't ~/ and quoted: $cmd" ;; esac
# The shell splits the whole command, so a setup.sh path with a space doesn't matter, and its
# first word, setup.sh, goes
got="$(
    eval "set -- $cmd"
    shift
    parse_args "$@" 2>&1 || exit 3
    printf '%s' "$OPT_CONFIG"
)"
[ "$got" = "$HOME/my vms/my.conf" ] || bad "setup.sh doesn't read the pasted --config=~/...: got '$got'"

# --- --block reaches the VM's rules file ---
# rules_with ARGS...: the FW_RULE lines the seed gets after parsing ARGS
rules_with() {
    (
        backend_internet_interface() { echo en0; }
        parse_command_line "$@" || exit 3
        WARNINGS=()
        detect_firewall
        VM_NAME=test VM_HOSTNAME=test GUEST_ARCH=x86_64 UBUNTU_RELEASE=26.04 SOURCE_ID=x
        SWITCH_TO_XUBUNTU=false TIMEZONE=Etc/UTC VM_CPUS=2 VM_RAM_MIB=4096 VM_DISK_GIB=25
        SSH_PUBKEYS=()
        write_seed_settings "$T/settings" || exit 3
        sed -n 's/^FW_RULE=//p' "$T/settings"
    )
}
rules="$(rules_with --block 203.0.113.7 --block 192.168.1.1:443/udp 2>&1)"
grep -qx 'block-network 203.0.113.7 setup --block' <<<"$rules" || bad "--block of an address isn't in the seed's rules: $rules"
grep -qx 'block 192.168.1.1 443 udp setup --block' <<<"$rules" || bad "--block of a port isn't in the seed's rules: $rules"
printf 'BLOCK=198.51.100.0/24\n' >"$T/block.conf"
rules="$(rules_with --config "$T/block.conf" --block 203.0.113.7 2>&1)"
grep -qx 'block-network 198.51.100.0/24 setup --block' <<<"$rules" || bad "BLOCK= in a config file isn't in the seed's rules: $rules"
grep -qx 'block-network 203.0.113.7 setup --block' <<<"$rules" || bad "--block doesn't add to the config file's BLOCK lines: $rules"
# The VM's own parser loads them, as render-seed.py checks every seed's rules file
printf '%s\n' "$rules" | grep -v '^#' >"$T/rules"
# shellcheck disable=SC2031
python3 -I - "$REPO_DIR" "$T/rules" <<'EOF' || bad "the VM's parser doesn't load the rules --block gives"
import importlib.util, os, sys
sys.dont_write_bytecode = True
repo, path = sys.argv[1], sys.argv[2]
spec = importlib.util.spec_from_file_location("render_seed", os.path.join(repo, "host/common/render-seed.py"))
seed = importlib.util.module_from_spec(spec)
spec.loader.exec_module(seed)
lines = open(path).read().split("\n")[:-1]
seed.check_rules_files(os.path.join(repo, "vm"),
                       {"sb-agent-net.conf": seed.AGENT_NET_HEADER + seed.firewall_lines(lines, "FW_RULE")})
EOF
out="$(rules_with --block 10.20.1.5 --allow 10.20.1.5 2>&1)"
case "$out" in *"die: --block 10.20.1.5: an --allow (or ALLOW) names the same rule"*) ;; *) bad "--block and --allow of the same rule weren't refused: $out" ;; esac
out="$(rules_with --block example.com 2>&1)"
case "$out" in *"die: --block example.com: "*) ;; *) bad "a --block that isn't a rule wasn't refused: $out" ;; esac
for net in 0.0.0.0/0 ::/0; do
    out="$(rules_with --allow "$net" 2>&1)"
    case "$out" in *"die: --allow $net: "*) ;; *) bad "an --allow of every address ($net) wasn't refused: $out" ;; esac
done

[ "$FAILED" -eq 0 ] && echo "VPN warning and --block: ok"
exit "$FAILED"
