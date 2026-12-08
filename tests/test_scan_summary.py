"""Tests host/sandbox-git/scan-summary.py, which sorts what semgrep and shellcheck report into the
lists sandbox-git fetch and vulnerability-scanning.sh show."""

import json, os, subprocess, sys, tempfile, unittest

SUMMARY = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "sandbox-git", "scan-summary.py")


class ScanSummaryTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        # As fetch lays it out: WORK/files/tree/PATH, and lists relative to WORK
        self.work = temp.name
        self.top = os.path.join(self.work, "files")
        for name, text in (("new.js", "a\nnew();\n"), ("old.js", "old();\n"), ("dir/new.sh", "x\n")):
            path = os.path.join(self.top, "tree", name)
            os.makedirs(os.path.dirname(path), exist_ok=True)
            with open(path, "w") as f:
                f.write(text)
        self.unchanged = os.path.join(self.work, "unchanged")
        self.listing(self.unchanged, [b"files/tree/old.js", b"files/tree/old.sh"])

    def listing(self, path, names):
        with open(path, "wb") as f:
            f.write(b"".join(n + b"\0" for n in names))

    def run_summary(self, *args):
        run = subprocess.run([sys.executable, "-I", SUMMARY] + list(args), cwd=self.work,
                             stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
        self.assertEqual(run.returncode, 0, run.stderr)
        return [int(n) for n in run.stdout.split()]

    def read(self, name):
        path = os.path.join(self.work, name)
        if not os.path.exists(path):
            return ""
        with open(path, encoding="utf-8") as f:
            return f.read()

    def semgrep(self, results=(), errors=(), fetch=True):
        report = os.path.join(self.work, "semgrep.json")
        with open(report, "w") as f:
            json.dump({"results": list(results), "errors": list(errors)}, f)
        extra = [self.top, self.unchanged] if fetch else []
        return self.run_summary("semgrep", report, self.work, *extra)

    def at(self, name):
        return os.path.join(self.top, "tree", name)

    def finding(self, name, line, rule="rule.a", col=1):
        return {"path": self.at(name), "check_id": rule, "start": {"line": line, "col": col},
                "extra": {"severity": "WARNING", "message": "Something\n  to   look at."}}

    def test_each_finding_once_with_its_line_of_code(self):
        # semgrep reports one finding for each match: three on one line are one finding
        counts = self.semgrep([self.finding("new.js", 2, col=c) for c in (1, 5, 9)])
        self.assertEqual(counts, [1, 0, 0, 0, 0, 0])
        self.assertEqual(self.read("semgrep-changed.txt"),
                         "new.js:2: rule.a (WARNING)\n    Something to look at.\n    2| new();\n")

    def test_what_is_in_an_unchanged_file_goes_apart(self):
        counts = self.semgrep([self.finding("new.js", 2), self.finding("old.js", 1, "rule.b")],
                              [{"type": "Syntax error", "path": self.at("old.js")}])
        self.assertEqual(counts, [1, 0, 0, 1, 1, 0])
        self.assertNotIn("old.js", self.read("semgrep-changed.txt"))
        same = self.read("unchanged.txt")
        self.assertIn("old.js:1: rule.b (WARNING)\n    Something to look at.\n    1| old();", same)
        self.assertIn("old.js (Syntax error)", same)

    def test_a_rule_that_failed_is_told_apart_from_a_file_not_read(self):
        failed = [{"type": "Internal matching error", "rule_id": r, "path": self.at(n)}
                  for r, n in (("r.one", "new.js"), ("r.two", "new.js"), ("r.one", "dir/new.sh"),
                               ("r.two", "dir/new.sh"), ("r.one", "old.js"))]
        counts = self.semgrep(errors=failed + [
            # A rule's timeout is a failure of that rule; a parse error is the file's, rule or not
            {"type": "Timeout", "rule_id": "r.slow", "path": self.at("dir/new.sh")},
            {"type": "Syntax error", "rule_id": "r.one", "path": self.at("bad.js")},
            {"type": ["PartialParsing", []], "path": self.at("part.js")},
            {"type": "Timeout", "path": self.at("slow.js")},
            # A kind this doesn't know counts as not read, and so does a file that has both
            {"type": "Some new error", "rule_id": "r.one", "path": self.at("odd.js")},
            {"type": "Internal matching error", "rule_id": "r.one", "path": self.at("part.js")},
            {"type": "Rule parse error"}])
        self.assertEqual(counts, [0, 4, 2, 0, 0, 1])
        self.assertEqual(self.read("semgrep-unread.txt"),
                         "bad.js (Syntax error)\nodd.js (Some new error)\npart.js (PartialParsing)\nslow.js (Timeout)\n")
        self.assertEqual(self.read("semgrep-rules-failed.txt"),
                         "  r.one, r.two (Internal matching error):\n      new.js\n"
                         "  r.one, r.two (Internal matching error); r.slow (Timeout):\n      dir/new.sh\n")
        self.assertIn("  r.one (Internal matching error):\n      old.js", self.read("unchanged.txt"))

    def pro_error(self, rule, name, detail="metavariable-name:module(s) operator is only supported in the Pro engine",
                  shown=None):
        """An error as semgrep 1.182.1 reports a rule that needs its Pro engine"""
        return {"type": "Internal matching error", "rule_id": rule, "path": self.at(name),
                "message": "Internal matching error when running %s on %s:\n An error occurred while invoking "
                           "the Semgrep engine. Please help us fix this by creating an issue at "
                           "https://github.com/semgrep/semgrep\n\n%s" % (rule, shown or self.at(name), detail)}

    def test_a_rule_that_needs_the_pro_engine_is_listed_apart_from_the_files(self):
        marker = "x operator is only supported in the Pro engine"
        counts = self.semgrep(errors=[
            self.pro_error("r.pro", "new.js"), self.pro_error("r.pro", "old.js"),
            self.pro_error("r.pro2", "dir/new.sh", "metavariable-type operator is only supported in the Pro engine"),
            # The same file can have a real failure too, and only that one is listed
            {"type": "Timeout", "rule_id": "r.slow", "path": self.at("new.js")},
            # Text from the file can't make a real failure look like one: in the message's path, after
            # more of semgrep's text, or as a kind other than an internal matching error
            self.pro_error("r.crash", "a\n\n" + marker + ".js", "Stack overflow in the matcher"),
            self.pro_error("r.crash", "more.js", "Failure in file\n" + marker),
            dict(self.pro_error("r.crash", "kind.js"), type="Timeout"),
            # A message about another file, or none
            self.pro_error("r.crash", "other.js", shown=self.at("new.js")),
            {"type": "Internal matching error", "rule_id": "r.crash", "path": self.at("bare.js")}])
        self.assertEqual(counts, [0, 0, 6, 0, 0, 0])
        self.assertEqual(self.read("semgrep-pro-only.txt"), "r.pro\nr.pro2\n")
        failed = self.read("semgrep-rules-failed.txt")
        self.assertIn("  r.slow (Timeout):\n      new.js\n", failed)
        self.assertNotIn("r.pro", failed + self.read("unchanged.txt"))
        for name in ("a\\n\\n" + marker + ".js", "more.js", "other.js", "bare.js"):
            self.assertIn("      %s\n" % name, failed)
        self.assertIn("  r.crash (Timeout):\n      kind.js\n", failed)

    def test_no_rule_that_needs_the_pro_engine_leaves_its_list_empty(self):
        self.semgrep(errors=[{"type": "Internal matching error", "rule_id": "r.crash", "path": self.at("new.js")}])
        self.assertEqual(self.read("semgrep-pro-only.txt"), "")

    def test_a_path_that_cant_be_matched_counts_as_changed(self):
        # Outside fetch's folder, or under a name that isn't in the list as it is
        outside = dict(self.finding("old.js", 1), path="/elsewhere/old.js")
        odd = dict(self.finding("old.js", 1, "rule.c"), path=self.at("old.js").replace("old", "\udcffold"))
        counts = self.semgrep([outside, odd])
        self.assertEqual(counts, [2, 0, 0, 0, 0, 0])

    def test_a_line_break_in_a_name_cant_start_a_line(self):
        self.semgrep([self.finding("line\nbreak.js", 1)], [{"type": "Syntax error", "path": self.at("cr\r.js")}])
        self.assertIn("line\\nbreak.js:1: rule.a", self.read("semgrep-changed.txt"))
        self.assertEqual(self.read("semgrep-unread.txt"), "cr\\r.js (Syntax error)\n")

    def test_without_top_paths_stay_as_semgrep_gave_them(self):
        # vulnerability-scanning.sh, in the repo: a real tree/ folder isn't taken off
        os.makedirs(os.path.join(self.work, "tree"))
        counts = self.semgrep(errors=[{"type": "Syntax error", "path": "tree/x.js"}], fetch=False)
        self.assertEqual(counts, [0, 1, 0])
        self.assertEqual(self.read("semgrep-unread.txt"), "tree/x.js (Syntax error)\n")
        self.assertEqual(self.read("unchanged.txt"), "")

    def test_a_broken_report_is_an_error(self):
        report = os.path.join(self.work, "semgrep.json")
        for text in ("not json", '{"results": []}', '{"errors": [], "results": [{"path": "x"}]}'):
            with self.subTest(text):
                with open(report, "w") as f:
                    f.write(text)
                run = subprocess.run([sys.executable, "-I", SUMMARY, "semgrep", report, self.work, self.top, self.unchanged],
                                     stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.assertNotEqual(run.returncode, 0)
                self.assertEqual(run.stdout, b"")

    def shellcheck(self, lines, scripts):
        report, listed = os.path.join(self.work, "shellcheck.txt"), os.path.join(self.work, "scripts")
        with open(report, "wb") as f:
            f.write(b"".join(line + b"\n" for line in lines))
        self.listing(listed, scripts)
        return self.run_summary("shellcheck", report, listed, self.unchanged, self.work)

    def test_shellcheck_lines_for_unchanged_files_go_apart(self):
        counts = self.shellcheck([b"files/tree/new.sh:1:1: warning: new [SC1]", b"files/tree/old.sh:2:3: note: old [SC2]",
                                  b"", b"files/tree/gone.sh: openBinaryFile: does not exist"],
                                 [b"files/tree/new.sh", b"files/tree/old.sh"])
        self.assertEqual(counts, [2, 1])
        self.assertEqual(self.read("shellcheck-changed.txt"),
                         "files/tree/new.sh:1:1: warning: new [SC1]\nfiles/tree/gone.sh: openBinaryFile: does not exist\n")
        self.assertIn("files/tree/old.sh:2:3: note: old [SC2]", self.read("unchanged.txt"))

    def test_a_new_file_named_after_an_unchanged_one_stays_with_the_changed(self):
        new = b"files/tree/old.sh:1:1: x.sh"
        counts = self.shellcheck([new + b":4:1: warning: hidden? [SC1]"], [b"files/tree/old.sh", new])
        self.assertEqual(counts, [1, 0])

    def test_a_line_break_in_a_script_name_keeps_every_line_with_the_changed(self):
        counts = self.shellcheck([b"files/tree/old.sh:2:3: note: old [SC2]"], [b"files/tree/old.sh", b"files/tree/a\nb.sh"])
        self.assertEqual(counts, [1, 0])

    def test_wrong_arguments_print_the_usage(self):
        run = subprocess.run([sys.executable, "-I", SUMMARY, "semgrep"], stdout=subprocess.PIPE, stderr=subprocess.PIPE,
                             universal_newlines=True)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("Usage:", run.stderr)


if __name__ == "__main__":
    unittest.main()
