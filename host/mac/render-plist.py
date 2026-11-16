#!/usr/bin/env python3
"""Run by mac_render_plist in host/mac/create.sh, which describes its arguments and output.
"""

import argparse, plistlib, random, sys

parser = argparse.ArgumentParser()
for option in ("template", "dest", "name", "uuid", "disk-id", "iso-id", "seed-id", "ram-mib", "cpus",
               "arch", "target", "net-mode", "clipboard", "sound", "notes"):
    parser.add_argument("--" + option, required=True)
parser.add_argument("--bridge", default="")
args = parser.parse_args()
(template, dest, vm_name, vm_uuid, disk_id, iso_id, seed_id, ram_mib, cpus, guest_arch, utm_target,
 net_mode, bridge_if, clipboard, sound, notes) = (
    args.template, args.dest, args.name, args.uuid, args.disk_id, args.iso_id, args.seed_id,
    args.ram_mib, args.cpus, args.arch, args.target, args.net_mode, args.bridge, args.clipboard,
    args.sound, args.notes)

with open(template, "rb") as f:
    cfg = plistlib.load(f)

# Identity, resources. The notes tag the VM as made by setup.sh (--remove
# checks it); UTM shows them when the VM is selected.
cfg["Information"]["Name"] = vm_name
cfg["Information"]["UUID"] = vm_uuid
cfg["Information"]["Notes"] = notes
cfg["System"]["MemorySize"] = int(ram_mib)
cfg["System"]["CPUCount"] = int(cpus)

# Architecture / machine target of this Mac. UTM picks the matching UEFI
# firmware (AAVMF for aarch64, OVMF for x86_64) from these two keys.
cfg["System"]["Architecture"] = guest_arch
cfg["System"]["Target"] = utm_target

# Network: "Shared" (NAT) or "Bridged", a random locally administered unicast
# MAC, and the interface to bridge onto (none = UTM's automatic choice).
mac = "{:02X}:{:02X}:{:02X}:{:02X}:{:02X}:{:02X}".format(
    0x52 | (random.getrandbits(8) & 0xfe),
    *[random.getrandbits(8) for _ in range(5)])
if not cfg.get("Network"):
    sys.exit("host/mac/template.plist has no Network entry")
for n in cfg["Network"]:
    n["Mode"] = net_mode
    n["MacAddress"] = mac
    n.pop("BridgeInterface", None)
    if net_mode == "Bridged" and bridge_if:
        n["BridgeInterface"] = bridge_if

# Clipboard sharing in UTM's viewer, both directions. The other two Sharing
# keys stay: UTM requires all three.
cfg["Sharing"]["ClipboardSharing"] = clipboard == "true"

# Sound: the template's sound card, or none with --no-sound. With a card, macOS asks before UTM
# can use the microphone.
if sound != "true":
    cfg["Sound"] = []

# Drives: qcow2 disk + installer ISO CD + cidata seed CD.
cfg["Drive"] = [
    {"Identifier": disk_id, "ImageName": "disk.qcow2", "ImageType": "Disk",
     "Interface": "VirtIO", "InterfaceVersion": 1, "ReadOnly": False},
    {"Identifier": iso_id, "ImageName": "ubuntu.iso", "ImageType": "CD",
     "Interface": "USB", "InterfaceVersion": 1, "ReadOnly": True},
    {"Identifier": seed_id, "ImageName": "seed.iso", "ImageType": "CD",
     "Interface": "USB", "InterfaceVersion": 1, "ReadOnly": True},
]

# No QEMU AdditionalArguments: the ISO boots through UTM's normal UEFI path,
# like a VM made in UTM's wizard (custom arguments trigger a warning dialog).
cfg["QEMU"]["AdditionalArguments"] = []

with open(dest, "wb") as f:
    plistlib.dump(cfg, f)
net = cfg["Network"][0]
print("    config.plist: %s, UUID %s" % (vm_name, vm_uuid))
print("      machine:    %s / %s, %d CPUs, %d MiB memory" % (
    guest_arch, utm_target, cfg["System"]["CPUCount"], cfg["System"]["MemorySize"]))
print("      network:    %s%s, MAC %s" % (
    net["Mode"], " on " + net["BridgeInterface"] if "BridgeInterface" in net else "", mac))
print("      clipboard:  %s" % ("shared" if cfg["Sharing"]["ClipboardSharing"] else "not shared"))
print("      sound:      %s" % ("on" if cfg.get("Sound") else "off"))
print("      drives:     " + ", ".join("%s %s %s" % (d["Interface"], d["ImageType"], d["ImageName"])
                                       for d in cfg["Drive"]))
