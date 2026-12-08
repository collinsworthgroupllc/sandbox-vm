# Sync code with sandbox-git

`sandbox-git` moves code between your repo on the host and a copy of it in the VM, where an AI
agent works as sb-agent. You send a branch in, the agent commits there, and you bring its commits
back, scanned, to review and merge on the host. Only you push to GitHub (or wherever you host your
code): the VM never gets any access to it ([why](#why-the-vm-never-gets-github-credentials)).

```
 your repo, on the host  ── sandbox-git push ──▶  the VM's copy, ~/development/REPO
          ▲                                               │  the agent commits here
          └──── sandbox-git fetch: scan, then review ─────┘
          │
          └──── git push origin, by you ──▶ GitHub
```

[docs/architecture.md](architecture.md#from-your-repo-to-github-through-quarantine) has this as a
diagram, with quarantine and what's blocked. This page goes from setup to the daily loop, then how
to read what fetch reports, what sandbox-git protects against and what it can't, and last the
commands in full and fixes. The short version is [setup step
7](setup.md#7-share-code-through-the-host).

## Before you start

- **On the host:** git, ssh and python3 (on a Mac, `xcode-select --install`). sandbox-git runs on
  Linux and on macOS's /bin/bash 3.2, and warns when git is older than 2.39. git parses everything
  the VM sends, so keep git, ssh and the scanners up to date.
- **The scanners:** gitleaks, semgrep, osv-scanner and shellcheck
  ([install them](vulnerability-scanning.md#install-the-scanners)). fetch runs whichever are
  installed, on the host only ([why](vulnerability-scanning.md#scan-on-the-host-not-in-the-vm)).
  If any of them is missing, fetch still runs the others, but exits with status 2. With none
  installed, it scans nothing.
- **The VM:** made by setup.sh and running, with sb-agent's password changed (below).
- **Where to run it:** inside your repo on the host. Use the full path setup.sh printed (e.g.
  `~/sandbox-vm/sandbox-git`), or the alias from the
  [setup steps](setup.md#7-share-code-through-the-host). This page writes just `sandbox-git`.

### Change sb-agent's password first

Until sb-agent has replaced its first password, `changeme`, git over SSH fails
([more](network.md#change-the-password-first)), and sandbox-git says:

```
sb-agent's password in the VM has expired: setup.sh makes each account choose its own at its first login, and until then SSH can't run git.
```

Log in once as sb-agent, at the VM's desktop
([setup step 5](setup.md#5-log-in-as-sb-admin-then-as-sb-agent)) or with `ssh sb-agent@ADDRESS`
(add `-i ~/.ssh/KEY` for a key that isn't one of ssh's default names, such as the
`sandbox-vm_ed25519` setup.sh may have made, or use the command in setup.sh's step 4). Type `changeme`, then a new
password twice: a simple one is fine, but not sb-admin's
([why](setup.md#5-log-in-as-sb-admin-then-as-sb-agent)). SSH then disconnects; run sandbox-git
again.

## The workflow

1. **Set up the VM's copy, once per repo.** On the host, switch to the branch the agent should work
   on and run `sandbox-git --vm NAME init`. It makes `~/development/<repo folder>` in the VM, adds a
   remote named `sandbox` to your repo (your other remotes stay as they are), and pushes your
   branch into it, checked out. It remembers NAME, so later runs don't need `--vm`
   ([details](#init)).
2. **Let the agent work.** In the VM, as sb-agent, `cd ~/development/<repo folder>` and run the
   agent there. It commits as it goes.
3. **Fetch, scan and review.** On the host, `sandbox-git fetch` brings the agent's commits back,
   scans them and prints a report: [read it](#reading-fetchs-report). `sandbox-git diff` pages
   through every change. [Exit status](#exit-status) 2 means something needs your attention.
4. **Merge it yourself,** with the command fetch prints at the end, which names the commit it
   scanned:
   ```sh
   git switch agent-task && git merge --ff-only COMMIT
   ```
   If your branch has new commits too, use `git merge COMMIT`. Merge that commit hash, not
   `sandbox/agent-task`: anything that moves that ref later would merge commits nobody scanned. To
   publish only what was scanned, [squash](#squash-to-keep-the-agents-commits-out) instead.
5. **Push to your git hosting from the host,** as usual: `git push origin agent-task`.
6. **Send your commits back:** `sandbox-git push`. If that branch is checked out in the VM and the
   agent has no uncommitted changes there, its files update too. The agent carries on from step 2.
7. **When the task is done,** `sandbox-git remove` deletes the VM's copy and this repo's `sandbox`
   remote ([details](#remove)).

init also writes [shell commands](#shell-commands) for steps 3 and 5, such as `pullAgentHiit` and
`pushGitlabHiit`.

### Squash to keep the agent's commits out

fetch scans the files of the commit it fetched, and `sandbox-git diff` shows the net change, not
each commit on the way. A secret the agent added in one commit and removed in a later one, or wrote
in a commit message, is in neither. But `git merge --ff-only` brings in every commit, and
`git push` publishes them all. A squash merge brings in only the files fetch scanned, as one commit
of yours:

```sh
git switch agent-task && git merge --squash COMMIT   # instead of step 4
git commit -m 'Add the export feature'               # your own message
git push origin agent-task
```

- **Write your own message.** Without `-m`, git's prepared message copies every one of the agent's
  commit messages in full, and fetch lists only their first lines.
- **Squash on the host, before anything is pushed.** Commits you push to squash later, in a pull
  request say, are published: GitHub keeps a pull request's commits even after its branch is
  deleted.
- **Then give the agent a new branch.** The VM's branch still has the agent's commits, so
  `sandbox-git push agent-task` is refused. On the host, `git switch -c next-task` and
  `sandbox-git push next-task`; in the VM, `git switch next-task` and `git branch -D agent-task`.
  Your next fetch drops `sandbox/agent-task` too.

To keep the agent's commits instead, read each one with `git log -p BRANCH..COMMIT`.

## Reading fetch's report

fetch prints, in this order:

1. **The agent's new commits** (up to 40), and whether your branch has commits the VM doesn't.
2. **The files they changed** (up to 60), with lines added and removed.
3. **Flagged changes:** files that can do more than be read, up to 25 under each heading
   ([below](#flagged-changes)).
4. **Each scanner's findings** in changed files (up to 150 lines each), or that it found nothing.
   What semgrep and shellcheck find in files that haven't changed gets one line each
   ([why](vulnerability-scanning.md#how-fetch-runs-them)).
5. **Next steps:** how to read the diff, and the merge command for the commit it scanned.

The full reports stay in a temp folder that fetch names, `${TMPDIR:-/tmp}/sandbox-git.XXXXXX`:
`commits.txt` (every new commit), `changed-files.txt` (every changed file), `review.txt` (every
flagged change) and `gitleaks.txt`, `gitleaks-renamed.txt`, `semgrep.txt`, `osv-scanner.txt` and
`shellcheck.txt`. When semgrep left files out, `big-files.txt` and `semgrep-unread.txt` list every
one of them, and `semgrep-rules-failed.txt` lists the files a rule failed on.
`semgrep-pro-only.txt` names the rules that need semgrep's Pro engine, which fetch doesn't use.
`unchanged.txt` has what the scanners found in files that haven't changed, and
`semgrep-changed.txt` and `shellcheck-changed.txt` what fetch showed of the rest. When plain git
merged the VM's commits into
your branch, `changed-since-scan.txt` lists every file that differs from fetch's last scan, and
`diff.txt` has their diff. When fetch shortens a scanner's findings or one of these
lists on screen, it says how many more there are, and which file has them all. The reports quote
the agent's code, so they're made safe to show, as the screen is: control and invisible characters
appear as `<U+XXXX>`, so `cat` or an editor shows them as text. With `fetch --keep`, the scanned copy of the files stays too, in `files/tree/`, and the ignore and scanner-settings files in `left-out/`.
Delete the folder when you're done. To look at one file: `git show COMMIT:path/to/file`, with the
commit fetch names.
`git show` and `git log -p` are plain git, so they don't mark hidden characters, and they apply your
`.gitattributes`. `sandbox-git diff` marks them, and shows every file as text: a file marked
`-diff`, or one git calls binary because of a single NUL byte, still shows in full.

### Flagged changes

Most changed files are code that does nothing until it runs. Some do more: they run on your hosting
service, on checkout, when you open the folder in an editor, or when you install or build. fetch
lists those under a heading for each kind, most serious first, each heading saying why it matters.
A flag isn't a finding, it's a pointer: read that file's change in the diff before you merge. Each
line is git's status letter (`A` added, `M` modified, `D` deleted, `T` type changed) and the path:

```
[!] Changes that deserve a close look before you merge:
  dependencies and build files (installing or building runs code they name):
      M package.json
  scripts:
      A scripts/setup.sh
```

| Heading | Matches, for example | What to check |
|---|---|---|
| `UNSAFE FILE NAMES, not copied` | `.git` in any spelling, `git~1`, `.`, `..` | Only a crafted commit has these. Don't merge: treat the VM as compromised and [recreate it](../README.md#recreate-the-vm). |
| `NOT SCANNED` | names too long for this file system, or not UTF-8 on a Mac, and files over 4 GB ([why](#what-sandbox-git-protects-against)) | Not copied, so not scanned: read each with `git show`. |
| `git repositories inside the project` | a folder with a `HEAD` file, which git can use as its own repo | Running git in that folder reads its `config`, which can name a program git runs ([why](#what-it-cant-protect-against)). Read the `config` before you merge. |
| `CI and repository automation` | `.github/`, `.gitlab-ci.yml`, `Jenkinsfile`, `CODEOWNERS` | Every change: it runs on your hosting service, with its secrets. |
| `git hooks and settings` | `.husky/`, `.pre-commit-config.yaml`, `.gitattributes`, `.gitmodules`, `.lfsconfig` | New hooks, filters, LFS servers and submodule URLs ([why](#what-it-cant-protect-against)). |
| `editor, shell and AI-tool settings` | `.vscode/`, `.idea/`, `.claude/`, `.grok/`, `.envrc`, `.env`, `CLAUDE.md`, `AGENTS.md`, `.mcp.json` | Tasks and commands that run on open, hooks, and instructions for AI tools on your host. fetch knows the settings of well-known tools. For any other tool you use on your host, read changes to its settings files before you merge. |
| `dependencies and build files` | `package.json`, lock files, `.npmrc`, `pyproject.toml`, `Cargo.toml`, `build.rs`, `Makefile`, `Dockerfile`, `*.config.js` | New or changed packages, versions and registries, and the scripts they run. |
| `scripts` | `scripts/`, `bin/`, `*.sh`, `*.ps1`, `*.bat` | What each one runs, and what calls it. |
| `scanner settings` | `.gitignore`, `.ignore`, `.gitleaks.toml`, `.gitleaksignore`, `.semgrepignore`, `osv-scanner.toml`, `.shellcheckrc` | No scanner in fetch obeys them, and gitleaks reads them for secrets. Scans you run later in your checkout would obey them. |
| `symbolic links` | | Not copied; the line shows the target, and `(outside the repo)` if it points out. |
| `submodules` | | Never fetched: only the commit is shown. Check its URL in `.gitmodules`. |
| `executable files` | | Copied without execute permission. Why does it need to run? |
| `binary files` | | Scanners can't read them: find out why they're there. |
| `hidden Unicode characters` | bidirectional controls, and characters that display as nothing or a blank: zero-width, "tag" and variation selector characters, Hangul fillers. Not what normal text uses: emoji's joiners, and a byte order mark at the start of a file | Read those lines in `sandbox-git diff`, which shows them as `<U+XXXX>`. A repo in Mongolian or old Korean, or with rare Japanese variants, can raise this normally. |
| `scanner suppression comments` | `gitleaks:allow`, `nosemgrep`, `# shellcheck disable=` | Whether what they hide is real: some scanners still obey them ([which](vulnerability-scanning.md#settings-and-comments-from-the-repo)). |
| `names that clash` | `A.txt` and `a.txt` on a Mac | Copied apart, into `files/collision-N/`. |

A folder name matches anywhere in the path, and a file pattern on the file's name. Names are
matched the way Mac and Windows disks compare them: in any case, and with lookalike letters read as
plain ones. A Mac opens `.vſcode` (with a long s) as `.vscode`, so fetch flags it as `.vscode`.
On screen, each heading lists up to 25 files, and `review.txt` has them all. Deleted files are listed too, for the kinds from CI to scanner
settings. Only the first two headings make fetch exit with status 2; the others never block, so
read them anyway.

## What sandbox-git protects against

- **Your git hosting credentials.** They stay on the host
  ([below](#why-the-vm-never-gets-github-credentials)).
- **SSH back into your host.** Every connection goes from the host into the VM, never the other
  way. sandbox-git logs in only as sb-agent, with agent, X11 and port forwarding off, no shared
  connections or password prompts, and no `LocalCommand` or `RemoteCommand` from your
  `~/.ssh/config`. It records the VM's host key on first use, and offers only
  `~/.ssh/sandbox-vm_ed25519`, your `~/.ssh/id_*` keys and any `IdentityFile` your `~/.ssh/config`
  sets for the VM, not your ssh-agent's others.
- **Crafted git data.** git may only use ssh, checks every object it receives (fsck), fetches no
  tags, uses no bundle URIs and never recurses into submodules. Malformed objects stop the fetch,
  with advice to treat the VM as compromised.
- **Huge fetches.** A commit with more than a million files, or more than 10 GB in them, is refused
  before anything lists its files: a few KB of commits can nest folders until they hold millions (a
  git bomb), which would use up this host's memory. No file that git, ssh or fetch writes from what
  the VM sends grows past 4 GB. git or ssh stops there, and fetch leaves such a file out of the scan
  and flags it as `NOT SCANNED`. fetch's copies of the files for the scanners can still take up to
  about twice that 10 GB (`SANDBOX_GIT_MAX_BYTES`) in the temp folder. fetch deletes them when it
  ends, apart from the copy `--keep` keeps.
- **Code running during fetch and review.** fetch and diff never check out, merge or run anything
  from the VM. diff runs no external diff tool or textconv filter, and pages with `less`, which
  can't run commands or input preprocessors here. git hooks in the VM's `.git/hooks` don't come
  along with a fetch.
- **Files hidden from the scan.** The scanned copy is made from raw blobs (`git ls-tree` and
  `git cat-file`), not a checkout: no `.gitattributes` filter (such as Git LFS) runs,
  `export-ignore` can't hide a file, no file is made executable, no symbolic link is created and no
  `.git` path is written. The VM's ignore files and scanner settings are kept out of it, so no
  scanner obeys them. gitleaks still reads them for secrets
  ([how](vulnerability-scanning.md#how-fetch-runs-them)).
- **Hidden text.** Commit messages, branch and file names, git's `remote:` lines, scanner output
  and `sandbox-git diff` show control characters and invisible or bidirectional Unicode characters
  as `<U+XXXX>` (highlighted in the diff on a terminal), so they can't drive your terminal or hide
  lines.

## What it can't protect against

The scans and flags catch the known and the obvious, not an agent set on hiding something, so
reading the diff is the real review.
[What the scans can't catch](vulnerability-scanning.md#what-the-scans-cant-catch) lists what gets
past them. The table in risks.md lists sandbox-git's limits, and those of every other protection:
[what protects you, by threat](risks.md#what-protects-you-by-threat).

### How it takes effect

- **Running the agent's code.** After a merge, anything that runs the code runs it on your host,
  as you: `npm install`, `make`, the tests, a build, an IDE that trusts the folder. Build and test
  in the VM.
- **What a checkout does.** The scans read raw contents, but your checkout at merge time applies
  `.gitattributes`: a `filter=lfs` file makes Git LFS download content no scanner saw from the
  server `.lfsconfig` names, your own git filters run, and files marked `-diff` or `binary` show in
  git's diffs only as `Binary files ... differ` (`sandbox-git diff` shows them), and gitleaks in
  your checkout skips them. Read changes
  to `.gitattributes` and `.lfsconfig` before you merge.
- **Hooks kept in the repo.** If your repo runs git hooks from a tracked folder (`core.hooksPath`,
  as Husky and similar tools set up), the agent's version runs on your host at the next git command
  that fires one, which can be the merge itself. fetch flags `.husky/`, `.githooks/` and the like.
- **Submodules.** sandbox-git never fetches them and the scans don't see their contents.
  `git submodule update` clones the URLs in `.gitmodules`, which the agent wrote.
- **A git repository inside the project.** The agent can commit a folder with a `HEAD` file, which
  git can use as its own repository, with a `config` that names a program for git to run
  (`core.fsmonitor`, `core.hooksPath`). Its `objects` and `refs` needn't sit beside `HEAD`. git runs it the next time any git
  command runs in that folder, in the `--keep` copy or after a merge, and some editors run git in a
  project's subfolders on their own. fetch flags such a folder. To stop it for good, set
  `git config --global safe.bareRepository explicit` (git 2.38 and later): git then uses a
  repository like this only when you name it with `--git-dir`, never because a command happened to
  run inside it.
- **Every commit.** The scans and the diff see the net change, but merging and pushing publish
  every commit and its message: [squash](#squash-to-keep-the-agents-commits-out).
- **Plain git.** A plain `git fetch sandbox` or `git pull sandbox` works, but skips the scans, and
  `git pull` merges what it gets. It can also happen without your asking. Once fetch has made
  `sandbox/NAME`, `git switch NAME` (or an IDE's checkout) can make a new branch NAME that tracks
  the VM. Then a bare `git fetch` or `git pull` on that branch, or an IDE's sync, gets the VM's
  commits unscanned. `sandbox-git diff` still shows the commit fetch scanned, and says
  `sandbox/NAME` moved. The next `sandbox-git fetch` reviews everything since its last scan, even
  what a pull merged, and names each commit plain git brought into your branches that it never
  scanned. `git branch --unset-upstream` stops that. init's settings only keep
  `git fetch --all`, `git remote update` and git maintenance away from the VM. To build your own
  flow (your own scanners, an AI review), treat the VM as an untrusted server. Plain git uses your
  normal SSH settings, `ForwardAgent` included, and by default doesn't fsck what it receives. So
  copy the ssh options `vm_ssh_options` sets ([host/names.sh](../host/names.sh)), and the git
  settings and file size limit `git_vm` sets ([vm-ssh.sh](../host/sandbox-git/vm-ssh.sh)).

## Why the VM never gets GitHub credentials

Anything in the VM is within the agent's reach, and so is anything it can be tricked into doing.
With a GitHub token or SSH key there, a misled or misbehaving agent, or malware it installed, could push
to your repos, change CI workflows that run with your repository's secrets, read your private
repos, publish packages, and use the key well beyond this project, all without your review.

Without them, all the VM can produce is commits in its own copy, which reach your hosting only after
you've fetched, scanned, read and merged them and pushed them yourself ([rule 6](../README.md#rules)).
So don't log in to GitHub in the VM's browsers, don't copy tokens or keys into it (`gh auth login`,
a `.netrc`, a credential helper), and never use [`ssh -A`](network.md#never-use-ssh--a): it would
let code in the VM use your host's keys, GitHub's included. sb-agent's
[firewall](firewall.md) also keeps the agent off your host's network, so it can't reach your host
to pull from or push to it.

## Commands

BRANCH defaults to your current branch.

| Command | Does |
|---|---|
| [`init [DIR]`](#init) | Sets up the VM's copy of this repo and the `sandbox` remote, once. |
| [`push [BRANCH]`](#push) | Sends a branch into the VM. Never forces. |
| [`fetch [--keep] [BRANCH]`](#fetch) | Brings the agent's commits back as `sandbox/BRANCH` and scans them. Never merges. |
| [`diff [BRANCH]`](#diff) | Pages through the fetched changes. |
| [`remove [--force]`](#remove) | Deletes the VM's copy and this repo's sandbox-git setup. |
| `--help` | Shows the usage, the workflow and the safety notes. |

### Choosing the VM

Each command connects to a VM, which you name with one of these, before or after the command
(`--vm=NAME` and `--host=ADDRESS` work too):

| Option | Meaning |
|---|---|
| `--vm NAME` | A VM made by setup.sh. Its address is looked up, and NAME is remembered for later runs. |
| `--host ADDRESS` | The VM's IPv4 or IPv6 address, or an SSH host name. Forgets a remembered `--vm`. |

With neither, it uses the remembered VM and looks up its address each run, since DHCP can change
it: on Linux from libvirt's DHCP leases, the VM's guest agent or the ARP table; on a Mac with
`utmctl ip-address` ([more](network.md#find-the-vms-address)). If no VM is remembered, or the
lookup fails (it warns), it uses the `sandbox` remote's address. push and fetch update the remote
when the address changes.

### init

`init [DIR]` sets up the VM's copy ([step 1](#the-workflow)) in DIR, by default
`~/development/<this repo's folder name>`.

- **The folder.** DIR is in sb-agent's home unless it starts with `/`: `development/myapp` means
  `~/development/myapp`. It may hold letters, digits, `.`, `_`, `-` and `/`, and no `..`. If your
  shell expanded `~/development/myapp` to your own home, init takes it as sb-agent's. In the
  default name, other characters of your repo's folder name become `-`.
- **Your git identity.** If sb-agent has no git identity yet, it gets your `user.name` and
  `user.email`, in its global git config. Once it has one, init never changes it: change it in the
  VM (`git config --global user.name ...`) if it isn't right. If the host has none, init says so:
  set them with `git config --global user.name 'Your Name'` and
  `git config --global user.email 'you@example.com'`, then run init again.
- **Running it again** (for example after [recreating the VM](../README.md#recreate-the-vm))
  updates the `sandbox` remote and reuses the folder it points at, unless you give DIR.
- **It refuses** a detached HEAD, a repo with no commits, and a DIR in the VM that is a file or a
  non-empty folder that isn't a git repo.
- **In the VM**, the repo gets `receive.denyCurrentBranch updateInstead` (a push to the checked-out
  branch also updates its files) and `receive.shallowUpdate true` (pushes from a shallow clone
  work).
- **In your repo**, the remote is `ssh://sb-agent@ADDRESS/~/development/myapp`, with `tagOpt --no-tags`,
  `skipDefaultUpdate` and `skipFetchAll`, so `git fetch --all`, `git remote update` and git
  maintenance leave it alone, `followRemoteHEAD never`, so no fetch makes `sandbox/HEAD`, and
  `prune false`, so a `fetch.prune` setting of yours doesn't delete what fetch reads. It also sets
  `gc.refs/remotes/sandbox/*.reflogExpire` (and `reflogExpireUnreachable`) to `never`, so
  `git gc` doesn't either. A
  plain fetch or pull from `sandbox` still works, but skips the scans
  ([plain git](#how-it-takes-effect)). The remembered VM is `sandbox-git.vm` in the repo's git config. A `sandbox` remote that sandbox-git
  didn't make (one that isn't `ssh://sb-agent@...`) stops init, push and fetch
  ([fix](#when-something-goes-wrong)).

### push

`push [BRANCH]` pushes BRANCH into the VM, and never forces. git refuses it, and sandbox-git says
why, when the VM's branch has commits you haven't merged or the agent has uncommitted changes in
the VM's checkout of that branch ([what to do](#when-something-goes-wrong)). Pushing a branch that
isn't checked out in the VM only updates the branch; the agent switches to it there. The VM sees
the whole history of every branch you push, so push only branches you're happy for it to see.

### fetch

`fetch [--keep] [BRANCH]` brings BRANCH back as `sandbox/BRANCH`, and never merges:

1. Fetches every branch in the VM into `refs/sandbox-git/vm/`, never into your branches or tags
   ([safely](#what-sandbox-git-protects-against)).
2. Reads what plain git did ([which skips the scans](#how-it-takes-effect)): every commit it
   pointed a `sandbox/` ref at, on any branch, since sandbox-git last moved that ref. They come
   from the refs' reflogs, so a later plain fetch can't hide an earlier one (unless you turned
   reflogs off with `core.logAllRefUpdates false`, or ran `git fetch --prune sandbox`, which
   deletes the reflog of a branch the VM no longer has). init keeps `git gc` from expiring those
   reflogs (`gc.refs/remotes/sandbox/*.reflogExpire never`); `sandbox-git remove` takes that out
   again.
3. Compares the fetched BRANCH with your branch of the same name, or your current branch if you
   have none. If your branch already has the VM's commit, and fetch's last scan of BRANCH read the
   same files, it points `sandbox/BRANCH` at it, says `Nothing new` and stops, with no scan.
   Otherwise it scans, even a commit your branch has: so the first fetch after init scans what you
   pushed, and a commit that another branch's scan read is scanned again. If one of plain git's
   commits is in your branch and in the VM's commit, a `git pull` merged the VM's commits
   unscanned. Then the review also covers every file that differs from fetch's last scan, merged
   or not (with no record of a scan, every file, yours included). fetch saves the diff since the
   last scan as `diff.txt` in the report folder, since `sandbox-git diff` compares with your branch
   and leaves out what plain git merged. If one of plain git's commits is in any of your branches
   (or a detached HEAD), and neither this scan nor fetch's last scan of that commit's branch had
   the same files, fetch lists it and exits with status 2: scan that branch before you push it.
   fetch compares whole commits, never lists of files, so it warns even when a later scan read
   every file of that commit. It warns about a commit until it has fetched that commit's branch
   again, or only once if the VM no longer has that branch.
4. Copies every file of the fetched commit into its temp folder as raw contents, flags risky
   changes and runs the scanners on that copy ([the report](#reading-fetchs-report)).
5. Points `sandbox/BRANCH` at the scanned commit, and keeps that commit in
   `refs/sandbox-git/scanned/BRANCH` for diff. Both move together. If fetch stops or fails before
   that, both stay where they were. If plain git moved `sandbox/BRANCH` while the scanners ran, it
   stays where plain git put it, fetch says so and exits with status 2, and the next fetch sees
   that move: it warns about that commit if one of your branches holds it. If plain git had
   already put `sandbox/BRANCH` on that commit, git writes no reflog entry for it, so fetch keeps
   the newest one in `refs/sandbox-git/walked/BRANCH`. The next fetch reads the reflog back to
   there, and so doesn't warn again about what this one reported. `sandbox-git push` moves
   neither.
6. Removes the `sandbox/` refs of branches the VM no longer has, with their scanned commits and
   walked notes, once it has warned about what plain git got on them. If fetch stops before that,
   they stay, and the next fetch warns again. The others don't move.
7. On a terminal, asks `Show the full diff now? [Y/n]`. After a plain pull it offers the diff
   since the last scan instead, and when your branch has the commit already, nothing.

`--keep` keeps the copied files in the temp folder to browse.

### diff

`diff [BRANCH]` pages through the agent's changes in the commit fetch last scanned for BRANCH,
from where it left your branch, without connecting to the VM or running anything from it
([how](#what-sandbox-git-protects-against)). It names that commit first. It reads it from
`refs/sandbox-git/scanned/BRANCH`, which plain git never writes, not from `sandbox/BRANCH`, which a
[plain git fetch](#how-it-takes-effect) can move to a commit nobody scanned. If that has happened,
diff says so, and says whether plain git merged it into your branch too. Either way, run
`sandbox-git fetch`: it scans the VM's commit, and says which of your branches hold commits it
never scanned.

A file over 50 MB isn't shown. It gets one line at the top instead, with the `git show` command that
shows it. If only its old version is over 50 MB, the new version shows in full at the end, instead
of a diff. The changes in a folder that replaced a big file, or that a big file replaced, also show
at the end. If git stops before the end, diff says the diff is incomplete, and exits with status 1.
From fetch's `Show the full diff now?`, that makes fetch exit with status 2.

### remove

`remove [--force]` is for when you're done with the VM's copy. First it checks the VM's copy for
work that isn't on this host: uncommitted or untracked files, stashes, and commits on any VM branch
or a detached HEAD that aren't in one of your branches (fetched as `sandbox/BRANCH` doesn't count
until you merge). If it finds any, it lists them and removes nothing. Otherwise it deletes the folder in the VM, then
removes the `sandbox` remote with its `sandbox/` branches, sandbox-git's `refs/sandbox-git/` refs,
the remembered VM and this repo's shell commands. Your own branches and other remotes stay. It
also mentions merged agent commits you haven't pushed to your other remotes yet; they're safe in
your branches, so that doesn't stop it. If the `sandbox` remote is gone already (you removed or
renamed it), remove still deletes `refs/sandbox-git/`.

Until then, `refs/sandbox-git/vm/` holds every branch the VM had at the last fetch, scanned or not.
Your branches and remotes don't show these refs, but `git push --mirror` would publish them.

`--force` removes even when the checks find work, and when the VM can't be reached it removes this
host's side anyway (the VM's folder stays). remove never deletes a VM folder that isn't a git repo,
is a symbolic link or is sb-agent's home.

The rest is up to you:

- **Stop the agent first.** remove checks once, then deletes. Anything written after the check goes
  with the folder.
- **Copy out what git doesn't track.** The check only looks at the repo, so ignored files and tags
  aren't checked, and are deleted with it.
- **A folder that isn't a repo stays.** remove leaves it in the VM, and what's in it is yours to
  look after.

### Shell commands

init writes two commands for the repo, to run from any folder, and one for whichever repo you're
in:

| Command | Does |
|---|---|
| `pullAgent<Repo> [BRANCH]` | `sandbox-git fetch`: the agent's commits from the VM, scanned, never merged. |
| `push<Hosting><Repo> [BRANCH]` | `git push origin BRANCH`, to your git hosting. Without an `origin`, the first other remote. |
| `scanRepo` | [vulnerability-scanning.sh](vulnerability-scanning.md) on the repo you're in, on the host: for example after a merge. Exits 0 only if every scanner ran and found nothing ([details](vulnerability-scanning.md#vulnerability-scanningsh)). |

`<Repo>` is the repo's folder name in CamelCase (`my-app` → `MyApp`). `<Hosting>` is the hosting
service's name when the remote is `origin` and its URL is GitHub, GitLab, Bitbucket or Codeberg.
Otherwise it's the remote's own name in CamelCase: `Origin` for an `origin` on another service, or
`Upstream` for `upstream` in a repo with no `origin`. So a repo folder `hiit` with a GitLab
`origin` gets `pullAgentHiit` and `pushGitlabHiit`. If a name is already taken (another repo with
the same folder name, or your own command), init doesn't write it, and says so.

They live in `~/.config/sandbox-git/aliases.sh`. The first init asks before adding one line to
`~/.bashrc` (`~/.zshrc` for zsh, `~/.bash_profile` for bash on a Mac), so new terminals load them.
Say no, or run init with no terminal to ask at, and it changes nothing and prints the line to add
yourself. To undo it, delete that line. Run init again after adding a remote or moving the repo or
sandbox-vm; `remove` takes a repo's commands out, and leaves that line for your other repos.

**Personalize to your preferences:** init and remove rewrite only the blocks between `# >>>` and
`# <<<` lines, so add your own commands outside them, or move one of init's out to change it, and
init leaves that name alone.

### Environment variables

| Variable | Effect |
|---|---|
| `SANDBOX_GIT_SEMGREP_CONFIG` | semgrep's rules (its `--config`). Default `p/default`. |
| `SANDBOX_GIT_GITLEAKS_CONFIG`, `SANDBOX_GIT_OSV_CONFIG` | Your own gitleaks and osv-scanner config files ([more](vulnerability-scanning.md#your-own-scanner-settings)). |
| `TMPDIR` | Where fetch makes its temp folder. Default `/tmp`. |
| `NO_COLOR` | sandbox-git's messages and diff without colors (they only have colors on a terminal anyway). |

### Exit status

| Status | Meaning |
|---|---|
| 0 | Done. For fetch: nothing new, or nothing that needs attention. |
| 1 | Error. The message says what went wrong and what to do. `sandbox-git diff` also exits with 1 when [its diff stopped early](#diff). |
| 2 | fetch finished but needs attention: a scanner found something in a changed file, couldn't finish or isn't installed, semgrep skipped files over 10 MB or couldn't fully check some, or a file name was [unsafe or not scanned](#flagged-changes), or the diff it showed was [incomplete](#diff), or one of your branches holds a commit plain git got from the VM that fetch never scanned, or plain git moved `sandbox/BRANCH` during the scan ([fetch](#fetch)), or it couldn't save the diff since the last scan (`diff.txt`). Read the report before merging. |

## When something goes wrong

| sandbox-git says | What to do |
|---|---|
| `sb-agent's password in the VM has expired` | [Change it](#change-sb-agents-password-first), then run the command again. |
| `The VM's SSH host key changed` | Expected after [recreating the VM](../README.md#recreate-the-vm) at the same address: `ssh-keygen -R ADDRESS`. Otherwise find out why first. |
| `The VM didn't accept this host's SSH key for sb-agent` | Add your public key to `/home/sb-agent/.ssh/authorized_keys` in the VM ([which keys setup.sh installed](network.md#keys-only)). |
| `Couldn't reach ADDRESS` | Start the VM and let it boot. `--vm NAME` looks up its current address. |
| `The VM's BRANCH has commits you haven't merged` | `sandbox-git fetch BRANCH`, review, merge, then push again. |
| `The agent has uncommitted changes in the VM's checkout` | Commit or stash them in the VM, then push again. |
| `git refused objects from the VM because they're malformed` | Treat the VM as compromised, and [recreate it](../README.md#recreate-the-vm). |
| `sandbox/BRANCH is too big to scan` | More than a million files or 10 GB: a git bomb or files committed by mistake. Find out which in the VM. To scan it anyway, set `SANDBOX_GIT_MAX_FILES` or `SANDBOX_GIT_MAX_BYTES` higher. |
| `The VM's folder isn't a git repo (any more)` | `sandbox-git init` |
| `This repo's remote 'sandbox' (...) isn't one sandbox-git made` | `git remote rename sandbox OTHER-NAME`, then `sandbox-git --vm NAME init`. |
| `libvirt has no VM named 'NAME'` | Names are case-sensitive. List them with `virsh -c qemu:///system list --all`. |
| `VM 'NAME' is shut off` | Start it and wait for it to boot. |
| `Couldn't find the IPv4 address of VM 'NAME' ...` | Wait a minute if it's booting, or use `--host ADDRESS` (in the VM: `ip -4 addr`). |
| `macOS didn't let utmctl talk to UTM` | [Let your terminal control UTM](mac-host.md#allow-your-terminal-to-control-utm) (System Settings → Privacy & Security → Automation). |
