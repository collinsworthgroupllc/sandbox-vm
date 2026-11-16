#!/usr/bin/env python3
"""The docs' links have to lead somewhere, and to what they say. Every relative link must point to a
file that exists, every #anchor to a heading that does, and a label that names a document to that one.
This reads the docs and needs no network, so links to websites aren't checked."""

import glob, os, re, shutil, tempfile, unittest

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
# About the number of links today. Far fewer means the search below has stopped finding them.
AT_LEAST = 350
# A path to a sandbox-vm folder in a home folder. Two are right: ~/sandbox-vm, where the README
# clones the repo, and ~/.cache/sandbox-vm, setup.sh's cache. A command that uses another clone path
# fails for whoever copies it.
HOME_PATH = re.compile(r"(?:~|\$HOME|\$\{HOME\}|/home/[^/\s]+|/Users/[^/\s]+)((?:/[^/\s`'\"]+)*?)"
                       r"/sandbox-vm(?![\w.-])")
RIGHT_FOLDERS = ("", "/.cache")

FENCE = re.compile(r"^ *(`{3,}|~{3,})")
HEADING = re.compile(r"^#{1,6} +(.*?) *$", re.M)
# The label may wrap onto the next line, which the docs' line width makes common
LINK = re.compile(r"\[([^\[\]]*)\]\(([^()\s]+)[^()]*\)")
CODE_SPAN = re.compile(r"(?<!`)(`+)(?!`).+?(?<!`)\1(?!`)")
# A label that is a document's name: tools.md, docs/tools.md. A script's name is fine on a link to
# the section about that script.
FILE_LABEL = re.compile(r"^`?([\w./-]+\.md)`?$")


def without_code_blocks(text):
    """The text with code blocks blanked, so that line numbers stay right."""
    lines, fence = [], None
    for line in text.split("\n"):
        match = FENCE.match(line)
        if fence is None:
            if match:
                fence = match.group(1)
            lines.append("" if match else line)
            continue
        if match and match.group(1)[0] == fence[0] and len(match.group(1)) >= len(fence):
            fence = None
        lines.append("")
    return "\n".join(lines)


def anchors_of(text):
    """The anchors GitHub gives a document's headings. A repeated heading gets -1, -2 and so on."""
    seen, found = {}, set()
    for heading in HEADING.findall(without_code_blocks(text)):
        heading = re.sub(r"\[([^\]]*)\]\([^)]*\)", r"\1", heading)
        slug = re.sub(r"[^\w\- ]", "", heading.lower()).replace(" ", "-")
        count = seen.get(slug, 0)
        seen[slug] = count + 1
        found.add("%s-%d" % (slug, count) if count else slug)
    return found


def links_in(text):
    """Each relative link in a document, as (line number, label, path, anchor)."""
    text = without_code_blocks(text)
    code = [match.span() for match in CODE_SPAN.finditer(text)]
    for match in LINK.finditer(text):
        target = match.group(2)
        if re.match(r"[a-z][a-z+.-]*:", target) or any(a <= match.start() < b for a, b in code):
            continue
        path, _, anchor = target.partition("#")
        yield text.count("\n", 0, match.start()) + 1, " ".join(match.group(1).split()), path, anchor


def problems_in(doc, root):
    """What's wrong with one document's links, and how many it has. Each path is relative to root."""
    with open(os.path.join(root, doc)) as f:
        text = f.read()
    problems, count = [], 0
    for line, label, path, anchor in links_in(text):
        count += 1
        where = "%s:%d: [%s](%s%s)" % (doc, line, label, path, "#" + anchor if anchor else "")
        target = os.path.normpath(os.path.join(root, os.path.dirname(doc), path or os.path.basename(doc)))
        if not os.path.exists(target):
            problems.append(where + ": no such file")
            continue
        if anchor:
            with open(target) as f:
                if anchor not in anchors_of(f.read()):
                    problems.append(where + ": no such heading")
        named = FILE_LABEL.match(label)
        if named and os.path.basename(named.group(1)) != os.path.basename(target):
            problems.append(where + ": the label names another file")
    return problems, count


def other_clone_paths(text):
    """The numbers of the lines that use a clone path other than ~/sandbox-vm."""
    return [n for n, line in enumerate(text.split("\n"), 1)
            if any(m.group(1) not in RIGHT_FOLDERS for m in HOME_PATH.finditer(line))]


def documents(root):
    names = glob.glob(os.path.join(root, "*.md")) + glob.glob(os.path.join(root, "docs", "*.md"))
    return sorted(os.path.relpath(name, root) for name in names)


class DocLinksTest(unittest.TestCase):
    def test_the_docs(self):
        problems, count = [], 0
        for doc in documents(REPO):
            found, links = problems_in(doc, REPO)
            problems += found
            count += links
        self.assertGreaterEqual(count, AT_LEAST)
        self.assertEqual(problems, [])

    def test_commands_use_the_clone_path_the_readme_gives(self):
        found = []
        for doc in documents(REPO):
            with open(os.path.join(REPO, doc)) as f:
                found += ["%s:%d" % (doc, n) for n in other_clone_paths(f.read())]
        self.assertEqual(found, [])


class CheckerTest(unittest.TestCase):
    def setUp(self):
        self.root = tempfile.mkdtemp()
        self.addCleanup(shutil.rmtree, self.root)
        self.write("other.md", "# Some heading\n\n## Repeated, with `code`!\n\n## Repeated, with `code`!\n")

    def write(self, name, text):
        with open(os.path.join(self.root, name), "w") as f:
            f.write(text)

    def problems(self, text):
        self.write("doc.md", text)
        return problems_in("doc.md", self.root)[0]

    def test_a_good_link_passes(self):
        self.assertEqual(self.problems("[other.md](other.md#some-heading) and [here](#top)\n\n# Top\n"), [])

    def test_a_missing_file_is_caught(self):
        self.assertIn("no such file", self.problems("[gone](gone.md)\n")[0])

    def test_a_missing_heading_is_caught(self):
        self.assertIn("no such heading", self.problems("[other.md](other.md#not-there)\n")[0])
        self.assertIn("no such heading", self.problems("[here](#not-there)\n")[0])

    def test_a_label_naming_another_file_is_caught(self):
        for label in ("other2.md", "docs/other2.md", "`other2.md`"):
            self.assertIn("names another file", self.problems("[%s](other.md)\n" % label)[0])

    def test_a_scripts_name_may_link_to_its_docs(self):
        self.assertEqual(self.problems("[setup.sh](other.md#some-heading)\n"), [])

    def test_a_label_on_a_link_within_the_document_is_compared_to_that_document(self):
        self.assertIn("names another file", self.problems("[other.md](#top)\n\n# Top\n")[0])

    def test_the_line_is_right_after_a_code_block(self):
        self.assertIn("doc.md:5:", self.problems("```sh\none\ntwo\n```\n[gone](gone.md)\n")[0])

    def test_a_label_that_wraps_is_read(self):
        self.assertIn("no such file", self.problems("a [long\nlabel](gone.md)\n")[0])

    def test_code_isnt_a_link(self):
        self.assertEqual(self.problems("```\n[a](gone.md)\n```\n\n`[b](gone.md)` and ``[c](gone.md)``\n"), [])

    def test_a_link_with_code_in_its_label_is_a_link(self):
        self.assertIn("no such file", self.problems("[`--flag`](gone.md)\n")[0])

    def test_websites_are_skipped(self):
        self.assertEqual(self.problems("[a](https://example.com/gone) [b](mailto:a@example.com)\n"), [])

    def test_repeated_headings_get_numbers(self):
        text = "[a](other.md#repeated-with-code)\n[b](other.md#repeated-with-code-1)\n"
        self.assertEqual(self.problems(text), [])
        self.assertIn("no such heading", self.problems("[a](other.md#repeated-with-code-2)\n")[0])

    def test_a_heading_with_a_link_uses_its_label(self):
        self.write("other.md", "# See [the guide](guide.md) first\n")
        self.assertEqual(self.problems("[a](other.md#see-the-guide-first)\n"), [])

    def test_a_heading_in_a_code_block_isnt_a_heading(self):
        self.write("other.md", "```sh\n# just a comment\n```\n")
        self.assertIn("no such heading", self.problems("[a](other.md#just-a-comment)\n")[0])

    def test_a_clone_path_other_than_the_readmes_is_caught(self):
        for path in ("~/development/sandbox-vm", "~/src/sandbox-vm/setup.sh", "$HOME/code/sandbox-vm",
                     "${HOME}/x/sandbox-vm", "/home/me/git/sandbox-vm/", "/Users/me/dev/sandbox-vm`"):
            with self.subTest(path):
                self.assertEqual(other_clone_paths("text\ncd %s\n" % path), [2])

    def test_the_readmes_clone_path_and_other_folders_pass(self):
        for path in ("~/sandbox-vm", "~/sandbox-vm/setup.sh", "/home/me/sandbox-vm/vm.conf.example",
                     "/Users/me/sandbox-vm", "~/.cache/sandbox-vm/", "/usr/local/lib/sandbox-vm/",
                     "/var/cache/sandbox-vm", "~/.ssh/sandbox-vm_ed25519"):
            with self.subTest(path):
                self.assertEqual(other_clone_paths("cd %s\n" % path), [])


if __name__ == "__main__":
    unittest.main()
