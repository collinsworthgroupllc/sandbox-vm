# shellcheck shell=bash
# linux_vm_ipv4 UUID: the IPv4 address of libvirt's VM UUID, so setup.sh's Linux backend and
# sandbox-git --vm find the same one. Sourced by host/linux.sh and by sandbox-git.

# From libvirt's DHCP lease (NAT, if there's only one), then the guest agent (bridged), then the ARP
# table (only once the host has talked to the VM), taking only an address on one of the VM's own
# network cards (its MAC addresses): the agent's answer comes from inside the VM and also lists its
# loopback and container interfaces. Queries use libvirt's read-only socket, except the agent,
# which needs the read-write one. Fails if none of them has an address.
linux_vm_ipv4() {
    local uuid="$1" uri="${LINUX_URI:-qemu:///system}" macs out addr src   # sandbox-git has no LINUX_URI
    macs="$(LC_ALL=C virsh -r -c "$uri" domiflist "$uuid" 2>/dev/null |
        awk 'NR > 2 && $5 ~ /:/ { printf " %s", tolower($5) }')" || macs=""
    [ -n "$macs" ] || return 1
    for src in lease agent arp; do
        if [ "$src" = agent ]; then
            out="$(LC_ALL=C virsh -c "$uri" domifaddr "$uuid" --source agent --full 2>/dev/null)" || continue
        else
            out="$(LC_ALL=C virsh -r -c "$uri" domifaddr "$uuid" --source "$src" --full 2>/dev/null)" || continue
        fi
        # Columns: interface, MAC, protocol, address/prefix (--full repeats the first two on every
        # line). Only well-formed addresses count (the agent's answer comes from the VM), never
        # loopback or link-local ones. Each address is printed once.
        addr="$(printf '%s\n' "$out" | awk -v macs="$macs " '
            NR > 2 && $3 == "ipv4" && index(macs, " " tolower($2) " ") {
                split($4, a, "/")
                if (a[1] !~ /^[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?\.[0-9][0-9]?[0-9]?$/) next
                split(a[1], o, ".")
                if (o[1] > 255 || o[2] > 255 || o[3] > 255 || o[4] > 255) next
                if (a[1] ~ /^(127|169\.254)\./ || seen[a[1]]++) next
                print a[1]
            }')"
        # Two leases on one card are ambiguous: the installer's own lease (it asks DHCP with a
        # different client ID than the installed system) lasts an hour after the install, and
        # libvirt may list it first. The agent answers from inside the VM, so it decides.
        if [ "$src" = lease ] && [ "${addr#*$'\n'}" != "$addr" ]; then
            continue
        fi
        addr="${addr%%$'\n'*}"
        if [ -n "$addr" ]; then
            printf '%s\n' "$addr"
            return 0
        fi
    done
    return 1
}
