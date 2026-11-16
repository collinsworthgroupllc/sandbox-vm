#!/usr/bin/env python3
"""The host's bridges and wired interfaces, from ip -j -d link (one parse, no root):
  link<TAB>NAME<TAB>KIND           every interface (KIND "-" for a plain NIC, "wifi" for Wi-Fi)
  bridge<TAB>NAME<TAB>ok<TAB>PORT  a bridge the VM can join (PORT: its wired uplink)
  bridge<TAB>NAME<TAB>skip<TAB>WHY a bridge it can't join
  wired<TAB>NAME<TAB>STATE         an Ethernet NIC that isn't in a bridge yet
A usable bridge has a wired port: Ethernet, a bond or a VLAN. libvirt's and containers' bridges
are private networks of their own, and Wi-Fi can't be a bridge port (the access point accepts
only the host's own MAC address).
"""

import json, os, re, subprocess
links = json.loads(subprocess.run(["ip", "-j", "-d", "link", "show"], capture_output=True,
                                  text=True, check=True).stdout or "[]")
private = re.compile(r"^(virbr|docker|lxdbr|incusbr|podman|cni|mpqemubr|br-[0-9a-f]{12}$)")
def sysfs(name, entry):
    return os.path.exists("/sys/class/net/%s/%s" % (name, entry))
def wireless(name):
    return sysfs(name, "wireless") or sysfs(name, "phy80211")
def kind(link):
    return link.get("linkinfo", {}).get("info_kind") or "-"
for link in links:
    name = link["ifname"]
    print("link", name, "wifi" if wireless(name) else kind(link), sep="\t")
    if kind(link) == "bridge":
        if private.match(name):
            print("bridge", name, "skip", "it is a private network of libvirt or containers", sep="\t")
            continue
        uplink, ports = None, []
        for port in links:
            if port.get("master") != name:
                continue
            ports.append(port["ifname"])
            if kind(port) in ("tun", "veth", "vxlan", "geneve", "dummy") or wireless(port["ifname"]):
                continue
            if sysfs(port["ifname"], "device") or kind(port) in ("bond", "vlan", "team"):
                uplink = port["ifname"]
                break
        if uplink:
            print("bridge", name, "ok", uplink, sep="\t")
        elif ports:
            print("bridge", name, "skip", "it has no wired port (only " + ", ".join(ports) + ")", sep="\t")
        else:
            print("bridge", name, "skip", "it has no ports", sep="\t")
    elif sysfs(name, "device") and not wireless(name) and not link.get("master"):
        print("wired", name, link.get("operstate", "-"), sep="\t")
