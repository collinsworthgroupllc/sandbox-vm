"""The characters that display as nothing or as a blank, so they can hide things in text from the VM:
code that runs differently from how it reads (Trojan Source), a name that looks empty, or hidden text
aimed at AI tools (the "tag" characters and variation selectors can spell out anything). clean.py
and export.py share this one list. Each adds its own control characters to EVERY."""

import re

# As in a regex's [...], from here on. Normal text uses these: emoji are built with U+200D, U+FE0E and
# U+FE0F, and U+FEFF is a byte order mark at the start of a file.
NORMAL_TEXT_USES = "\u200d\ufe0e\ufe0f\ufeff"
# Unicode's Default_Ignorable_Code_Point (DerivedCoreProperties.txt, 18.0) without those, plus U+2028,
# U+2029, U+2800 (the braille blank) and U+FFF9-FFFB, which hide text but aren't on Unicode's list.
OTHERS = ("\u00ad\u034f\u061c\u115f\u1160\u17b4\u17b5\u180b-\u180f\u200b\u200c\u200e\u200f"
          "\u2028-\u202e\u2060-\u206f\u2800\u3164\ufe00-\ufe0d\uffa0\ufff0-\ufffb"
          "\U0001bca0-\U0001bca3\U0001d173-\U0001d17a\U000e0000-\U000e0fff")

# What to mark wherever text from the VM is shown
EVERY = NORMAL_TEXT_USES + OTHERS
# What to flag in a file's contents: the same without what normal text uses, except for U+FEFF
# anywhere but the start. Marking one is harmless; a flag that every emoji raises would get ignored.
FLAGGED_IN_FILES = re.compile("[" + OTHERS + "]|(?<=[\\s\\S])\ufeff")
