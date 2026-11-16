#!/usr/bin/env python3
"""Run by mac_disk_facts in host/mac/host-facts.sh, which describes its arguments and output.
"""

import os, stat, struct, sys
docs, build, iso_name = sys.argv[1:4]

def nearest_dir(path):
    path = os.path.abspath(path)
    while not os.path.isdir(path):
        path = os.path.dirname(path)
    return path

def free_bytes(path):
    s = os.statvfs(path)
    return s.f_bavail * s.f_frsize

docs_dir, build_dir = nearest_dir(docs), nearest_dir(build)
dev = os.stat(docs_dir).st_dev
total, disks, seen, per_vm = 0, 0, set(), []
try:
    bundles = sorted(os.listdir(docs))
except OSError:
    bundles = []
for bundle in bundles:
    data = os.path.join(docs, bundle, "Data")
    if not bundle.endswith(".utm") or not os.path.isdir(data):
        continue
    growth = 0
    try:
        names = sorted(os.listdir(data))
    except OSError:
        names = []   # unreadable, like an unreadable disk below: not counted
    for name in names:
        path = os.path.join(data, name)
        try:
            st = os.lstat(path)
            if not name.endswith(".qcow2") or not stat.S_ISREG(st.st_mode) \
                    or st.st_dev != dev or (st.st_dev, st.st_ino) in seen:
                continue
            with open(path, "rb") as f:
                head = f.read(32)
        except OSError:
            continue
        if len(head) < 32 or head[:4] != b"QFI\xfb":
            continue
        seen.add((st.st_dev, st.st_ino))
        virtual_size, = struct.unpack_from(">Q", head, 24)
        room = max(0, virtual_size - st.st_blocks * 512)
        disks += 1 if room else 0
        growth += room
    total += growth
    if growth:
        per_vm.append((bundle[:-4], growth))

iso = os.path.join(build, iso_name) if iso_name else ""
iso_cached = bool(iso) and os.path.isfile(iso) and os.stat(iso).st_dev == dev
iso_elsewhere = bool(iso) and os.path.isfile(iso) and not iso_cached
same_dev = os.stat(build_dir).st_dev == dev
print(free_bytes(docs_dir), total, disks, int(same_dev), free_bytes(build_dir),
      2 if iso_elsewhere else int(iso_cached))
for name, growth in per_vm:
    print("%s\t%d" % (" ".join(name.split()), growth))
