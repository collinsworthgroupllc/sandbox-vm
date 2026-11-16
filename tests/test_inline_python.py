#!/usr/bin/env python3
"""Python inside the shell scripts gets the same syntax check as .py files, against macOS's Python 3.9.
tests/check.sh reads only .py files, and a syntax error in here shows only when that line runs, which
can be during a VM's install. This reads the scripts and runs none of the Python, so it covers vm/ too.
"""

import ast, glob, os, re, unittest

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
# The Python that's found today. Fewer means the search below has stopped finding some of it.
AT_LEAST = 16

# python3 ... <<'PY' ... PY
HEREDOC = re.compile(r"python3[^\n]*<<'?([A-Z_]+)'?\n(.*?)^\1$", re.S | re.M)
# NAME_PY_THING=' ... ', run later with -c "$NAME_PY_THING"
VARIABLE = re.compile(r"^\s*(?:local\s+)?[A-Z_]*PY[A-Z_]*='\n(.*?)^'", re.S | re.M)
# python3 ... -c ' ... '
COMMAND = re.compile(r"python3[^\n]* -c '(.*?)'", re.S)


def shell_files():
    names = [os.path.join(REPO, n) for n in ("setup.sh", "sandbox-git", "vulnerability-scanning.sh",
                                             "vm/agent-net", "vm/firstrun/sb-firstrun")]
    for pattern in ("host/*.sh", "host/*/*.sh", "vm/*.sh", "vm/firstrun/*.sh", "tests/*.sh"):
        names += glob.glob(os.path.join(REPO, pattern))
    return sorted(set(names))


def snippets_in(text):
    """Each piece of Python in a shell script's text, as (line number, code)."""
    for pattern, group in ((HEREDOC, 2), (VARIABLE, 1), (COMMAND, 1)):
        for match in pattern.finditer(text):
            yield text.count("\n", 0, match.start()) + 1, match.group(group)


def all_snippets():
    found = []
    for path in shell_files():
        with open(path, errors="replace") as f:
            text = f.read()
        found += [(os.path.relpath(path, REPO), line, code) for line, code in snippets_in(text)]
    return found


def syntax_error(code):
    try:
        ast.parse(code, feature_version=(3, 9))
    except SyntaxError as error:
        return "%s (line %s of the snippet)" % (error.msg, error.lineno)
    return None


class InlinePythonTest(unittest.TestCase):
    def test_it_all_reads_as_python_3_9(self):
        found = all_snippets()
        self.assertGreaterEqual(len(found), AT_LEAST)
        problems = ["%s:%d: %s" % (path, line, syntax_error(code)) for path, line, code in found
                    if syntax_error(code)]
        self.assertEqual(problems, [])

    def test_each_form_is_found(self):
        text = """
python3 -I - "$1" <<'PY'
one = 1
PY
LINUX_PY_THING='
two = 2
'
    python3 -I -c '
three = 3
' "$1"
"""
        self.assertEqual(sorted(code.strip() for _, code in snippets_in(text)),
                         ["one = 1", "three = 3", "two = 2"])

    def test_a_syntax_error_is_caught(self):
        self.assertIsNotNone(syntax_error("def broken(:\n    pass\n"))

    def test_newer_syntax_than_3_9_is_caught(self):
        self.assertIsNotNone(syntax_error("match x:\n    case 1:\n        pass\n"))


if __name__ == "__main__":
    unittest.main()
