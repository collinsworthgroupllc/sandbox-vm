#!/usr/bin/env python3
"""Cleans text that came from the VM so it can't control the terminal: invalid UTF-8 becomes U+FFFD,
CRLF becomes LF, and every other control character and every invisible or bidirectional Unicode
character (the list is in invisible.py) is shown as <U+XXXX>.
Modes: strip-color (drop scanners' own color codes first), diff-color (also color a diff and
highlight the <U+XXXX> marks; for a terminal), stream [LOG] (as strip-color, but it passes text on
as it arrives, so a password prompt shows before its line ends, drops the backspaces sudo erases its
password stars with, and also writes it to LOG, up to a limit), stream-raw [LOG] (the same for a terminal in raw mode, as ssh -tt leaves it, where a line must
end in CRLF; LOG still gets LF).
"""

import codecs, os, re, signal, sys
sys.dont_write_bytecode = True                                      # nothing beside these scripts
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))     # -I leaves their folder out
from invisible import EVERY

mode = sys.argv[1] if len(sys.argv) > 1 else ""
COLOR = "\x1b\\[[0-9;?]*[ -/]*[@-~]"
ERASE = "\x08 \x08"
hidden = re.compile("[\x00-\x08\x0b-\x1f\x7f-\x9f" + EVERY + "]")
# Far more than any real run prints: this stops the VM from filling the host's disk
STREAM_LIMIT = 16 * 1024 * 1024


def write(text):
    try:
        sys.stdout.buffer.write(text.encode("utf-8", "replace"))
        sys.stdout.buffer.flush()
    except BrokenPipeError:
        # The reader stopped early (head, or q in less). Not an error: without this, the traceback
        # and exit status 1 would stop sandbox-git (set -e, pipefail) halfway through a report.
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())


if mode in ("stream", "stream-raw"):
    signal.signal(signal.SIGINT, signal.SIG_DFL)        # Ctrl+C just ends it, with no traceback
    log = open(sys.argv[2], "wb") if len(sys.argv) > 2 else None

    def show(text):
        if log:
            log.write(text.encode("utf-8", "replace"))
            log.flush()
        write(text.replace("\n", "\r\n") if mode == "stream-raw" else text)

    total = 0
    decoder = codecs.getincrementaldecoder("utf-8")("replace")
    # What a read can cut in two. The limits keep endless input from being held back forever.
    unfinished = re.compile("(\r|\x08 ?|\x1b(\\[[0-9;?]{0,32}[ -/]{0,8})?)\\Z")
    held = ""
    while True:
        data = os.read(0, 65536)
        total += len(data)
        text = held + decoder.decode(data, not data)
        held = ""
        cut = unfinished.search(text) if data else None
        if cut:
            held, text = text[cut.start():], text[:cut.start()]
        text = re.sub(COLOR, "", text.replace("\r\n", "\n").replace(ERASE, ""))
        show(hidden.sub(lambda m: "<U+%04X>" % ord(m.group()), text))
        if not data:
            sys.exit(0)
        if total > STREAM_LIMIT:
            show("\n[The VM printed too much, so the rest is ignored.]\n")
            sys.exit(0)

# No mode: line by line, so a big diff (fetch's diff.txt) isn't held in memory whole. A newline byte
# is never part of a UTF-8 character, so decoding each line on its own is the same as the whole.
# If the reader stops early, the rest is still read (to nowhere), so the writer before clean ends
# normally, as with the other modes.
if mode == "":
    out = sys.stdout.buffer
    for raw in sys.stdin.buffer:
        line = raw.decode("utf-8", "replace").replace("\r\n", "\n")
        try:
            out.write(hidden.sub(lambda m: "<U+%04X>" % ord(m.group()), line).encode("utf-8", "replace"))
        except BrokenPipeError:
            os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
    try:
        out.flush()
    except BrokenPipeError:
        os.dup2(os.open(os.devnull, os.O_WRONLY), sys.stdout.fileno())
    sys.exit(0)

text = sys.stdin.buffer.read().decode("utf-8", "replace").replace("\r\n", "\n")
if mode == "strip-color":
    text = re.sub(COLOR, "", text)
if mode == "diff-color":
    text = hidden.sub(lambda m: "\x1b[7m<U+%04X>\x1b[27m" % ord(m.group()), text)
    colors = (("diff --git", "\x1b[1m"), ("+++", "\x1b[1m"), ("---", "\x1b[1m"),
              ("@@", "\x1b[36m"), ("+", "\x1b[32m"), ("-", "\x1b[31m"))
    lines = []
    for line in text.split("\n"):
        for prefix, color in colors:
            if line.startswith(prefix):
                line = color + line + "\x1b[0m"
                break
        lines.append(line)
    text = "\n".join(lines)
else:
    text = hidden.sub(lambda m: "<U+%04X>" % ord(m.group()), text)
write(text)
