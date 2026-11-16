#!/usr/bin/env python3
"""Tests host/sandbox-git/clean.py, which keeps text from the VM from controlling your terminal."""

import os, runpy, select, shutil, signal, subprocess, sys, tempfile, time, unittest

from invisible_samples import BESIDE, FLAGGED_IN_FILES, NOT_FLAGGED

CLEAN = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "sandbox-git", "clean.py")


def clean(data, *mode):
    run = subprocess.run([sys.executable, "-I", CLEAN] + list(mode), input=data,
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE)
    return run.returncode, run.stdout.decode("utf-8")


class CleanTest(unittest.TestCase):
    def shows(self, data, wanted, *mode):
        self.assertEqual(clean(data, *mode), (0, wanted))

    def test_ordinary_text_is_unchanged(self):
        self.shows("a\tb\ncafé 日本語\n".encode(), "a\tb\ncafé 日本語\n")

    def test_terminal_escapes_are_shown_as_text(self):
        self.shows(b"\x1b[2Jclear", "<U+001B>[2Jclear")
        self.shows(b"\x1b]52;c;aGk=\x07", "<U+001B>]52;c;aGk=<U+0007>")     # writes your clipboard
        self.shows(b"\x1b]0;title\x07", "<U+001B>]0;title<U+0007>")
        self.shows(b"\x1b[6n", "<U+001B>[6n")                                # makes the terminal reply

    def test_the_8_bit_escapes_are_shown_too(self):
        self.shows("\u009b2J".encode(), "<U+009B>2J")
        self.shows("\u009d0;x\u009c".encode(), "<U+009D>0;x<U+009C>")

    def test_a_carriage_return_cant_overwrite_a_line(self):
        self.shows(b"harmless\rEVIL", "harmless<U+000D>EVIL")

    def test_windows_line_endings_become_plain_ones(self):
        self.shows(b"a\r\nb\r\n", "a\nb\n")

    def test_other_control_characters_are_shown(self):
        self.shows(b"\x00\x07\x08\x7f", "<U+0000><U+0007><U+0008><U+007F>")

    def test_every_invisible_character_is_shown(self):
        codes = FLAGGED_IN_FILES + NOT_FLAGGED
        self.shows("".join("a%cb" % code for code in codes).encode(),
                   "".join("a<U+%04X>b" % code for code in codes))

    def test_the_characters_beside_them_arent_touched(self):
        text = "".join(chr(code) for code in BESIDE)
        self.shows(text.encode(), text)

    def test_the_scripts_sharing_the_list_write_nothing_beside_themselves(self):
        for script in ("clean.py", "export.py"):
            with tempfile.TemporaryDirectory() as lib:
                for name in (script, "invisible.py"):
                    shutil.copy(os.path.join(os.path.dirname(CLEAN), name), lib)
                subprocess.run([sys.executable, "-I", os.path.join(lib, script)], input=b"",
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
                self.assertEqual(sorted(os.listdir(lib)), sorted((script, "invisible.py")))

    def test_this_repo_has_none_of_them(self):
        lib = os.path.join(os.path.dirname(CLEAN), "invisible.py")
        flagged = runpy.run_path(lib)["FLAGGED_IN_FILES"]
        repo = os.path.join(os.path.dirname(CLEAN), "..", "..")
        names = subprocess.run(["git", "ls-files", "-z"], cwd=repo, check=True, stdout=subprocess.PIPE)
        found = []
        for name in names.stdout.decode().split("\0")[:-1]:
            with open(os.path.join(repo, name), "rb") as f:
                if flagged.search(f.read().decode("utf-8", "replace")):
                    found.append(name)
        self.assertEqual(found, [])

    def test_the_list_cant_come_from_where_its_run(self):
        with tempfile.TemporaryDirectory() as here:
            with open(os.path.join(here, "invisible.py"), "w") as f:
                f.write("raise SystemExit('the wrong list')\n")
            run = subprocess.run([sys.executable, "-I", CLEAN], input="a\u3164b".encode(), cwd=here,
                                 env=dict(os.environ, PYTHONPATH=here),
                                 stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        self.assertEqual((run.returncode, run.stdout), (0, b"a<U+3164>b"))

    def test_invalid_utf8_becomes_the_replacement_character(self):
        self.shows(b"a\xffb", "a�b")

    def test_strip_color_drops_color_and_cursor_codes(self):
        self.shows(b"\x1b[31mred\x1b[0m", "red", "strip-color")
        self.shows(b"\x1b[2Jtext", "text", "strip-color")

    def test_strip_color_still_shows_what_it_doesnt_drop(self):
        self.shows(b"\x1b]52;c;aGk=\x07x", "<U+001B>]52;c;aGk=<U+0007>x", "strip-color")
        self.shows("\u202ex".encode(), "<U+202E>x", "strip-color")

    def test_diff_color_marks_hidden_characters_and_colors_lines(self):
        status, out = clean(b"+added\x1b[2J\n-removed\n@@ -1 +1 @@\n context\n", "diff-color")
        self.assertEqual(status, 0)
        lines = out.split("\n")
        self.assertEqual(lines[0], "\x1b[32m+added\x1b[7m<U+001B>\x1b[27m[2J\x1b[0m")
        self.assertEqual(lines[1], "\x1b[31m-removed\x1b[0m")
        self.assertEqual(lines[2], "\x1b[36m@@ -1 +1 @@\x1b[0m")
        self.assertEqual(lines[3], " context")

    def test_a_reader_that_stops_early_isnt_an_error(self):
        run = subprocess.Popen([sys.executable, "-I", CLEAN], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        run.stdout.close()
        run.stdin.write(b"line\n" * 200000)
        run.stdin.close()
        errors = run.stderr.read()
        run.stderr.close()
        self.assertEqual(run.wait(), 0)
        self.assertEqual(errors, b"")


class StreamTest(unittest.TestCase):
    """clean.py stream: text is passed on as it arrives."""

    def scratch(self):
        folder = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, folder)
        return folder

    def start(self):
        run = subprocess.Popen([sys.executable, "-I", CLEAN, "stream"], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, bufsize=0)
        self.addCleanup(run.stdout.close)
        return run

    def chunks(self, *data):
        run = self.start()
        for chunk in data:
            run.stdin.write(chunk)
            time.sleep(0.05)
        run.stdin.close()
        out = run.stdout.read().decode("utf-8")
        self.assertEqual(run.wait(), 0)
        return out

    def test_a_prompt_shows_before_its_line_ends(self):
        run = self.start()
        run.stdin.write(b"Password: ")
        ready, _, _ = select.select([run.stdout], [], [], 5)
        self.assertTrue(ready, "the prompt didn't arrive")
        self.assertEqual(os.read(run.stdout.fileno(), 100), b"Password: ")
        run.stdin.close()
        self.assertEqual(run.wait(), 0)

    def test_color_and_line_endings_cut_in_two(self):
        self.assertEqual(self.chunks(b"\x1b[3", b"1mFAIL\x1b[0m\r", b"\n"), "FAIL\n")

    def test_a_character_cut_in_two(self):
        self.assertEqual(self.chunks("caf\u00e9".encode()[:4], "caf\u00e9".encode()[4:]), "caf\u00e9")

    def test_sudo_erasing_its_password_stars_prints_nothing(self):
        erase = b"\x08 \x08" * 3
        self.assertEqual(self.chunks(b"Password: ***" + erase + b"\n"), "Password: ***\n")
        self.assertEqual(self.chunks(b"***\x08", b" ", b"\x08\n"), "***\n")

    def test_control_characters_are_shown_as_text(self):
        self.assertEqual(self.chunks(b"\x1b]0;title\x07"), "<U+001B>]0;title<U+0007>")

    def test_an_escape_that_never_ends_is_shown_as_text(self):
        self.assertEqual(self.chunks(b"a\x1b["), "a<U+001B>[")

    def test_a_raw_terminal_gets_crlf_and_the_log_gets_lf(self):
        log = os.path.join(self.scratch(), "log")
        run = subprocess.run([sys.executable, "-I", CLEAN, "stream-raw", log],
                             input=b"\x1b[32mPASS\x1b[0m one\r\ntwo\r\n", stdout=subprocess.PIPE)
        self.assertEqual(run.stdout, b"PASS one\r\ntwo\r\n")
        with open(log, "rb") as saved:
            self.assertEqual(saved.read(), b"PASS one\ntwo\n")

    def test_the_log_has_a_limit(self):
        log = os.path.join(self.scratch(), "log")
        run = subprocess.run([sys.executable, "-I", CLEAN, "stream", log],
                             input=b"x" * (20 * 1024 * 1024), stdout=subprocess.PIPE)
        self.assertEqual(run.returncode, 0)
        self.assertIn(b"so the rest is ignored", run.stdout[-100:])
        self.assertLess(os.path.getsize(log), 17 * 1024 * 1024)

    def test_ctrl_c_prints_no_traceback(self):
        run = subprocess.Popen([sys.executable, "-I", CLEAN, "stream"], stdin=subprocess.PIPE,
                               stdout=subprocess.PIPE, stderr=subprocess.PIPE)
        run.stdin.write(b"up\n")
        run.stdin.flush()
        run.stdout.read(3)
        run.send_signal(signal.SIGINT)
        err = run.stderr.read()
        run.stdin.close()
        run.stdout.close()
        run.stderr.close()
        self.assertEqual((run.wait(), err), (-signal.SIGINT, b""))

    def test_endless_input_is_not_held_back(self):
        run = self.start()
        run.stdin.write(b"\x1b[" + b"1" * 1000)
        ready, _, _ = select.select([run.stdout], [], [], 5)
        self.assertTrue(ready, "the text was held back")
        run.stdin.close()
        run.stdout.read()
        self.assertEqual(run.wait(), 0)


if __name__ == "__main__":
    unittest.main()
