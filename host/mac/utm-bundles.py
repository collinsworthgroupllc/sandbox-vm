#!/usr/bin/env python3
"""Run by mac_load_bundles in host/mac/utm.sh, which describes its arguments and output.
"""

import os, plistlib, sys
docs, tag = sys.argv[1], sys.argv[2]
try:
    entries = sorted(os.listdir(docs))
except OSError:
    entries = []
for entry in entries:
    if not entry.endswith(".utm") or not os.path.isdir(os.path.join(docs, entry)):
        continue
    try:
        with open(os.path.join(docs, entry, "config.plist"), "rb") as f:
            cfg = plistlib.load(f)
        info, system = cfg.get("Information", {}), cfg.get("System", {})
        # One malformed bundle must not hide all the others.
        if not isinstance(info, dict) or not isinstance(system, dict):
            raise ValueError("not a UTM configuration")
    except Exception:
        info, system = {}, {}
    row = [entry[:-4], info.get("Name", ""), str(info.get("UUID", "")).upper(),
           system.get("CPUCount", ""), system.get("MemorySize", ""),
           "tagged" if tag in str(info.get("Notes", "")) else ""]
    # Tabs or newlines in a value would break the row; empty fields would
    # collapse when bash splits on tabs.
    print("\t".join(" ".join(str(v).split()) or "-" for v in row))
