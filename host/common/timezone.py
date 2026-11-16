#!/usr/bin/env python3
"""The VM gets this host's time zone, by a name Ubuntu's tzdata package has. Since Ubuntu 24.04 the
old names (US/Eastern, Asia/Calcutta, ...) are only in tzdata-legacy, which the VM doesn't
install, so the installer can't set them. The zone tables (zone1970.tab, zone.tab) list the
current names; Etc/* (UTC, GMT+5, ...) is in tzdata too.
Usage: python3 -I timezone.py LOCALTIME TIMEZONE_FILE. Prints "ZONE<TAB>HOW<TAB>HOST_NAME": HOW is "same" (the
host's zone has a current name), "renamed" (an old name: ZONE is the current zone with the same
rules), "matched" (no name could be read: ZONE has the same rules; HOST_NAME is empty), or
"unknown" (ZONE is Etc/UTC). The host's zone comes from LOCALTIME's link (Linux:
/usr/share/zoneinfo/Area/City; macOS: /var/db/timezone/zoneinfo/Area/City, itself a link into
/usr/share/zoneinfo.default or /var/db/timezone/tz/...), then from where it finally leads, then
from TIMEZONE_FILE (Debian's /etc/timezone).
"""

import os, sys
AREAS = ("Africa", "America", "Antarctica", "Arctic", "Asia", "Atlantic", "Australia", "Europe",
         "Indian", "Pacific", "Etc")
localtime, tz_file = sys.argv[1], sys.argv[2]

def split_zone(path):
    """(zone name, zoneinfo folder) of a path .../zoneinfo/NAME, posix/ and right/ trees too."""
    i = path.rfind("zoneinfo/")
    if i < 0:
        return None, None
    root, name = path[:i + 8], path[i + 9:]
    for tree in ("posix/", "right/"):
        if name.startswith(tree):
            name = name[len(tree):]
    return name, root

def plain(name):
    return bool(name) and all(part and all(c.isascii() and (c.isalnum() or c in "_+-") for c in part)
                              for part in name.split("/"))

candidates, roots = [], []
try:
    link = os.readlink(localtime)
    candidates.append(split_zone(os.path.normpath(os.path.join(os.path.dirname(localtime), link))))
except OSError:
    pass
candidates.append(split_zone(os.path.realpath(localtime)))
try:
    with open(tz_file) as f:
        candidates.append((f.readline().strip(), None))
except (OSError, UnicodeDecodeError):
    pass
names = [n for n, r in candidates if n and plain(n)]
roots = [r for n, r in candidates if r and os.path.isdir(r)]
if not roots and os.path.isdir("/usr/share/zoneinfo"):
    roots.append("/usr/share/zoneinfo")      # /etc/localtime is a copy, not a link

# The current names, from the first zone tables found, in zone1970.tab order first
current = []
for root in roots:
    for table in ("zone1970.tab", "zone.tab"):
        try:
            with open(os.path.join(root, table)) as f:
                for line in f:
                    fields = line.split("\t")
                    if not line.startswith("#") and len(fields) >= 3 and fields[2].strip() not in current:
                        current.append(fields[2].strip())
        except (OSError, UnicodeDecodeError):
            pass
    if current:
        break

def is_current(name):
    area = name.split("/")[0]
    if area not in AREAS or "/" not in name:
        return False
    return area == "Etc" or not current or name in current

for name in names:
    if is_current(name):
        print("%s\tsame\t%s" % (name, name))
        sys.exit(0)

# An old name: the current zone whose data is the same as the host zone
try:
    with open(localtime, "rb") as f:
        data = f.read()
except OSError:
    data = b""
if data and roots:
    for name in ["Etc/UTC"] + current:
        try:
            with open(os.path.join(roots[0], name), "rb") as f:
                if f.read() == data:
                    if names:
                        print("%s\trenamed\t%s" % (name, names[0]))
                    else:
                        print("%s\tmatched\t" % name)
                    sys.exit(0)
        except OSError:
            pass
print("Etc/UTC\tunknown\t%s" % (names[0] if names else ""))
