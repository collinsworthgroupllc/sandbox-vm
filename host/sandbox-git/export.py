#!/usr/bin/env python3
"""Usage: python3 -I export.py FILES_DIR LEFT_OUT_DIR COMMIT CHANGES_FILE REPORT_FILE SCRIPTS_FILE UNCHANGED_FILE
Writes every file of COMMIT into FILES_DIR/tree as raw blob contents (mode 0644, no symlinks, no
submodules, no unsafe names), except the ignore and scanner-settings files (LEFT_OUT), which go to
LEFT_OUT_DIR with their real paths instead: every scanner reads FILES_DIR, and only gitleaks' second
scan reads LEFT_OUT_DIR, with each file under a number (renamed.py), so their contents are scanned
but never obeyed. Also writes a review of the changed paths (CHANGES_FILE: git diff-tree
--name-status -z output) into REPORT_FILE, and the copied .sh and .bash files, for shellcheck, into
SCRIPTS_FILE (NUL-separated, relative to FILES_DIR's parent). The copied files CHANGES_FILE doesn't
list go into UNCHANGED_FILE, the same way: scan-summary.py shows what the scanners find in them apart.
Prints "COPIED LEFT_OUT COLLISIONS".
Exit 0: nothing flagged; 2: something flagged; 3: unsafe file names, or files that couldn't be
copied (so weren't scanned).
"""

import fnmatch, os, re, subprocess, sys, unicodedata
sys.dont_write_bytecode = True                                      # nothing beside these scripts
sys.path.insert(0, os.path.dirname(os.path.realpath(__file__)))     # -I leaves their folder out
from invisible import EVERY, FLAGGED_IN_FILES

files_dir, left_out_dir, commit, changes_path, report_path, scripts_path, unchanged_path = sys.argv[1:8]
files_dir, left_out_dir = os.fsencode(files_dir), os.fsencode(left_out_dir)
tree_dir = os.path.join(files_dir, b"tree")
os.makedirs(left_out_dir, 0o755, exist_ok=True)


def folded(name):
    """A name from the VM (bytes) the way Mac and Windows disks compare names: in any case, and
    with the letters they treat as plain ones made plain. A Mac opens .\u017femgrepignore (with a
    long s) as .semgrepignore, and .gitlea\u212as.toml (with a Kelvin sign) as .gitleaks.toml. A
    Windows disk treats a dotless \u0131 as i. Matched this way on every host, as the repo may end up
    on one of these disks later."""
    text = name.decode("utf-8", "replace")
    if text.isascii():
        return text.lower()
    return unicodedata.normalize("NFD", unicodedata.normalize("NFD", text).upper().casefold())


# Files the scanners read their ignore lists and settings from: kept out of FILES_DIR, so the VM
# can't use them to hide files or findings, and in LEFT_OUT_DIR, so gitleaks still reads their
# contents. Each is also flagged as a scanner setting (below). Matched as folded() names.
LEFT_OUT = {".gitignore", ".ignore", ".gitleaks.toml", ".gitleaksignore", ".semgrepignore",
            "osv-scanner.toml", ".shellcheckrc", "shellcheckrc"}

# Changed paths that deserve a look, by what they can do. Matched as folded() names: a folder name
# matches anywhere in the path, a file-name pattern matches the last part.
CATEGORIES = [
    ("CI and repository automation (runs on your hosting service, with its secrets)",
     {".github", ".gitlab", ".circleci", ".buildkite", ".azure-pipelines", ".gitea", ".forgejo",
      ".woodpecker"},
     [".gitlab-ci.yml", "jenkinsfile*", "azure-pipelines*.yml", ".travis.yml",
      "bitbucket-pipelines.yml", ".drone.yml", ".woodpecker.yml", "cloudbuild.yaml", "appveyor.yml",
      "codeowners"]),
    ("git hooks and settings (filters such as Git LFS run on checkout; submodules clone other URLs)",
     {".husky", ".githooks", ".git-hooks", ".hooks"},
     [".gitattributes", ".gitmodules", ".lfsconfig", ".pre-commit-config.yaml",
      ".pre-commit-hooks.yaml", "lefthook*.yml", "lefthook*.yaml", ".lefthook*.yml",
      ".lefthook*.yaml"]),
    ("editor, shell and AI-tool settings (can run commands, or steer an AI agent, on this host)",
     {".vscode", ".idea", ".devcontainer", ".claude", ".cursor", ".codex", ".gemini", ".grok", ".zed",
      ".fleet", ".continue", ".windsurf", ".clinerules", ".roo", ".kiro", ".junie", ".amazonq",
      ".opencode"},
     [".envrc", ".env", ".env.*", "mise.toml", ".mise.toml", ".tool-versions", ".nvmrc",
      ".node-version", ".python-version", ".ruby-version", ".sdkmanrc", ".devcontainer.json",
      "*.code-workspace", "claude.md", "agents.md", "gemini.md", ".cursorrules", ".windsurfrules",
      ".clinerules", ".mcp.json", "copilot-instructions.md", ".aider*", ".goosehints", ".rules",
      "opencode.json"]),
    ("dependencies and build files (installing or building runs code they name)",
     {".cargo", ".mvn", "gradle", ".yarn"},
     ["package.json", "package-lock.json", "npm-shrinkwrap.json", "yarn.lock", "pnpm-lock.yaml",
      "pnpm-workspace.yaml", ".pnpmfile.cjs", "bun.lock", "bun.lockb", ".npmrc", ".yarnrc",
      ".yarnrc.yml", "requirements*.txt", "constraints*.txt", "setup.py", "setup.cfg",
      "pyproject.toml", "pipfile", "pipfile.lock", "poetry.lock", "uv.lock", "pip.conf", "tox.ini",
      "noxfile.py", "conftest.py", "*.pth", "gemfile", "gemfile.lock", "*.gemspec", "rakefile",
      "go.mod", "go.sum", "go.work", "cargo.toml", "cargo.lock", "build.rs", "pom.xml",
      "build.gradle", "build.gradle.kts", "settings.gradle", "settings.gradle.kts",
      "gradle.properties", "gradlew", "gradlew.bat", "mvnw", "mvnw.cmd", "composer.json",
      "composer.lock", "*.csproj", "*.fsproj", "*.vbproj", "*.sln", "directory.build.*",
      "nuget.config", "packages.config", "podfile", "podfile.lock", "package.swift",
      "package.resolved", "mix.exs", "mix.lock", "deno.json", "deno.jsonc", "deno.lock",
      "vcpkg.json", "conanfile.*", "flake.nix", "flake.lock", "default.nix", "shell.nix",
      "dockerfile*", "*.dockerfile", "containerfile*", "docker-compose*.yml", "docker-compose*.yaml",
      "compose*.yml", "compose*.yaml", "makefile", "gnumakefile", "*.mk", "cmakelists.txt",
      "*.cmake", "meson.build", "configure", "configure.ac", "taskfile.yml", "taskfile.yaml",
      "justfile", ".justfile",
      # JavaScript tool configs are code: editor extensions (ESLint, Prettier) run them on open.
      "*.config.js", "*.config.cjs", "*.config.mjs", "*.config.ts", "*.config.cts",
      "*.config.mts", ".eslintrc*", ".prettierrc*", ".babelrc*", "gulpfile.*", "gruntfile.*"]),
    ("scripts",
     {"scripts", "script", "bin"},
     ["*.sh", "*.bash", "*.zsh", "*.fish", "*.ps1", "*.psm1", "*.bat", "*.cmd", "*.command",
      "*.vbs"]),
    ("scanner settings (could hide files or findings from scans you run later)",
     {".semgrep"},
     sorted(LEFT_OUT) + [".semgrep.yml", ".semgrep.yaml"]),
]
UNSAFE = ("UNSAFE FILE NAMES, not copied: git refuses to check these out and only a crafted commit"
          " has them. Treat the VM as compromised")
UNCOPYABLE = ("NOT SCANNED: files this host couldn't write (a name too long, or not UTF-8 on a Mac,"
              " or a file too large); read them with git show")
NESTED_REPO = ("git repositories inside the project: a folder with a HEAD file, which git can use as"
               " its own repo. A git command run in it reads its config, which can name a program to"
               " run (core.fsmonitor, core.hooksPath). Read the config before you merge, and set"
               " safe.bareRepository=explicit (git-sync.md)")
SUBMODULE = "submodules (git submodule update would fetch code from the URL in .gitmodules)"
SYMLINK = "symbolic links (not copied; a link can point at files outside the repo)"
EXECUTABLE = "executable files (copied without execute permission)"
BINARY = ("binary files, or files git calls binary for one NUL byte (sandbox-git diff shows their"
          " bytes; find out why they're there)")
HIDDEN = ("hidden Unicode characters (can make code run differently from how it reads, or hide"
          " instructions for AI tools)")
SUPPRESSED = "scanner suppression comments (gitleaks:allow, nosemgrep, shellcheck disable)"
COLLISION = "names that clash on this file system (e.g. A.txt and a.txt on a Mac); copied apart"

# The files shellcheck checks, by name.
SHELL_SCRIPTS = (b".sh", b".bash")
SUPPRESS_RE = re.compile(rb"gitleaks:allow|\bnosem(?:grep)?\b|#[ \t]*shellcheck[ \t][^\n]*disable=")
SHOW_RE = re.compile("[\x00-\x1f\x7f-\x9f" + EVERY + "]")


def shown(raw):
    """A path or link target from the VM as safe, readable text."""
    return SHOW_RE.sub(lambda m: "<U+%04X>" % ord(m.group()), raw.decode("utf-8", "replace"))


def unsafe(path):
    """True for names git itself refuses to check out: '.', '..', empty parts, and .git in any
    spelling a case-insensitive Mac or Windows file system treats as .git."""
    for part in path.split(b"/"):
        if part in (b"", b".", b".."):
            return True
        plain = bytes(c for c in part if c < 0x80).lower().rstrip(b". ")
        if plain in (b".git", b"git~1"):
            return True
    return False


def category(path):
    parts = [folded(part) for part in path.split(b"/")]
    for label, dirs, names in CATEGORIES:
        if any(d in dirs for d in parts[:-1]) or any(fnmatch.fnmatchcase(parts[-1], n) for n in names):
            return label
    return None


def points_outside(path, target):
    if target.startswith(b"/"):
        return True
    joined = os.path.normpath(os.path.join(os.path.dirname(path), target))
    return joined == b".." or joined.startswith(b"../")


# The report lists the most serious kinds first.
ORDER = ([UNSAFE, UNCOPYABLE, NESTED_REPO] + [c[0] for c in CATEGORIES]
         + [SYMLINK, SUBMODULE, EXECUTABLE, BINARY, HIDDEN, SUPPRESSED, COLLISION])
flags = {}


def flag(label, status, path, detail=""):
    flags.setdefault(label, []).append("%s %s%s" % (status or " ", shown(path), "   " + detail if detail else ""))


# Changed paths: "STATUS\0PATH\0" pairs (A added, M modified, D deleted, T type changed).
raw = open(changes_path, "rb").read().split(b"\0")
changed = {raw[i + 1]: raw[i][:1].decode() for i in range(0, len(raw) - 1, 2)}
for path, status in changed.items():
    if status == "D" and category(path):
        flag(category(path), "D", path, "(deleted)")

listing = subprocess.run(["git", "ls-tree", "-r", "-z", "--full-tree", commit],
                         stdout=subprocess.PIPE, check=True).stdout
cat = subprocess.Popen(["git", "cat-file", "--batch"], stdin=subprocess.PIPE, stdout=subprocess.PIPE)


def blob(oid):
    """The raw contents of a blob: no filters, no attributes, nothing converted."""
    cat.stdin.write(oid + b"\n")
    cat.stdin.flush()
    header = cat.stdout.readline().split()
    if len(header) != 3 or header[1] != b"blob":
        sys.exit("git cat-file returned something unexpected for " + oid.decode())
    data = cat.stdout.read(int(header[2]))
    cat.stdout.read(1)
    return data


def create(dest):
    os.makedirs(os.path.dirname(dest), 0o755, exist_ok=True)
    flags_ = os.O_WRONLY | os.O_CREAT | os.O_EXCL | getattr(os, "O_NOFOLLOW", 0)
    return os.open(dest, flags_, 0o644)


def place(top, apart, path, status, data):
    """Writes data as top/path. If another file already has that name there, e.g. A.txt and a.txt
    on a case-insensitive disk, it goes apart, in apart/collision-N/path, so the scanners still see
    it. Returns where it went, or None (flagged) if this file system can't store the name, or the
    file can't be written: fetch runs this under the file size limit (limit_file_size in
    vm-ssh.sh), so a file past it fails with "File too large"."""
    global collisions
    where = os.path.join(top, path)
    try:
        fd = create(where)
    except OSError:
        where = os.path.join(apart, b"collision-%d" % (collisions + 1), path)
        try:
            fd = create(where)
        except OSError as e:
            flag(UNCOPYABLE, status, path, "(%s)" % e.strerror)
            return None
        collisions += 1
        flag(COLLISION, status, path,
             "copied to " + shown(os.path.relpath(where, os.path.dirname(files_dir))))
    try:
        with os.fdopen(fd, "wb") as out:
            out.write(data)
    except OSError as e:
        os.unlink(where)
        flag(UNCOPYABLE, status, path, "(%s)" % e.strerror)
        return None
    return where


copied = left_out_count = collisions = 0
red = False
scripts, unchanged = [], []
# Git can use a folder with a HEAD file as its own repo, and run code its config names. Its objects
# and refs needn't be folders beside HEAD: links, executable files, or a folder that a commondir file
# names all work. So any HEAD flags its folder. Matched the way a Mac disk compares names: in any
# case, and ignoring the non-ASCII characters an HFS+ disk skips.
head_dirs = {}
for record in listing.split(b"\0"):
    if not record:
        continue
    meta, path = record.split(b"\t", 1)
    mode, kind, oid = meta.split(b" ")
    status = changed.get(path)
    if unsafe(path):
        flag(UNSAFE, status, path)
        red = True
        continue
    parts = path.split(b"/")
    if bytes(c for c in parts[-1] if c < 0x80).lower() == b"head":
        head_dirs.setdefault(b"/".join(parts[:-1]), path)
    if kind == b"commit":
        if status:
            flag(SUBMODULE, status, path, "commit " + oid.decode()[:12])
        continue
    if kind != b"blob":
        continue
    data = blob(oid)
    if mode == b"120000":
        if status:
            flag(SYMLINK, status, path, "-> " + shown(data)
                 + ("   (outside the repo)" if points_outside(path, data) else ""))
        continue
    if status:
        if category(path):
            flag(category(path), status, path)
        if mode == b"100755":
            flag(EXECUTABLE, status, path)
        text = data.decode("utf-8", "replace")
        if b"\0" in data[:8000]:
            flag(BINARY, status, path, "%d bytes" % len(data))
            # Text apart from its NUL bytes (a script that still runs) gets the hidden-character
            # check too. A real binary doesn't: its random bytes would match by chance.
            try:
                text = data.replace(b"\0", b"").decode("utf-8")
            except UnicodeDecodeError:
                text = ""
        if FLAGGED_IN_FILES.search(text):
            flag(HIDDEN, status, path)
        if SUPPRESS_RE.search(data):
            flag(SUPPRESSED, status, path)
    left_out = folded(os.path.basename(path)) in LEFT_OUT
    if left_out:
        where = place(left_out_dir, left_out_dir, path, status, data)
    else:
        where = place(tree_dir, files_dir, path, status, data)
    if where is None:
        red = True
    elif left_out:
        left_out_count += 1
    else:
        copied += 1
        copy = os.path.relpath(where, os.path.dirname(files_dir))
        if path.lower().endswith(SHELL_SCRIPTS):
            scripts.append(copy)
        if not status:
            unchanged.append(copy)
cat.stdin.close()
cat.wait()

for repo in sorted(head_dirs):
    flag(NESTED_REPO, changed.get(head_dirs[repo]), (repo or b".") + b"/")

with open(scripts_path, "wb") as out:
    out.write(b"".join(s + b"\0" for s in scripts))
with open(unchanged_path, "wb") as out:
    out.write(b"".join(s + b"\0" for s in unchanged))

# Every flag, under its heading: fetch shows the first 25 of each (show_list in helpers.sh)
with open(report_path, "w", encoding="utf-8") as report:
    for label in [k for k in ORDER if k in flags]:
        report.write("  %s:\n" % label)
        for line in flags[label]:
            report.write("      %s\n" % line)
print(copied, left_out_count, collisions)
sys.exit(3 if red else 2 if flags else 0)
