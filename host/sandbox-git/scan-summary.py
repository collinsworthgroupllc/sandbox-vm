#!/usr/bin/env python3
"""Usage: python3 -I scan-summary.py semgrep REPORT OUT_DIR [TOP UNCHANGED]
       python3 -I scan-summary.py shellcheck REPORT SCRIPTS UNCHANGED OUT_DIR
Sorts what a scanner reported into lists to show. Used by sandbox-git fetch (scan.sh) and
vulnerability-scanning.sh, which make the lists safe to show: they quote the repo.

semgrep: REPORT is semgrep's JSON report (from --json-output). Writes, in OUT_DIR:
- semgrep-changed.txt: each finding once, with its file, line, rule, message and line of code.
  semgrep reports one finding for each match, so the same line can come up several times.
- semgrep-unread.txt: each file the report has an error for, with the kinds of error: a syntax
  error, a part it couldn't parse. semgrep still reports nothing found for such a file, but none
  of its rules may have seen part of it.
- semgrep-rules-failed.txt: the files a rule failed on (it crashed, timed out or matched too
  often), under a heading that names the rules. semgrep read the file, and its other rules checked
  it. A file in semgrep-unread.txt isn't listed here too.
- semgrep-pro-only.txt: the rules that need semgrep's Pro engine, one for each line. semgrep's free
  engine can't run them, so it reports a failure for every file they could match. That isn't about
  the files, so these failures aren't in semgrep-rules-failed.txt or counted.
Prints how many entries each has: "FINDINGS UNREAD RULES_FAILED". With TOP, as fetch runs it, the
paths are shown relative to TOP, without fetch's tree/ or collision-N/ in front. And what is in the
files UNCHANGED lists (NUL-separated, relative to TOP's parent, as export.py writes it) goes to
OUT_DIR/unchanged.txt instead, and is counted apart: "FINDINGS UNREAD RULES_FAILED SAME_FINDINGS
SAME_UNREAD SAME_RULES_FAILED". A path that can't be matched counts as changed.

shellcheck: REPORT is shellcheck's report (--format=gcc), SCRIPTS the files it checked and
UNCHANGED the files that haven't changed, both NUL-separated and relative to the folder shellcheck
ran in, as export.py writes them. Writes the report's lines for changed files to
OUT_DIR/shellcheck-changed.txt, and adds the rest to OUT_DIR/unchanged.txt. Prints "CHANGED SAME":
how many lines each has. A line is put with the file whose name is the longest that starts it, so a
new file named after an unchanged one ("old.sh:1:1: x.sh") stays with the changed ones. A line no
file name starts counts as changed, and so does every line if a name has a line break in it.

Exits with an error if it can't read a report.
"""

import json, os, re, sys

# Errors in which one rule failed on a file it read. Any other kind, or one that names no rule,
# means semgrep couldn't fully read the file.
RULE_FAILURES = {"Internal matching error", "Timeout", "Out of memory", "Stack overflow", "Too many matches"}

# What follows "Internal matching error when running RULE on PATH:\n" when the rule needs the Pro
# engine (semgrep 1.182.1 to 1.188.0). It must be all of the rest. The message names the file, and
# the VM picks the names of fetch's files: this way a file's name can't make a real failure look like
# this one. If semgrep changes the wording, these failures are listed as rule failures again.
PRO_ONLY = re.compile(r" An error occurred while invoking the Semgrep engine\.[^\n]*\n\n"
                      r"[\w:()-]+ operator is only supported in the Pro engine")


def needs_pro(error, kind, rule, path):
    """Whether the error is a rule that needs semgrep's Pro engine, which the free engine can't run"""
    message, head = error.get("message"), "Internal matching error when running %s on %s:\n" % (rule, path)
    return (kind == "Internal matching error" and isinstance(message, str) and message.startswith(head)
            and PRO_ONLY.fullmatch(message[len(head):]) is not None)


def oneline(text):
    """A name or message as one line: a line break in it can't start a line of its own"""
    return str(text).replace("\r", "\\r").replace("\n", "\\n")


def write(out_dir, name, lines, mode="w"):
    # A name that isn't UTF-8 can come as a lone surrogate (\udcff), which strict UTF-8 can't write:
    # it becomes a ?
    with open(os.path.join(out_dir, name), mode, encoding="utf-8", errors="replace", newline="\n") as out:
        out.write("".join(line + "\n" for line in lines))


def read_list(path):
    with open(path, "rb") as f:
        return {name for name in f.read().split(b"\0") if name}


def semgrep(report, out_dir, top=None, unchanged=None):
    with open(report, encoding="utf-8", errors="replace") as f:
        data = json.load(f)
    errors, results = data["errors"], data.get("results") or []
    same = read_list(unchanged) if top else set()
    if top:
        base = os.path.realpath(os.path.dirname(os.path.abspath(top)))
        top_real = os.path.realpath(top)

    def place(path):
        """(where to read it, how to show it, whether it's in an unchanged file)"""
        if not top:
            return path, oneline(path), False
        full = os.path.join(top, path)            # an absolute path stays as it is
        try:
            real = os.path.realpath(full)
            shown = os.path.relpath(real, top_real)
            key = os.fsencode(os.path.relpath(real, base))
        except ValueError:                        # a name the file system can't take
            shown, key = os.path.relpath(full, top), None
        first, _, rest = shown.partition(os.sep)
        if rest and (first == "tree" or first.startswith("collision-")):
            shown = rest
        return full, oneline(shown), key in same

    # Errors: what kept a file from being read, or a rule from checking it
    unread, failed, pro, where = {}, {}, set(), {}
    for error in errors:
        path = error.get("path")
        if not isinstance(path, str) or not path:
            continue
        kind = error.get("type")
        if isinstance(kind, list):
            kind = kind[0] if kind else None
        kind, rule = str(kind or "error"), error.get("rule_id")
        where[path] = place(path)
        if isinstance(rule, str) and rule and needs_pro(error, kind, rule, path):
            pro.add(oneline(rule))
        elif isinstance(rule, str) and rule and kind in RULE_FAILURES:
            failed.setdefault(path, set()).add((oneline(rule), kind))
        else:
            unread.setdefault(path, set()).add(kind)
    for path in unread:
        failed.pop(path, None)

    def unread_lines(paths):
        return sorted("%s (%s)" % (where[p][1], ", ".join(sorted(unread[p]))) for p in paths)

    def failed_lines(paths):
        """A heading for each set of rules that failed, as "  RULE, RULE (KIND):", then its files"""
        groups = {}
        for p in paths:
            groups.setdefault(frozenset(failed[p]), []).append(where[p][1])
        headed = []
        for rules, shown in groups.items():
            kinds = {}
            for rule, kind in rules:
                kinds.setdefault(kind, []).append(rule)
            heading = "; ".join("%s (%s)" % (", ".join(sorted(r)), k) for k, r in sorted(kinds.items()))
            headed.append(("  %s:" % heading, sorted(shown)))
        return [line for heading, shown in sorted(headed) for line in [heading] + ["      " + s for s in shown]]

    # Findings: one for each file, line and rule
    found = {}
    for result in results:
        key = (result["path"], int(result["start"]["line"]), oneline(result["check_id"]))
        if key not in found:
            found[key] = result.get("extra") or {}
            where.setdefault(result["path"], place(result["path"]))

    # The line of code each finding is on, from the file semgrep read
    wanted = {}
    for path, line, _ in found:
        wanted.setdefault(path, set()).add(line)
    code = {}
    for path, lines in wanted.items():
        try:
            with open(where[path][0], "rb") as f:
                for n, text in enumerate(f, 1):
                    if n in lines:
                        code[(path, n)] = text[:300].decode("utf-8", "replace").strip()
                    if n >= max(lines):
                        break
        except OSError:
            pass

    def finding_lines(keys):
        lines = []
        for path, line, rule in sorted(keys, key=lambda k: (where[k[0]][1], k[1], k[2])):
            extra = found[(path, line, rule)]
            severity = extra.get("severity")
            lines.append("%s:%d: %s%s" % (where[path][1], line, rule, " (%s)" % oneline(severity) if severity else ""))
            message = " ".join(str(extra.get("message") or "").split())
            if message:
                lines.append("    " + (message if len(message) <= 300 else message[:300] + "..."))
            if (path, line) in code:
                lines.append("    %d| %s" % (line, oneline(code[(path, line)])))
        return lines

    def split(keys, path=lambda k: k):
        """(those in changed files, those in unchanged ones)"""
        return [k for k in keys if not where[path(k)][2]], [k for k in keys if where[path(k)][2]]

    found_new, found_same = split(found, lambda k: k[0])
    unread_new, unread_same = split(unread)
    failed_new, failed_same = split(failed)
    write(out_dir, "semgrep-changed.txt", finding_lines(found_new))
    write(out_dir, "semgrep-unread.txt", unread_lines(unread_new))
    write(out_dir, "semgrep-rules-failed.txt", failed_lines(failed_new))
    write(out_dir, "semgrep-pro-only.txt", sorted(pro))
    counts = [len(found_new), len(unread_new), len(failed_new)]
    if top:
        lines = []
        if found_same:
            lines += ["semgrep's findings in files that haven't changed:"] + finding_lines(found_same) + [""]
        if unread_same:
            lines += ["Files semgrep couldn't fully read, of those that haven't changed:"] + unread_lines(unread_same) + [""]
        if failed_same:
            lines += ["Files semgrep's rules failed on, of those that haven't changed:"] + failed_lines(failed_same) + [""]
        if lines:
            write(out_dir, "unchanged.txt", lines, "a")
        counts += [len(found_same), len(unread_same), len(failed_same)]
    print(" ".join(str(n) for n in counts))


def shellcheck(report, scripts_file, unchanged, out_dir):
    with open(report, "rb") as f:
        lines = [line for line in f.read().split(b"\n") if line.strip()]
    scripts, same = read_list(scripts_file), read_list(unchanged)
    sortable = not any(b"\n" in s or b"\r" in s for s in scripts)

    def owner(line):
        """The longest script name that starts the line, before a colon"""
        best, i = None, line.find(b":")
        while i > 0:
            if line[:i] in scripts:
                best = line[:i]
            i = line.find(b":", i + 1)
        return best

    new, old = [], []
    for line in lines:
        (old if sortable and owner(line) in same else new).append(line.decode("utf-8", "replace"))
    write(out_dir, "shellcheck-changed.txt", new)
    if old:
        write(out_dir, "unchanged.txt", ["shellcheck's findings in files that haven't changed:"] + old + [""], "a")
    print(len(new), len(old))


if len(sys.argv) in (4, 6) and sys.argv[1] == "semgrep":
    semgrep(*sys.argv[2:])
elif len(sys.argv) == 6 and sys.argv[1] == "shellcheck":
    shellcheck(*sys.argv[2:])
else:
    sys.exit(__doc__)
