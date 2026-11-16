#!/usr/bin/env python3
"""The first directory on the way to $1 that QEMU (user libvirt-qemu, group kvm) can't enter, as
"no<TAB>DIR<TAB>MODE", or "acl<TAB>DIR<TAB>MODE" when an ACL might let it in; nothing if every
existing one lets it through. Parts that don't exist yet are created 0755 by setup.sh (with umask
022 forced, so a restrictive umask can't make a new parent folder 0700).
"""

import grp, os, pwd, stat, sys
try:
    qemu = pwd.getpwnam("libvirt-qemu")
    uid, gids = qemu.pw_uid, {qemu.pw_gid}
except KeyError:
    uid, gids = None, set()
try:
    gids.add(grp.getgrnam("kvm").gr_gid)
except KeyError:
    pass
path, chain = sys.argv[1], []
while True:
    chain.append(path)
    parent = os.path.dirname(path)
    if parent == path:
        break
    path = parent
for d in reversed(chain):
    try:
        st = os.stat(d)
    except OSError:
        break
    mode = st.st_mode
    if (mode & stat.S_IXOTH or (st.st_gid in gids and mode & stat.S_IXGRP)
            or (st.st_uid == uid and mode & stat.S_IXUSR)):
        continue
    try:
        acl = "system.posix_acl_access" in os.listxattr(d)
    except OSError:
        acl = False
    print("acl" if acl else "no", d, "%04o" % stat.S_IMODE(mode), sep="\t")
    break
