#!/usr/bin/env python3
"""Run by mac_make_disk in host/mac/create.sh, which describes its arguments and output.
"""

import struct, sys
src, dest, size_gb = sys.argv[1], sys.argv[2], int(sys.argv[3])
with open(src, "rb") as f:
    img = f.read()
magic, version = struct.unpack_from(">4sI", img, 0)
cluster_bits, = struct.unpack_from(">I", img, 20)
old_l1_size, l1_offset = struct.unpack_from(">IQ", img, 36)
backing_file_offset, = struct.unpack_from(">Q", img, 8)
crypt_method, = struct.unpack_from(">I", img, 32)
nb_snapshots, = struct.unpack_from(">I", img, 60)
incompatible_features, = struct.unpack_from(">Q", img, 72)
# Anything but a plain image (e.g. extended L2 entries, which halve what an L1
# entry maps) would make the size arithmetic below wrong.
if (magic, version) != (b"QFI\xfb", 3) or backing_file_offset or crypt_method \
        or nb_snapshots or incompatible_features \
        or len(img) != l1_offset + 8 * old_l1_size or any(img[l1_offset:]):
    sys.exit("host/mac/empty-disk.qcow2 isn't a plain, empty qcow2 v3 image ending in its L1 table")
size = size_gb << 30
l1_size = -(-size // (1 << (2 * cluster_bits - 3)))  # bytes one L1 entry maps
if 8 * l1_size > 1 << cluster_bits:
    sys.exit("%d GiB needs more than one L1 cluster" % size_gb)
img = bytearray(img[:l1_offset] + bytes(8 * l1_size))
struct.pack_into(">Q", img, 24, size)
struct.pack_into(">I", img, 36, l1_size)
with open(dest, "wb") as f:
    f.write(img)
