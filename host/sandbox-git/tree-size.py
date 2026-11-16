#!/usr/bin/env python3
"""Usage: python3 -I tree-size.py COMMIT MAX_FILES MAX_BYTES
Counts COMMIT's files and the bytes in them by streaming git ls-tree, which takes little memory
however big the tree, and stops git as soon as either count passes its limit. A few KB of commits
can nest one folder inside itself until git lists millions of files (a git bomb), and the diff and
copy that fetch runs next would take GBs of memory on this host. Prints "FILES BYTES", as far as it
counted. Exit 0: within both limits; 1: past one; 2: git failed.
"""

import subprocess, sys

commit, max_files, max_bytes = sys.argv[1], int(sys.argv[2]), int(sys.argv[3])
git = subprocess.Popen(["git", "ls-tree", "-r", "-l", "-z", "--full-tree", commit],
                       stdout=subprocess.PIPE)
files = size = 0
over = False
rest = b""
for chunk in iter(lambda: git.stdout.read(1 << 16), b""):
    *records, rest = (rest + chunk).split(b"\0")
    for record in records:
        # MODE TYPE OBJECT SIZE<tab>PATH, with SIZE "-" for a submodule
        files += 1
        length = record.split(b"\t", 1)[0].split()[3]
        if length != b"-":
            size += int(length)
        if files > max_files or size > max_bytes:
            over = True
            break
    if over:
        git.kill()
        break
git.stdout.close()
rc = git.wait()
print(files, size)
sys.exit(1 if over else 2 if rc else 0)
