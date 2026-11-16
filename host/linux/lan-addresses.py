#!/usr/bin/env python3
"""The host's own addresses with their prefix length (192.168.1.23/24, 2001:db8::5/64), on its
physical interfaces and whatever carries the default route (a host bridge, a VPN), so the VM's
firewall can block this LAN. libvirt's, containers' and VMs' interfaces are left out.
"""

import json, os, re, subprocess
def ip_json(*args):
    out = subprocess.run(["ip", "-j"] + list(args), capture_output=True, text=True).stdout
    try:
        return json.loads(out or "[]")
    except ValueError:
        return []
default_devs = set(r.get("dev") for family in ("-4", "-6")
                   for r in ip_json(family, "route", "show", "default"))
skip = re.compile(r"^(lo$|virbr|vnet|veth|tap|macvtap|docker|lxdbr|incusbr|podman|cni|mpqemubr|br-[0-9a-f]{12}$)")
for link in ip_json("addr", "show"):
    name = link.get("ifname", "")
    if skip.match(name):
        continue
    if not (os.path.exists("/sys/class/net/%s/device" % name) or name in default_devs):
        continue
    for addr in link.get("addr_info", []):
        if addr.get("scope") == "global" and addr.get("local"):
            print("%s/%s" % (addr["local"], addr["prefixlen"]))
