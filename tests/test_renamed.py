#!/usr/bin/env python3
"""renamed.py: the second gitleaks scan copies or links every file of the copy and of the left-out
folder under a number, and its report has to give each finding back its real path and line and leave
out what the first scan found. A text file's copy has a blank line added before its first, so
gitleaks gives each line in it a number one higher. The fetch that uses this is tested in
tests/test-fetch.sh."""

import json, os, subprocess, sys, tempfile, unittest

RENAMED = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "sandbox-git", "renamed.py")


def finding(path, rule="aws-access-token", line=1, column=2):
    return {"RuleID": rule, "File": path, "StartLine": line, "StartColumn": column}


class RenamedTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.top = os.path.realpath(temp.name)
        self.dir = os.path.join(self.top, "files")
        self.left_out = os.path.join(self.top, "left-out")
        self.copy = os.path.join(self.top, "renamed")
        self.names = os.path.join(self.top, "renamed.names")
        os.mkdir(self.dir)
        os.mkdir(self.left_out)

    def run_renamed(self, *args):
        return subprocess.run([sys.executable, "-I", RENAMED] + list(args),
                              stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    def write(self, path, data=b"data", top=None):
        path = os.path.join(os.fsencode(top or self.dir), path)
        os.makedirs(os.path.dirname(path), exist_ok=True)
        with open(path, "wb") as f:
            f.write(data)
        return path

    def link(self):
        result = self.run_renamed("link", self.copy, self.names, self.dir, self.left_out)
        self.assertEqual(result.returncode, 0, result.stderr)

    def entries(self):
        """NAMES: each file's lines added (b"0" or b"1") and its real path."""
        with open(self.names, "rb") as f:
            return [(entry[:1], entry[1:]) for entry in f.read().split(b"\0")[:-1]]

    def listed(self, top=None):
        """The linked files' paths, relative to top (the copy's folder by default)."""
        return [os.path.relpath(path, os.fsencode(top or self.dir)) for _, path in self.entries()]

    def report_on(self, first, second):
        """Runs report on these findings; first=None means gitleaks wrote no report."""
        paths = [os.path.join(self.top, "first.json"), os.path.join(self.top, "second.json")]
        if first is not None:
            with open(paths[0], "w") as f:
                json.dump(first, f)
        with open(paths[1], "w") as f:
            json.dump(second, f)
        return self.run_renamed("report", self.names, *paths)

    def report(self, first, second):
        result = self.report_on(first, second)
        self.assertEqual(result.returncode, 0, result.stderr)
        return result.stdout.decode()

    def numbered(self, *paths):
        """The names list for these files, and the copy's name for each, as gitleaks would give it."""
        for path in paths:
            self.write(path)
        self.link()
        listed = self.listed()
        return [os.path.join(self.copy, str(listed.index(path) + 1)) for path in paths]

    def test_every_file_is_put_under_a_number(self):
        paths = [b"tree/a.js", b"tree/node_modules/x/config.js", b"tree/.hidden", b"tree/a b",
                 b"collision-1/a.js", b"tree/b.png"]
        for path in paths:
            self.write(path, path + (b"\0" if path.endswith(b".png") else b""))
        self.link()
        listed = self.listed()
        self.assertEqual(sorted(listed), sorted(paths))
        self.assertEqual(sorted(os.listdir(self.copy), key=int),
                         [str(n) for n in range(1, len(paths) + 1)])
        for number, path in enumerate(listed, 1):
            with open(os.path.join(self.copy, str(number)), "rb") as f:
                self.assertIn(path, f.read())

    def test_a_text_file_is_copied_with_a_blank_line_first(self):
        # gitleaks skips a file that starts like a PDF, zip or gzip file, even with no NUL byte
        data = b"%PDF-1.4\nkey = 1\n" + b"x" * 9000 + b"\0"    # a NUL after 8000 bytes is still text
        path = self.write(b"tree/a.pdf", data)
        self.link()
        copy = os.path.join(self.copy, "1")
        with open(copy, "rb") as f:
            self.assertEqual(f.read(), b"\n" + data)
        self.assertNotEqual(os.stat(copy).st_ino, os.stat(path).st_ino)
        self.assertEqual(self.entries(), [(b"1", path)])

    def test_a_file_with_a_nul_byte_is_hard_linked(self):
        path = self.write(b"tree/a.png", b"\x89PNG\r\n\x1a\n\0\0")
        self.link()
        self.assertEqual(os.stat(os.path.join(self.copy, "1")).st_ino, os.stat(path).st_ino)
        self.assertEqual(self.entries(), [(b"0", path)])

    def test_a_hostile_name_stays_exact_in_the_list(self):
        names = [b"tree/line\nbreak", b"tree/tab\there", b"tree/\xff\xfe"]
        for name in names:
            try:
                self.write(name)
            except OSError:
                self.skipTest("this file system refuses such names")
        self.link()
        self.assertEqual(sorted(self.listed()), sorted(names))

    def test_an_empty_folder_is_fine(self):
        self.link()
        self.assertEqual(self.listed(), [])
        self.assertEqual(os.listdir(self.copy), [])

    def test_a_symbolic_link_is_left_out(self):
        self.write(b"tree/a.js")
        os.symlink("/etc/hostname", os.path.join(self.dir, "tree", "link"))
        self.link()
        self.assertEqual(self.listed(), [b"tree/a.js"])

    def test_the_left_out_files_are_linked_too_with_their_real_paths(self):
        self.write(b"tree/a.js")
        self.write(b"src/.gitignore", top=self.left_out)
        self.link()
        self.assertEqual([path for _, path in self.entries()],
                         [os.path.join(os.fsencode(self.dir), b"tree/a.js"),
                          os.path.join(os.fsencode(self.left_out), b"src/.gitignore")])
        self.assertEqual(sorted(os.listdir(self.copy)), ["1", "2"])

    def test_a_secret_in_a_left_out_file_is_reported_where_it_is(self):
        self.write(b"tree/a.js")
        self.write(b"src/.ignore", top=self.left_out)
        self.link()
        out = self.report([], [finding(os.path.join(self.copy, "2"), line=4)])
        self.assertIn("aws-access-token: %s/src/.ignore, line 3\n" % self.left_out, out)
        self.assertIn("scanner-settings files", out.splitlines()[0])

    def test_a_missing_folder_is_an_error_not_a_skip(self):
        os.rmdir(self.left_out)
        self.assertNotEqual(self.run_renamed("link", self.copy, self.names, self.dir, self.left_out).returncode, 0)

    def test_an_existing_copy_is_refused(self):
        os.mkdir(self.copy)
        self.assertNotEqual(self.run_renamed("link", self.copy, self.names, self.dir).returncode, 0)

    @unittest.skipIf(os.geteuid() == 0, "root can read anything")
    def test_a_folder_it_cant_read_is_an_error_not_a_skip(self):
        self.write(b"tree/a.js")
        tree = os.path.join(self.dir, "tree")
        os.chmod(tree, 0)
        self.addCleanup(os.chmod, tree, 0o755)
        self.assertNotEqual(self.run_renamed("link", self.copy, self.names, self.dir).returncode, 0)

    def test_a_finding_gets_its_real_path_back(self):
        copy = self.numbered(b"tree/a.js", b"tree/node_modules/x/config.js")
        out = self.report([], [finding(copy[1], line=8)])
        self.assertIn("aws-access-token: %s/tree/node_modules/x/config.js, line 7\n" % self.dir, out)
        self.assertNotIn("a.js", out)

    def test_a_linked_files_lines_are_its_own(self):
        self.write(b"tree/a.png", b"\0")
        self.link()
        self.assertIn("a.png, line 7\n", self.report([], [finding(os.path.join(self.copy, "1"), line=7)]))

    def test_it_says_what_these_findings_are(self):
        copy = self.numbered(b"tree/a.js")
        self.assertIn("skip some files by name", self.report([], [finding(copy[0], line=2)]).splitlines()[0])

    def test_what_the_first_scan_found_is_left_out(self):
        copy = self.numbered(b"tree/a.js")
        same = finding(os.path.join(self.dir, "tree/a.js"))
        self.assertEqual(self.report([same], [finding(copy[0], line=2)]), "")

    def test_the_same_file_can_have_other_findings(self):
        copy = self.numbered(b"tree/a.js")
        first = [finding(os.path.join(self.dir, "tree/a.js"))]
        for other in (finding(copy[0], line=3), finding(copy[0], line=2, column=9),
                      finding(copy[0], line=2, rule="other")):
            self.assertIn("a.js", self.report(first, [other]))

    def test_the_same_spot_in_another_file_is_another_finding(self):
        copy = self.numbered(b"tree/a.js", b"tree/b.js")
        first = [finding(os.path.join(self.dir, "tree/a.js"))]
        self.assertIn("b.js", self.report(first, [finding(copy[1], line=2)]))

    def test_the_first_scans_path_can_go_through_a_symbolic_link(self):
        copy = self.numbered(b"tree/a.js")
        link = os.path.join(self.top, "link")
        os.symlink(self.dir, link)
        self.assertEqual(self.report([finding(os.path.join(link, "tree/a.js"))], [finding(copy[0], line=2)]), "")

    def test_findings_come_out_in_order(self):
        copy = self.numbered(b"tree/b.js", b"tree/a.js")
        out = self.report([], [finding(copy[0], line=3), finding(copy[0], line=2), finding(copy[1], line=2)])
        self.assertEqual([line.rsplit("/", 1)[1] for line in out.splitlines()[1:]],
                         ["a.js, line 1", "b.js, line 1", "b.js, line 2"])

    def test_some_gitleaks_versions_write_no_report_when_they_find_nothing(self):
        copy = self.numbered(b"tree/a.js")
        self.assertIn("a.js, line 1", self.report(None, [finding(copy[0], line=2)]))

    def test_nothing_found_prints_nothing(self):
        self.numbered(b"tree/a.js")
        self.assertEqual(self.report([], []), "")

    def test_a_name_cant_start_a_line_of_its_own(self):
        copy = self.numbered(b"tree/x\nnothing found\r")
        out = self.report([], [finding(copy[0], line=2)])
        self.assertEqual(len(out.splitlines()), 2)
        self.assertIn("x\\nnothing found\\r, line 1", out)

    def test_a_name_that_isnt_utf8_doesnt_stop_the_report(self):
        try:
            copy = self.numbered(b"tree/\xff.js")
        except OSError:
            self.skipTest("this file system refuses such names")
        self.assertIn("\ufffd.js, line 1", self.report([], [finding(copy[0], line=2)]))

    def test_a_broken_report_is_an_error(self):
        copy = self.numbered(b"tree/a.js")
        bad = [{"File": copy[0]}, finding(os.path.join(self.copy, "2")), finding(os.path.join(self.copy, "x"))]
        for broken in bad:
            self.assertNotEqual(self.report_on([], [broken]).returncode, 0, broken)
        paths = [os.path.join(self.top, "first.json"), os.path.join(self.top, "gone.json")]
        self.assertNotEqual(self.run_renamed("report", self.names, *paths).returncode, 0)
        with open(os.path.join(self.top, "gone.json"), "w") as f:
            f.write("not json")
        self.assertNotEqual(self.run_renamed("report", self.names, *paths).returncode, 0)

    def test_the_wrong_arguments_are_an_error(self):
        self.assertNotEqual(self.run_renamed().returncode, 0)
        self.assertNotEqual(self.run_renamed("link", self.copy).returncode, 0)
        self.assertNotEqual(self.run_renamed("link", self.copy, self.names).returncode, 0)
        self.assertNotEqual(self.run_renamed("other", "a", "b", "c").returncode, 0)


if __name__ == "__main__":
    unittest.main()
