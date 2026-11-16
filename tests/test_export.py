#!/usr/bin/env python3
"""Tests host/sandbox-git/export.py, which copies an agent's commit out for scanning, on the host.
Its input is written by the agent, so these build the commits a compromised VM could send, as raw git
objects: git's own tools refuse to make most of them. Everything happens in a throwaway repo and temp
folder, and a folder beside the export must stay empty, whatever the commit asks for."""

import ast, os, re, resource, signal, stat, subprocess, sys, tempfile, unittest

from invisible_samples import BESIDE, FLAGGED_IN_FILES, NOT_FLAGGED

EXPORT = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "sandbox-git", "export.py")
FILE, EXECUTABLE, LINK, FOLDER, SUBMODULE = b"100644", b"100755", b"120000", b"40000", b"160000"
ENV = dict(os.environ, GIT_CONFIG_GLOBAL=os.devnull, GIT_CONFIG_NOSYSTEM="1",
           GIT_AUTHOR_NAME="t", GIT_AUTHOR_EMAIL="t@example.invalid",
           GIT_COMMITTER_NAME="t", GIT_COMMITTER_EMAIL="t@example.invalid")


# export.py's ignore and scanner-settings names, read from export.py itself so that a name added
# there is tested here too
with open(EXPORT, encoding="utf-8") as _f:
    LEFT_OUT = {name.encode() for name in next(
        ast.literal_eval(node.value) for node in ast.walk(ast.parse(_f.read()))
        if isinstance(node, ast.Assign) and getattr(node.targets[0], "id", "") == "LEFT_OUT")}
# Names a Mac or Windows disk opens as one of them: a long s, a Kelvin sign, a dotless i
LOOKALIKES = [name.encode() for name in (".\u017femgrepignore", ".gitlea\u212as.toml", ".g\u0131tignore",
                                         "osv-\u017fcanner.toml", "\u017fhellcheckrc", "OSV-SCANNER.TOML")]


def listed_under(report, heading):
    """The lines a review lists under the heading that starts with these words."""
    lines, inside = [], False
    for line in report.splitlines():
        if not line.startswith("      "):
            inside = line.startswith("  " + heading)
        elif inside:
            lines.append(line.strip())
    return lines


class Result:
    def __init__(self, status, out, files, left_out, report, scripts, unchanged=b""):
        self.status, self.files, self.report = status, files, report
        self.left_out = left_out
        self.scripts = [s for s in scripts.split(b"\0") if s]
        self.unchanged = sorted(s for s in unchanged.split(b"\0") if s)
        self.counts = [int(n) for n in out.split()] if out.strip() else []


class ExportTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.top = os.path.realpath(temp.name)
        self.repo = os.path.join(self.top, "repo")
        self.outside = os.path.join(self.top, "outside")
        os.mkdir(self.repo)
        os.mkdir(self.outside)
        self.git("init", "-q")
        self.base = self.commit([])

    def git(self, *args, stdin=None):
        return subprocess.run(["git"] + list(args), cwd=self.repo, env=ENV, input=stdin, check=True,
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE).stdout

    def blob(self, data):
        return self.git("hash-object", "-w", "--stdin", stdin=data).strip().decode()

    def tree(self, entries):
        """A tree object with exactly these (mode, name, oid) entries, whatever they are."""
        raw = b"".join(mode + b" " + name + b"\0" + bytes.fromhex(oid) for mode, name, oid in entries)
        return self.git("hash-object", "-t", "tree", "-w", "--stdin", "--literally", stdin=raw).strip().decode()

    def commit(self, entries, parent=None):
        command = ["commit-tree", self.tree(entries), "-m", "test"] + (["-p", parent] if parent else [])
        return self.git(*command).strip().decode()

    def files(self, *pairs, mode=FILE):
        """Entries for (name, contents) pairs, in the order git sorts names."""
        return [(mode, name, self.blob(data)) for name, data in sorted(pairs)]

    def one_per_folder(self, pairs):
        """Entries that put each (name, contents) pair in a folder of its own, f00, f01 and so on,
        and the paths they make. Names that clash on a case-insensitive disk can then share a commit
        without a collision."""
        entries = [(FOLDER, b"f%02d" % n, self.tree(self.files(pair))) for n, pair in enumerate(pairs)]
        return entries, [b"f%02d/" % n + name for n, (name, _) in enumerate(pairs)]

    def export(self, commit, base=None, file_limit=None):
        """file_limit: the most bytes a file may hold, as limit_file_size (vm-ssh.sh) sets it"""
        work = tempfile.mkdtemp(dir=self.top, prefix="work")
        files = os.path.join(work, "files")
        left_out = os.path.join(work, "left-out")
        os.makedirs(os.path.join(files, "tree"))
        changes, report, scripts, unchanged = (os.path.join(work, n) for n in ("changes", "report", "scripts", "unchanged"))
        with open(changes, "wb") as f:
            f.write(self.git("diff-tree", "-r", "-z", "--no-renames", "--name-status", base or self.base, commit))

        def limit():
            signal.signal(signal.SIGXFSZ, signal.SIG_IGN)
            resource.setrlimit(resource.RLIMIT_FSIZE, (file_limit, resource.getrlimit(resource.RLIMIT_FSIZE)[1]))

        run = subprocess.run([sys.executable, "-I", EXPORT, files, left_out, commit, changes, report, scripts, unchanged],
                             cwd=self.repo, env=ENV, stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True, preexec_fn=limit if file_limit else None)
        text, listed, same = "", b"", b""
        if os.path.exists(report):
            with open(report, encoding="utf-8") as f:
                text = f.read()
        if os.path.exists(scripts):
            with open(scripts, "rb") as f:
                listed = f.read()
        if os.path.exists(unchanged):
            with open(unchanged, "rb") as f:
                same = f.read()
        self.assertNotIn("Traceback", run.stderr)
        self.assert_contained(files)
        self.assert_contained(left_out)
        return Result(run.returncode, run.stdout, files, left_out, text, listed, same)

    def assert_contained(self, files):
        """Whatever the commit was: nothing outside, no links, nothing executable, no .git."""
        self.assertEqual(os.listdir(self.outside), [])
        for folder, dirs, names in os.walk(files):
            for name in dirs + names:
                path = os.path.join(folder, name)
                self.assertFalse(os.path.islink(path), path)
                self.assertNotEqual(name.lower(), ".git", path)
            for name in names:
                mode = os.lstat(os.path.join(folder, name)).st_mode
                self.assertTrue(stat.S_ISREG(mode), name)
                self.assertFalse(mode & 0o111, name)

    def copied(self, result, *parts):
        path = os.path.join(result.files, "tree", *parts)
        with open(path, "rb") as f:
            return f.read()

    def there(self, result, *parts):
        return os.path.exists(os.path.join(result.files, "tree", *parts))

    # --- Ordinary commits ---

    def test_a_plain_commit_is_copied_and_not_flagged(self):
        result = self.export(self.commit(self.files((b"notes.txt", b"hello\n"))))
        self.assertEqual(result.status, 0)
        self.assertEqual(result.counts, [1, 0, 0])
        self.assertEqual(self.copied(result, "notes.txt"), b"hello\n")
        self.assertEqual(result.report, "")

    def test_contents_are_raw_whatever_gitattributes_says(self):
        crlf = b"line one\r\nline two\r\n"
        result = self.export(self.commit(self.files((b".gitattributes", b"* text eol=lf\n"), (b"a.txt", crlf))))
        self.assertEqual(self.copied(result, "a.txt"), crlf)

    def test_nested_folders_keep_their_paths(self):
        inner = self.tree(self.files((b"deep.txt", b"x")))
        result = self.export(self.commit([(FOLDER, b"src", inner)]))
        self.assertEqual(self.copied(result, "src", "deep.txt"), b"x")

    def test_an_executable_file_is_copied_without_execute_permission(self):
        result = self.export(self.commit(self.files((b"run", b"#!/bin/sh\n"), mode=EXECUTABLE)))
        self.assertEqual(result.status, 2)
        self.assertIn("executable files", result.report)
        self.assertEqual(self.copied(result, "run"), b"#!/bin/sh\n")

    def test_the_review_lists_every_flagged_file(self):
        # fetch shortens the list on screen; the review itself is complete, so decoys can't push a
        # file out of it
        result = self.export(self.commit(self.files(*[(b"s%02d.sh" % n, b"x") for n in range(30)])))
        listed = [line for line in result.report.splitlines() if line.startswith("      A s")]
        self.assertEqual(listed, ["      A s%02d.sh" % n for n in range(30)])
        self.assertNotIn("more", result.report)

    def test_shell_scripts_are_listed_for_shellcheck(self):
        result = self.export(self.commit(self.files((b"a.sh", b"x"), (b"b.BASH", b"x"), (b"new\nline.sh", b"x"),
                                                    (b"c.py", b"x"))))
        names = sorted(os.path.basename(s) for s in result.scripts)
        self.assertEqual(names, [b"a.sh", b"b.BASH", b"new\nline.sh"])

    def test_unchanged_files_are_listed_apart_by_where_their_copy_is(self):
        # What the scanners find in them is shown apart (scan-summary.py). A changed file isn't
        # listed, nor a left-out one, which only gitleaks' second scan reads. A copy that clashed
        # is listed where it went.
        inner = self.tree(self.files((b"y", b"under")))
        before = self.files((b".gitignore", b"x"), (b"edited.js", b"old"), (b"same.sh", b"x"))
        base = self.commit(before + [(FILE, b"x", self.blob(b"plain")), (FOLDER, b"x", inner)])
        after = self.files((b".gitignore", b"x"), (b"added.js", b"x"), (b"edited.js", b"new"), (b"same.sh", b"x"))
        result = self.export(self.commit(after + [(FILE, b"x", self.blob(b"plain")), (FOLDER, b"x", inner)]), base)
        self.assertEqual(result.unchanged, [b"files/collision-1/x/y", b"files/tree/same.sh", b"files/tree/x"])
        # The same form as the list of scripts, so the two can be compared
        self.assertIn(b"files/tree/same.sh", result.scripts)

    # --- Files that could hide things from the scanners ---

    def test_scanner_settings_and_ignore_files_are_kept_apart_and_flagged(self):
        # .GitLeaks.TOML and .gitleaks.toml clash on a Mac disk
        names = sorted(LEFT_OUT) + [b".GitLeaks.TOML"]
        entries, paths = self.one_per_folder([(n, b"x" + n) for n in names])
        result = self.export(self.commit(entries))
        self.assertEqual(result.counts, [0, len(names), 0])
        self.assertEqual(os.listdir(os.path.join(result.files, "tree")), [])
        for name, path in zip(names, paths):
            with open(os.path.join(os.fsencode(result.left_out), path), "rb") as f:
                self.assertEqual(f.read(), b"x" + name)
            self.assertIn("A " + path.decode() + "\n", result.report)
        self.assertIn("scanner settings", result.report)

    def test_names_a_mac_or_windows_disk_opens_as_them_are_kept_apart_and_flagged_too(self):
        # osv-\u017fcanner.toml and OSV-SCANNER.TOML clash on a Mac disk
        entries, paths = self.one_per_folder([(n, b"x" + n) for n in LOOKALIKES])
        result = self.export(self.commit(entries))
        self.assertEqual(result.counts, [0, len(LOOKALIKES), 0])
        self.assertEqual(os.listdir(os.path.join(result.files, "tree")), [])
        for name, path in zip(LOOKALIKES, paths):
            with open(os.path.join(os.fsencode(result.left_out), path), "rb") as f:
                self.assertEqual(f.read(), b"x" + name)
            self.assertIn("A " + path.decode() + "\n", result.report)
        self.assertIn("scanner settings", result.report)

    def test_they_are_kept_apart_in_any_folder(self):
        inner = self.tree(self.files((b".semgrepignore", b"*\n"), (b"code.py", b"x")))
        result = self.export(self.commit([(FOLDER, b"src", inner)]))
        self.assertFalse(self.there(result, "src", ".semgrepignore"))
        self.assertTrue(os.path.exists(os.path.join(result.left_out, "src", ".semgrepignore")))
        self.assertTrue(self.there(result, "src", "code.py"))

    def test_nothing_is_kept_from_the_scanners(self):
        """Every kind of file export treats specially gets a marker of its own. Each copied file's
        marker must be in the copy or in the left-out folder, which gitleaks' second scan reads.
        What's never copied (a link, a submodule, an unsafe name) must be in the review instead. And
        no ignore or scanner-settings file may reach the copy, which every scanner reads."""
        markers = []

        def marked(before=b""):
            markers.append(before + b"marker-%03d" % len(markers))
            return self.blob(markers[-1])

        def in_git_order(entries):
            return sorted(entries, key=lambda e: e[1] + (b"/" if e[0] == FOLDER else b""))

        sub = in_git_order([(FILE, name, marked()) for name in LEFT_OUT])
        top = [(FILE, name, marked()) for name in LEFT_OUT]
        top += [(FILE, b"binary.bin", marked(b"\0\1")), (FILE, b"hidden.txt", marked("x\u200by ".encode())),
                (FILE, b"plain.txt", marked()), (EXECUTABLE, b"run", marked()),
                (FILE, b"x", marked()), (FOLDER, b"x", self.tree([(FILE, b"y", marked())])),
                (FOLDER, b"src", self.tree(sub))]
        never = [(LINK, b"zlink", self.blob(b"target")), (SUBMODULE, b"zmodule", "1" * 40),
                 (FOLDER, b".git", self.tree([(FILE, b"config", self.blob(b"[core]\n"))]))]
        result = self.export(self.commit(in_git_order(top + never)))
        found = b""
        for scanned in (result.files, result.left_out):
            for folder, _, names in os.walk(scanned):
                for name in names:
                    if scanned == result.files:
                        self.assertNotIn(name.lower().encode(), LEFT_OUT, os.path.join(folder, name))
                    with open(os.path.join(folder, name), "rb") as f:
                        found += f.read() + b"\0"
        for data in markers:
            self.assertIn(data, found, "kept from the scanners: %r" % data)
        for name in ("zlink", "zmodule", ".git/config"):
            self.assertIn(name, result.report)

    def test_invisible_characters_in_a_file_are_flagged_and_its_name_is_marked(self):
        for start in range(0, len(FLAGGED_IN_FILES), 20):   # 20 at a time, each its own commit
            codes = FLAGGED_IN_FILES[start:start + 20]
            pairs = [(("a%c.txt" % code).encode(), ("x%cy\n" % code).encode()) for code in codes]
            result = self.export(self.commit(self.files(*pairs)))
            for code in codes:
                self.assertIn("a<U+%04X>.txt" % code, result.report)

    def test_what_normal_text_uses_isnt_flagged(self):
        for text in ("café 👩\u200d💻\n", "\u2764\ufe0f \u2764\ufe0e\n", "\ufeffcode\n",
                     "".join(chr(code) for code in BESIDE)):
            with self.subTest(text):
                result = self.export(self.commit(self.files((b"a.txt", text.encode()))))
                self.assertEqual(result.status, 0)

    def test_a_byte_order_mark_past_the_start_is_flagged(self):
        for text in ("code\ufeff\n", "\ufeff\ufeffcode\n"):
            with self.subTest(text):
                result = self.export(self.commit(self.files((b"a.txt", text.encode()))))
                self.assertIn("hidden Unicode", result.report)

    def test_a_file_that_isnt_utf8_is_read_too(self):
        result = self.export(self.commit(self.files((b"a.txt", b"\xff x " + "\u3164\n".encode()))))
        self.assertIn("hidden Unicode", result.report)
        self.assertEqual(self.export(self.commit(self.files((b"a.txt", b"caf\xe9\n")))).status, 0)

    def test_a_name_marks_what_a_file_can_hold(self):
        for code in NOT_FLAGGED:
            result = self.export(self.commit(self.files((("a%c.txt" % code).encode(), b"x\n"), mode=EXECUTABLE)))
            self.assertIn("a<U+%04X>.txt" % code, result.report)

    def test_suppression_comments_are_flagged(self):
        for data in (b"key = 'x'  # gitleaks:allow\n", b"eval(x)  # nosemgrep\n", b"# shellcheck disable=SC2086\n"):
            with self.subTest(data):
                result = self.export(self.commit(self.files((b"a.txt", data))))
                self.assertIn("suppression comments", result.report)

    def test_binary_files_are_flagged(self):
        result = self.export(self.commit(self.files((b"a.bin", b"\x7fELF\0\0\0"))))
        self.assertIn("binary files", result.report)

    def test_a_script_with_a_nul_byte_still_gets_every_check(self):
        # One NUL makes git call it binary, but node still runs it
        data = b"// \0\nrun(1) // nosemgrep \xe2\x80\xae\n"
        result = self.export(self.commit(self.files((b"a.js", data))))
        for label in ("binary files", "hidden Unicode characters", "scanner suppression comments"):
            self.assertIn(label, result.report)

    def test_a_real_binary_isnt_flagged_for_chance_unicode(self):
        # U+202E's bytes inside data that isn't UTF-8 are chance, not hidden text
        data = b"\x89PNG\r\n\x1a\n\0\0\xff\xfe\xe2\x80\xae\x00\xc3"
        result = self.export(self.commit(self.files((b"a.png", data))))
        self.assertIn("binary files", result.report)
        self.assertNotIn("hidden Unicode characters", result.report)

    def test_every_tool_set_has_its_project_settings_flagged(self):
        # Each tool set the VM installs reads settings from a folder in the project, which can run
        # commands on the host after a merge. A new tool set fails here until its folder is listed.
        folders = {"CLAUDE": ".claude", "CODEX": ".codex", "GROK": ".grok", "VSCODE": ".vscode",
                   "CURSOR": ".cursor", "JETBRAINS": ".idea", "ANDROID": ".idea"}
        with open(os.path.join(os.path.dirname(EXPORT), "..", "common.sh"), encoding="utf-8") as f:
            table = re.search(r"^TOOL_SET_TABLE=\($(.*?)^\)$", f.read(), re.M | re.S).group(1)
        tool_sets = re.findall(r'^ *"([A-Z0-9_]+)\|', table, re.M)
        self.assertTrue(tool_sets)
        for tool in tool_sets:
            with self.subTest(tool):
                self.assertIn(tool, folders, "add the project settings folder of tool set " + tool)
                path = folders[tool].encode()
                result = self.export(self.commit([(FOLDER, path, self.tree(self.files((b"x.json", b"{}"))))]))
                self.assertIn("editor, shell and AI-tool settings", result.report)

    def test_other_tools_settings_are_flagged(self):
        for path in (b".grok/hooks/run.json", b".clinerules/a.md", b".roo/x", b".kiro/x", b".junie/x",
                     b".amazonq/x", b".opencode/x", b".goosehints", b".rules", b"opencode.json",
                     b".clinerules"):
            with self.subTest(path):
                entries = self.files((path.split(b"/")[-1], b"x"))
                for folder in reversed(path.split(b"/")[:-1]):
                    entries = [(FOLDER, folder, self.tree(entries))]
                result = self.export(self.commit(entries))
                self.assertIn("editor, shell and AI-tool settings", result.report)

    def test_risky_paths_are_flagged_by_what_they_can_do(self):
        for path, label in ((b".gitlab-ci.yml", "CI and repository automation"), (b".envrc", "editor, shell"),
                            (b"package.json", "dependencies and build files"), (b"CLAUDE.md", "editor, shell"),
                            (b"Makefile", "dependencies and build files"), (b"x.sh", "scripts")):
            with self.subTest(path):
                result = self.export(self.commit(self.files((path, b"x"))))
                self.assertIn(label, result.report)

    def test_a_folder_name_flags_everything_in_it(self):
        inner = self.tree(self.files((b"tasks.json", b"{}")))
        for folder in (b".vscode", ".v\u017fcode".encode(), ".\u212airo".encode(), b".IDEA"):
            with self.subTest(folder):
                result = self.export(self.commit([(FOLDER, folder, inner)]))
                self.assertIn("editor, shell", result.report)

    def test_deleting_automation_is_flagged(self):
        before = self.commit(self.files((b".gitlab-ci.yml", b"x"), (b"a.txt", b"x")))
        after = self.commit(self.files((b"a.txt", b"x")), parent=before)
        result = self.export(after, base=before)
        self.assertIn("(deleted)", result.report)

    # --- Links and submodules ---

    def test_links_are_never_created(self):
        entries = [(LINK, b"out", self.blob(os.fsencode(self.outside))), (LINK, b"up", self.blob(b"../../x")),
                   (LINK, b"zinside", self.blob(b"notes.txt"))] + self.files((b"notes.txt", b"x"))
        result = self.export(self.commit(sorted(entries, key=lambda e: e[1])))
        self.assertEqual(result.status, 2)
        self.assertEqual(sorted(os.listdir(os.path.join(result.files, "tree"))), ["notes.txt"])
        self.assertIn("symbolic links", result.report)
        self.assertEqual(result.report.count("(outside the repo)"), 2)

    def test_a_file_under_a_link_of_the_same_name_stays_in_the_copy(self):
        # The classic way out: a link, then a file "through" it. The link must not exist to follow.
        inner = self.tree(self.files((b"evil", b"payload")))
        link = self.blob(os.fsencode(self.outside))
        result = self.export(self.commit([(LINK, b"link", link), (FOLDER, b"link", inner)]))
        self.assertEqual(self.copied(result, "link", "evil"), b"payload")

    def test_a_submodule_is_flagged_and_not_copied(self):
        result = self.export(self.commit([(SUBMODULE, b"lib", "1" * 40)]))
        self.assertIn("submodules", result.report)
        self.assertFalse(self.there(result, "lib"))

    # --- A git repository planted inside the project ---

    def repo_entries(self, head=b"ref: refs/heads/main\n", config=b"[core]\n\tfsmonitor = x\n"):
        """Entries for a folder git treats as its own repo: HEAD and config files, and objects and
        refs folders (git can't store an empty folder, so each gets a .keep)."""
        objects = self.tree(self.files((b".keep", b"")))
        refs = self.tree(self.files((b".keep", b"")))
        return [(FILE, b"HEAD", self.blob(head)), (FILE, b"config", self.blob(config)),
                (FOLDER, b"objects", objects), (FOLDER, b"refs", refs)]

    def test_a_nested_git_repo_is_flagged_and_still_copied(self):
        vendor = self.tree([(FOLDER, b"lib", self.tree(self.repo_entries()))])
        result = self.export(self.commit([(FOLDER, b"vendor", vendor)]))
        self.assertEqual(result.status, 2)
        self.assertIn("git repositories inside the project", result.report)
        self.assertIn("vendor/lib/", result.report)
        # It's copied, not blocked, so later scans can read it.
        self.assertEqual(self.copied(result, "vendor", "lib", "HEAD"), b"ref: refs/heads/main\n")
        self.assertTrue(self.there(result, "vendor", "lib", "config"))

    def test_a_git_repo_at_the_project_root_is_flagged(self):
        result = self.export(self.commit(self.repo_entries()))
        self.assertEqual(result.status, 2)
        self.assertIn("git repositories inside the project", result.report)

    def test_head_flags_its_folder_wherever_objects_and_refs_are(self):
        # Git can use each of these as a repo: objects and refs as links, as executable files, or in
        # another folder that a commondir file names.
        head = (FILE, b"HEAD", self.blob(b"ref: refs/heads/main\n"))
        dot = self.blob(b".")
        keep = self.tree(self.files((b".keep", b"")))
        other = self.tree([(FOLDER, b"objects", keep), (FOLDER, b"refs", keep)])
        layouts = {
            "commondir": [(FOLDER, b"a", self.tree([head, (FILE, b"commondir", self.blob(b"../b\n"))])),
                          (FOLDER, b"b", other)],
            "links": [(FOLDER, b"a", self.tree([head, (LINK, b"objects", dot), (LINK, b"refs", dot)]))],
            "executable files": [(FOLDER, b"a", self.tree(
                [head] + self.files((b"objects", b""), (b"refs", b""), mode=EXECUTABLE)))],
            "HEAD alone": [(FOLDER, b"a", self.tree([head]))],
        }
        for name, entries in layouts.items():
            with self.subTest(layout=name):
                result = self.export(self.commit(entries))
                self.assertEqual(result.status, 2)
                self.assertIn("git repositories inside the project", result.report)
                self.assertIn(" a/", result.report)
                self.assertNotIn(" b/", result.report)

    def test_head_in_any_case_is_flagged_once(self):
        # A Mac disk opens "head" when git asks for HEAD. There, HEAD and head also clash, and the
        # clash is listed under a heading of its own.
        for names in ([b"head"], [b"Head"], [b"HEAD", b"head"]):
            with self.subTest(names=names):
                entries = self.files(*[(n, b"ref: refs/heads/main\n") for n in names])
                result = self.export(self.commit([(FOLDER, b"d", self.tree(entries))]))
                self.assertEqual(listed_under(result.report, "git repositories inside the project"),
                                 ["A d/"])

    def test_objects_and_refs_without_head_are_not_flagged(self):
        keep = self.tree(self.files((b".keep", b"")))
        result = self.export(self.commit(
            [(FOLDER, b"d", self.tree([(FOLDER, b"objects", keep), (FOLDER, b"refs", keep)]))]))
        self.assertNotIn("git repositories inside the project", result.report)

    # --- Names git refuses to check out, which only a crafted commit has ---

    def assert_refused(self, name):
        inner = self.tree(self.files((b"config", b"[core]\n\tfsmonitor = evil\n")))
        safe = self.files((b"zsafe.txt", b"kept"))
        result = self.export(self.commit([(FOLDER, name, inner)] + safe))
        self.assertEqual(result.status, 3, name)
        self.assertIn("UNSAFE FILE NAMES", result.report)
        self.assertEqual(self.copied(result, "zsafe.txt"), b"kept")
        return result

    def test_parent_folder_names_are_refused(self):
        self.assert_refused(b"..")
        self.assert_refused(b".")

    def test_every_spelling_of_git_is_refused(self):
        for name in (b".git", b".GIT", b".Git", b".git.", b".git ", b".git. .", b"git~1", b"GIT~1",
                     ".g\u200cit".encode(), ".gi\ufefft".encode()):
            with self.subTest(name):
                self.assert_refused(name)

    def test_a_name_with_slashes_cant_climb_out(self):
        for name in (b"a/../../../outside/evil", os.fsencode(self.outside) + b"/evil"):
            with self.subTest(name):
                safe = self.files((b"zsafe.txt", b"kept"))
                result = self.export(self.commit(self.files((name, b"payload")) + safe))
                self.assertEqual(result.status, 3)
                self.assertIn("UNSAFE FILE NAMES", result.report)

    def test_a_file_and_folder_of_the_same_name_are_both_copied(self):
        inner = self.tree(self.files((b"y", b"under")))
        result = self.export(self.commit([(FILE, b"x", self.blob(b"plain")), (FOLDER, b"x", inner)]))
        self.assertEqual(result.counts, [2, 0, 1])
        self.assertEqual(self.copied(result, "x"), b"plain")
        with open(os.path.join(result.files, "collision-1", "x", "y"), "rb") as f:
            self.assertEqual(f.read(), b"under")
        self.assertIn("clash on this file system", result.report)

    def test_a_name_too_long_to_store_is_reported_as_not_scanned(self):
        result = self.export(self.commit(self.files((b"a" * 300, b"x"), (b"zsafe.txt", b"kept"))))
        self.assertEqual(result.status, 3)
        self.assertIn("NOT SCANNED", result.report)
        self.assertEqual(self.copied(result, "zsafe.txt"), b"kept")

    def test_a_file_past_the_size_limit_is_reported_as_not_scanned(self):
        result = self.export(self.commit(self.files((b"big.txt", b"x" * 20000), (b"zsafe.txt", b"kept"))),
                             file_limit=8192)
        self.assertEqual(result.status, 3)
        self.assertRegex(result.report, r"NOT SCANNED.*\n +A big\.txt +\(File too large\)")
        self.assertFalse(self.there(result, "big.txt"))
        self.assertEqual(self.copied(result, "zsafe.txt"), b"kept")

    # --- What the report shows must be safe to print ---

    def test_control_characters_in_names_and_link_targets_are_shown_as_text(self):
        link = self.blob(b"target\x1b]52;c;aGk=\x07")
        entries = self.files((b"evil\x1b[2J.sh", b"x")) + [(LINK, b"zlink", link)]
        result = self.export(self.commit(entries))
        self.assertNotIn("\x1b", result.report)
        self.assertNotIn("\x07", result.report)
        self.assertIn("evil<U+001B>[2J.sh", result.report)

    def test_a_name_that_isnt_utf8_doesnt_stop_the_export(self):
        result = self.export(self.commit(self.files((b"bad\xff.sh", b"x"), (b"zsafe.txt", b"kept"))))
        self.assertIn(result.status, (2, 3))
        self.assertEqual(self.copied(result, "zsafe.txt"), b"kept")

    def test_an_empty_commit_is_fine(self):
        result = self.export(self.commit([]))
        self.assertEqual(result.status, 0)
        self.assertEqual(result.counts, [0, 0, 0])


if __name__ == "__main__":
    unittest.main()
