#!/usr/bin/env python3
"""Every command the host's shell code runs must be one of its own functions, a bash builtin or
keyword, or an external command listed in EXTERNAL below. ShellCheck can't see this: to it, a call to
a function that's gone (renamed, deleted, or mistyped as `wran`) looks like a command it doesn't know,
and that only fails when the line runs, which can be a rare path. The list of external commands also
records what the host code depends on: a new one has to be added there, so none comes in by accident.

This reads the code and runs none of it. A small lexer finds each command position: the start of a
line, after ; & && | || ( { ! and after then, do, else, elif, if, while and until, in a case arm, and
inside $(...), <(...) and backticks, also within double quotes. It skips quoted text, comments,
heredoc bodies (it still reads the $(...) in an unquoted one), arithmetic, ${...}, array literals and
for lists. A command named by a variable or a path is left out, as are the commands that sudo,
timeout and other wrappers run, and a name `command -v` only asks about."""

import os, re, subprocess, unittest

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")


def host_shell_files():
    """The host's shell code: the repo's shell scripts, as tests/shell-files.sh lists them, apart
    from vm/ (which runs in the VM) and tests/."""
    out = subprocess.run(["bash", os.path.join(REPO, "tests", "shell-files.sh")],
                         stdout=subprocess.PIPE, universal_newlines=True, check=True).stdout
    return [os.path.join(REPO, f) for f in out.splitlines() if not f.startswith(("vm/", "tests/"))]


FILES = host_shell_files()

BUILTINS = set("""
    . : [ alias bg bind break builtin caller cd command compgen complete compopt continue declare dirs
    disown echo enable eval exec exit export false fc fg getopts hash help history jobs kill let local
    logout mapfile popd printf pushd pwd read readarray readonly return set shift shopt source suspend
    test times trap true type typeset ulimit umask unalias unset wait
""".split())
KEYWORDS = set("if then else elif fi case esac for select while until do done in function time { } ! [[ ]]".split())
# After these the next word is a command again
LEADS_TO_COMMAND = {"if", "then", "else", "elif", "while", "until", "do", "!", "{", "time"}

# The external commands the host code runs, by name. Add one here when the code starts using it.
EXTERNAL = set("""
    awk basename cat chmod cp curl date dconf dirname dpkg dpkg-query du env find findmnt getconf git
    gitleaks gpgv grep gsettings hdiutil head id ifconfig ip less ln ls mkdir mktemp mountpoint mv open
    osv-scanner pgrep plutil ps python3 readlink rm rmdir route ruby scutil sed semgrep sha256sum
    shasum shellcheck sleep sort ssh ssh-keygen sudo sw_vers sysctl tail tr uname uuidgen virsh
    virt-install vm_stat wc xattr xorriso
""".split())

DEFINITION = re.compile(r"^\s*(?:function\s+)?([a-zA-Z_][a-zA-Z0-9_]*)\s*\(\)\s*\{", re.M)
ASSIGNMENT = re.compile(r"^[A-Za-z_][A-Za-z0-9_]*(\[[^]]*\])?\+?=")
WORD_END = set(" \t\n;&|()<>`")
SUBSTITUTION = re.compile(r"\$\(\s*([A-Za-z_][A-Za-z0-9_-]*)")


def read(path):
    with open(path, errors="replace") as f:
        return f.read()


def skip_balanced(s, i, open_, close):
    """From s[i] just after an opening, returns the index after its matching close."""
    depth = 1
    while i < len(s) and depth:
        if s[i] == "\\":
            i += 2
            continue
        if s.startswith(open_, i):
            depth += 1
            i += len(open_)
            continue
        if s.startswith(close, i):
            depth -= 1
            i += len(close)
            continue
        i += 1
    return i


class Lexer:
    """Finds the commands in shell source, as (name, line) in self.calls."""

    def __init__(self, s):
        self.s, self.n, self.i, self.calls = s, len(s), 0, []
        self.heredocs = []          # pending (delimiter, strip tabs, quoted)

    def line(self, i):
        return self.s.count("\n", 0, i) + 1

    def run(self):
        self.commands(None)
        return self.calls

    def heredoc_bodies(self):
        """At the start of a line after one with <<: skips each pending body."""
        for delim, dash, quoted in self.heredocs:
            while self.i < self.n:
                end = self.s.find("\n", self.i)
                end = self.n if end < 0 else end
                text = self.s[self.i:end]
                if not quoted:
                    for m in SUBSTITUTION.finditer(text):
                        self.calls.append((m.group(1), self.line(self.i)))
                self.i = end + 1
                if (text.lstrip("\t") if dash else text) == delim:
                    break
        self.heredocs = []

    def double_quoted(self):
        """Just after an opening ": up to and past the closing one."""
        s = self.s
        while self.i < self.n:
            c = s[self.i]
            if c == "\\":
                self.i += 2
            elif c == '"':
                self.i += 1
                return
            elif s.startswith("$((", self.i):
                self.i = skip_balanced(s, self.i + 3, "((", "))")
            elif s.startswith("$(", self.i):
                self.i += 2
                self.commands(")")
            elif s.startswith("${", self.i):
                self.i = skip_balanced(s, self.i + 2, "{", "}")
            elif c == "`":
                self.i += 1
                self.commands("`")
            else:
                self.i += 1

    def word(self):
        """Reads a word, quoted parts included; quotes or $ in it make it dynamic. Returns (text,
        dynamic)."""
        s, start, dynamic = self.s, self.i, False
        while self.i < self.n and s[self.i] not in WORD_END:
            if s[self.i] == '"':
                self.i += 1
                self.double_quoted()
                dynamic = True
                continue
            if s[self.i] == "'":
                close = s.find("'", self.i + 1)
                self.i = self.n if close < 0 else close + 1
                dynamic = True
                continue
            if s.startswith("$(", self.i) or s.startswith("${", self.i):
                dynamic = True
                if s.startswith("$((", self.i):
                    self.i = skip_balanced(s, self.i + 3, "((", "))")
                elif s.startswith("$(", self.i):
                    self.i += 2
                    self.commands(")")
                else:
                    self.i = skip_balanced(s, self.i + 2, "{", "}")
                continue
            if s[self.i] == "$":
                dynamic = True
            if s[self.i] == "\\":
                self.i += 1
            self.i += 1
        return s[start:self.i], dynamic

    def commands(self, end):
        """Reads commands until the character end (")" or "`"), or the end of the text."""
        s = self.s
        cmd = True                      # the next word is in command position
        case = []                       # for each open case: "word", "pattern" or "body"
        in_for = False
        after_wrapper = None            # command/builtin/exec: the next word may be a command
        while self.i < self.n:
            c = s[self.i]
            if end and s.startswith(end, self.i):
                if end == ")" and case and case[-1] == "pattern":
                    case[-1] = "body"
                    self.i += 1
                    cmd = True
                    continue
                self.i += len(end)
                return
            if c in " \t":
                self.i += 1
            elif c == "\\" and s.startswith("\\\n", self.i):
                self.i += 2
            elif c == "\n":
                self.i += 1
                if self.heredocs:
                    self.heredoc_bodies()
                if not (case and case[-1] in ("word", "pattern")):
                    cmd = True
            elif c == "#" and (self.i == 0 or s[self.i - 1] in " \t\n;&|()"):
                nl = s.find("\n", self.i)
                self.i = self.n if nl < 0 else nl
            elif c == "`":
                self.i += 1
                self.commands("`")
                cmd = False
            elif s.startswith("((", self.i):
                self.i = skip_balanced(s, self.i + 2, "((", "))")
                cmd = False
            elif c == ";":
                if s.startswith(";;", self.i) or s.startswith(";&", self.i):
                    self.i += 3 if s.startswith(";;&", self.i) else 2
                    if case:
                        case[-1] = "pattern"
                    cmd = False
                else:
                    self.i += 1
                    cmd = True
            elif c in "&|":
                if s.startswith("&>", self.i):
                    self.i += 2
                    self.word()
                    continue
                self.i += 2 if s.startswith(c * 2, self.i) else 1
                cmd = True
            elif c == "(":
                self.i += 1
                if case and case[-1] == "pattern":
                    continue                # a pattern may start with (
                self.commands(")")
                cmd = False
            elif c == ")":
                self.i += 1
                if case and case[-1] == "pattern":
                    case[-1] = "body"
                    cmd = True
                else:
                    cmd = False
            elif c in "<>":
                if s.startswith("<(", self.i) or s.startswith(">(", self.i):
                    self.i += 2
                    self.commands(")")
                    continue
                m = re.compile(r"<<(-?)\s*(['\"]?)([A-Za-z_][A-Za-z0-9_]*)\2").match(s, self.i)
                if m and not s.startswith("<<<", self.i):
                    self.heredocs.append((m.group(3), m.group(1) == "-", bool(m.group(2))))
                    self.i = m.end()
                    continue
                while self.i < self.n and s[self.i] in "<>&|0123456789":
                    self.i += 1
                while self.i < self.n and s[self.i] in " \t":
                    self.i += 1
                if self.i < self.n and s[self.i] == '"':
                    self.i += 1
                    self.double_quoted()
                elif self.i < self.n and s[self.i] == "'":
                    nl = s.find("'", self.i + 1)
                    self.i = self.n if nl < 0 else nl + 1
                else:
                    self.word()
            else:
                start = self.i
                text, dynamic = self.word()
                if self.i == start:         # nothing this loop knows: move on
                    self.i += 1
                    continue
                if case and case[-1] == "word":
                    if text == "in":
                        case[-1] = "pattern"
                    continue
                if case and case[-1] == "pattern":
                    if text == "esac":
                        case.pop()
                        cmd = False
                    continue
                if in_for:
                    if text == "do":
                        in_for = False
                        cmd = True
                    continue
                if not cmd:
                    if after_wrapper and text in ("-v", "-V"):
                        after_wrapper = None        # command -v NAME only asks about NAME
                    elif after_wrapper and not text.startswith("-"):
                        after_wrapper = None
                        self.record(text, dynamic, start)
                    continue
                after_wrapper = None
                if ASSIGNMENT.match(text):
                    # VAR=value: a command may follow; VAR=(...) is an array
                    if text.endswith("=") and self.i < self.n and s[self.i] == "(":
                        self.i = skip_balanced(s, self.i + 1, "(", ")")
                    continue
                if text in LEADS_TO_COMMAND:
                    cmd = True
                    continue
                if text in ("for", "select"):
                    in_for = True
                    cmd = False
                    continue
                if text == "case":
                    case.append("word")
                    cmd = False
                    continue
                if text == "esac" and case:
                    case.pop()
                    cmd = False
                    continue
                if text == "function":
                    self.word()                 # the name being defined
                    continue
                if text == "[[":
                    close = s.find("]]", self.i)
                    self.i = self.n if close < 0 else close + 2
                    cmd = False
                    continue
                if re.match(r"\s*\(\)", s[self.i:self.i + 4]):
                    self.i = s.index(")", self.i) + 1     # NAME() starts a definition
                    continue
                cmd = False
                if text in KEYWORDS:
                    continue
                self.record(text, dynamic, start)
                if text in ("command", "builtin", "exec"):
                    after_wrapper = text
        return

    def record(self, text, dynamic, start):
        if not dynamic and "/" not in text and re.match(r"^([A-Za-z_][A-Za-z0-9_.-]*|[:.])$", text):
            self.calls.append((text, self.line(start)))


def calls_in(text):
    """The names text runs as commands, each with its line number."""
    return Lexer(text).run()


def defined_functions():
    defined = set()
    for path in FILES:
        defined |= set(DEFINITION.findall(read(path)))
    return defined


class ShellCallsTest(unittest.TestCase):
    def test_every_command_is_known(self):
        defined = defined_functions()
        self.assertGreater(len(defined), 100)      # an empty list here would pass everything below
        unknown = []
        for path in FILES:
            for name, number in calls_in(read(path)):
                if name not in defined and name not in BUILTINS and name not in EXTERNAL:
                    unknown.append("%s:%d runs %s" % (os.path.relpath(path, REPO), number, name))
        self.assertEqual(unknown, [], "not a function here, a builtin or in EXTERNAL")

    def test_every_external_command_is_used(self):
        # A name left in EXTERNAL after the code stops using it would hide a missing function of
        # that name later
        used = {name for path in FILES for name, _ in calls_in(read(path))}
        self.assertEqual(sorted(EXTERNAL - used), [])

    def test_no_function_shadows_a_listed_command(self):
        self.assertEqual(sorted(defined_functions() & (EXTERNAL | BUILTINS)), [])

    def names(self, text):
        return [name for name, _ in calls_in(text)]

    def test_the_scan_finds_calls_in_every_position(self):
        text = """
x="$(gone_one "$y")"
    gone_two arg
# gone_three
true && gone_four; true || wran "x"
cat file | indent
if gone_five; then gone_six; else gone_seven; fi
for f in a b c; do gone_eight "$f"; done
case "$x" in
  a|b) gone_nine ;;
  (c) gone_ten "c" ;;
  *) ;;
esac
echo "text: $(gone_eleven) and `gone_twelve`"
while read -r line; do :; done < <(gone_thirteen)
( gone_fourteen )
{ gone_fifteen; }
! gone_sixteen
command gone_seventeen
GNUPGHOME="$dir/gnupg" gone_eighteen --x
LESSOPEN='' LESS=-FRX gone_nineteen
"""
        self.assertEqual(self.names(text), [
            "gone_one", "gone_two", "true", "gone_four", "true", "wran", "cat", "indent", "gone_five",
            "gone_six", "gone_seven", "gone_eight", "gone_nine", "gone_ten", "echo", "gone_eleven",
            "gone_twelve", "read", ":", "gone_thirteen", "gone_fourteen", "gone_fifteen",
            "gone_sixteen", "command", "gone_seventeen", "gone_eighteen", "gone_nineteen"])

    def test_text_that_isnt_a_command_is_left_alone(self):
        text = """
echo "not_a_call; nor | this" 'nor; this_one'
x=1 y=(not_one not_two) z=$(( 3 + 4 ))
[[ $a == not_this ]]
cmd=not_called
python3 -I - <<'PY'
import sys; not_python()
PY
cat <<EOF
text not_text $(real_call)
EOF
f() { :; }
echo ${x:-not_default}
command -v not_called_either
"""
        self.assertEqual(self.names(text), ["echo", "python3", "cat", "real_call", ":", "echo", "command"])


if __name__ == "__main__":
    unittest.main()
