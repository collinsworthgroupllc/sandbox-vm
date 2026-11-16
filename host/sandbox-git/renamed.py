#!/usr/bin/env python3
"""The second gitleaks scan's file handling: every file the first scan can't read, by its name,
gets read under a number. gitleaks never reads some files, going by their names (node_modules, lock
files, images, any name with gitleaks.toml in it), and no setting changes that. export.py keeps the
ignore and scanner-settings files out of the first scan, so that none of them is obeyed. scan.sh
scans once as normal, because some of gitleaks' rules need a file's name, and again with every file
of the copy and every left-out file under a number, which no rule or setting matches.

gitleaks also skips a file by its first bytes (%PDF, a zip or gzip header). So a file with no NUL
byte in its first 8000 bytes (text, by export.py's rule) is copied with a blank line before its
first line, which no such header matches. Other files are hard linked.

  renamed.py link COPY NAMES DIR...
      Copies or hard links every file under each DIR as COPY/1, COPY/2 and so on, and writes their
      real full paths, NUL-separated, to NAMES in that order. Each path has a 1 in front for a copy
      (one line added) or a 0 for a link. Stops at anything it can't read, copy or link, a missing
      DIR included, so that a file is never left out unnoticed.

  renamed.py report NAMES FIRST SECOND
      Prints what gitleaks found in COPY (SECOND, its JSON report) and not in the first scan
      (FIRST, the same), with each file's real path and line. Prints nothing if there's no such
      finding.
      Exits with an error if it can't tell; FIRST can be missing, as some gitleaks versions write
      none for no findings.

The paths come from the VM. They're printed for clean.py to make safe for the terminal, but they
can't start a new line of the report here."""

import json, os, shutil, sys

HEADER = ("Not in the first scan. gitleaks or your settings skip some files by name, gitleaks skips "
          "some by their first bytes, and fetch keeps ignore and scanner-settings files out of that "
          "scan. See docs/vulnerability-scanning.md, How fetch runs them.")


def link(copy, names, *tops):
    def stop(error):
        raise error

    copy, number = os.fsencode(copy), 0
    os.mkdir(copy)
    with open(names, "wb") as listing:
        for top in tops:
            top = os.path.realpath(os.fsencode(top))
            if not os.path.isdir(top):
                raise FileNotFoundError("no folder %r" % top)
            for root, dirs, files in os.walk(top, onerror=stop):
                dirs.sort()
                for name in sorted(files):
                    path = os.path.join(root, name)
                    if not os.path.islink(path):
                        number += 1
                        target = os.path.join(copy, b"%d" % number)
                        with open(path, "rb") as f:
                            start = f.read(8000)
                            if b"\0" in start:
                                added = 0
                                os.link(path, target)
                            else:
                                added = 1
                                with open(target, "xb") as out:
                                    out.write(b"\n" + start)
                                    shutil.copyfileobj(f, out)
                        listing.write(b"%d" % added + path + b"\0")


def findings(report):
    with open(report, encoding="utf-8", errors="replace") as f:
        return json.load(f)


def spot(path, finding, added=0):
    """Where a finding is: the same in both scans' reports, and what sorts the output. added: the
    lines link put before the file's first line."""
    return path, finding["StartLine"] - added, finding["StartColumn"], finding["RuleID"]


def report(names, first, second):
    with open(names, "rb") as f:
        entries = f.read().decode("utf-8", "replace").split("\0")[:-1]
    seen = set()
    if os.path.exists(first):
        seen = {spot(os.path.realpath(f["File"]), f) for f in findings(first)}
    found = set()
    for f in findings(second):
        entry = entries[int(os.path.basename(f["File"])) - 1]
        found.add(spot(entry[1:], f, int(entry[0])))
    lines = [HEADER] if found - seen else []
    for path, line, _, rule in sorted(found - seen):
        path = path.replace("\n", "\\n").replace("\r", "\\r")
        lines.append("%s: %s, line %d" % (rule, path, line))
    sys.stdout.buffer.write("".join(line + "\n" for line in lines).encode("utf-8"))


if len(sys.argv) >= 5 and sys.argv[1] == "link":
    link(*sys.argv[2:])
elif len(sys.argv) == 5 and sys.argv[1] == "report":
    report(*sys.argv[2:])
else:
    sys.exit(__doc__)
