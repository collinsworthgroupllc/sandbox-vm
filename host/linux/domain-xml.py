#!/usr/bin/env python3
"""A VM's definition as lines "desc DESCRIPTION", "disk TYPE DEVICE TARGET PATH", "log PATH",
"nvram PATH" and "tpm emulator" (tab-separated, "-" for an empty field).
"""

import sys
import xml.etree.ElementTree as ET
root = ET.fromstring(sys.stdin.read())
def out(*fields):
    print("\t".join((f or "-").replace("\t", " ").replace("\n", " ") for f in fields))
out("desc", root.findtext("description") or "")
for disk in root.findall("./devices/disk"):
    src, tgt = disk.find("source"), disk.find("target")
    path = (src.get("file") or src.get("dev") or "") if src is not None else ""
    out("disk", disk.get("type"), disk.get("device"), tgt.get("dev") if tgt is not None else "", path)
for kind in ("serial", "console"):
    for dev in root.findall("./devices/" + kind):
        src = dev.find("source")
        if dev.get("type") == "file" and src is not None:
            out("log", src.get("path"))
        log = dev.find("log")
        if log is not None:
            out("log", log.get("file"))
nvram = root.find("./os/nvram")
if nvram is not None:
    src = nvram.find("source")
    out("nvram", (nvram.text or "").strip() or (src.get("file") if src is not None else "") or "yes")
for tpm in root.findall("./devices/tpm"):
    backend = tpm.find("backend")
    if backend is not None and backend.get("type") == "emulator":
        out("tpm", "emulator")
