# Contributing

Issues and merge requests are welcome. This project is maintained by one person, so replies may be
slow. Report security problems privately: [SECURITY.md](SECURITY.md).

## Check your changes

After changing anything here, run `tests/check.sh`: ShellCheck on every shell file, the Python
files' syntax, and the tests in `tests/`. It needs `shellcheck` (Ubuntu: `sudo apt install
shellcheck`; macOS: `brew install shellcheck`). It runs everything with `/bin/bash`, which
setup.sh and sandbox-git use: on a Mac, that's bash 3.2, even with a newer bash first on your PATH.
Its last line is `All checks passed.` only if everything ran. A test that can't run on your computer exits 77, and `tests/check.sh` lists it as
SKIPPED. A shell test starts by sourcing `tests/lib.sh`, which sets up the repo path, a temp folder
and `bad` for reporting a failure.

After changing `sandbox-git`, the scanners' options or the planted files, also run
`tests/test-fetch.sh --real`: `tests/check.sh` runs that test with a fake VM and stand-in scanners,
which need nothing installed and also cover what a hostile VM can try.

After a change that should only move code between files, `tests/same-functions.sh REF` checks that
the functions, variables and shell options that setup.sh's host files and sandbox-git define are
still the same as at commit REF. It doesn't cover `vm/`, the Python files, or code outside functions
that depends on where a file is.

In a new VM, `verify-vm` checks the VM itself ([step
5](docs/setup.md#5-log-in-as-sb-admin-then-as-sb-agent)).

`./vulnerability-scanning.sh` exits with status 1 on this repo, and that's expected. What it reports:

- **gitleaks:** one match, not a secret: `CLAUDE_KEY_FPR` in `vm/dev-tools-system.sh`, the
  fingerprint of the public key that signs Anthropic's apt repository for the Claude desktop app.
- **semgrep:** two false alarms, and the files it couldn't fully read.
  - `local dir IFS=:` in `vm/panel-launchers.sh`. That rule is about setting `IFS` for a whole
    script, and this sets it inside one function.
  - `proxy_pass https://$llm_host;` in `vm/llm-proxy-forward.conf`. The rule warns about a proxy
    host that a request could choose. Here it can't: each location in `vm/llm-proxy.conf` that
    includes the file first sets `$llm_host` to one fixed provider host.
  - Many shell files, listed as "PartialParsing" or "Syntax error": semgrep's bash parser
    can't read all of their code. The list alone makes the script exit with status 1. shellcheck
    reads these files in full.
- **shellcheck:** many notices, mostly variables used in another file. They appear because that
  script ignores a repo's `.shellcheckrc` on purpose, so an agent can't turn checks off with one.

So check your changes with `tests/check.sh`, which runs shellcheck with this repo's settings.

For jobs that come up now and then, such as a new tool version or tool set, see
[docs/maintaining.md](docs/maintaining.md).

## Write tests that are safe to run on a host

`tests/check.sh` runs on people's own machines, so a test must never run these there, not even with
stubbed commands or a fake home folder:

- the provisioning scripts in `vm/`, such as `dev-tools-*.sh`, `system-setup.sh` and `firstrun/`, and
  `verify-vm.sh`, which belong in the VM;
- `host/linux/prepare-host.sh` and `host/linux/unprepare-host.sh`, which change the host's packages.

Read their text instead, or copy out one function or line that matches a strict pattern, and run it
with its commands replaced by shell functions, touching nothing outside a temp folder. See
`tests/test-installer-downloads.sh`, `tests/test-host-prepare.sh` and `tests/test-firewall-probes.sh`.

`vm/netrule.py` is different: it's plain logic that setup.sh runs on the host too. `vm/tool-set-lib.sh`
only defines functions, so `tests/test-tool-set-lib.sh` can run them with HOME set to a temp folder.
And the firewall tests (`tests/test-firewall-*.sh`) that source `vm/agent-net` do so only for its
functions, with the system commands they call stubbed.

For a bug fix, write the test first and check that it fails on the old code.

## Conventions

- Host code (`setup.sh`, `host/`, `sandbox-git`, `vulnerability-scanning.sh` and `tests/`) has to
  run on macOS's bash 3.2 and BSD tools as well as on Linux. `vm/` runs only on Ubuntu's bash 5,
  so it may use bash 5. A test that runs `vm/` code an older bash can't run sources
  `tests/needs-vm-bash.sh` first, so it skips on a Mac's `/bin/bash`.
- A new program that uses ranges such as `[0-9]` in `=~` needs the `LC_COLLATE=C` lines from the top
  of `sandbox-git`: in a UTF-8 locale those ranges also match `²`, `٣` and `é`.
- Python has to run on macOS's Python 3.9.
- To add a file to the VM, add it to `vm/` and a line to the manifest in `vm/install-into-target.sh`.
  Add it to `INSTALLED_PROGRAMS` or `INSTALLED_FILES` in `vm/verify-vm.sh` too:
  `tests/test-install-lists.sh` checks that they match.
- Don't put tokens or passwords in `vm/`: the scripts end up readable by every account in the VM.
- Docs and code wrap at about 100 columns, in plain sentences. A single user-facing message may stay
  on one line, so that searching for its text finds the code that printed it.
- Write "Apple silicon (ARM)", or "Apple silicon ARM" inside parentheses.
- `sb-` marks accounts, services and config files in the VM, and `sandbox-vm` the project's folders
  and SSH key. Don't rename them: that breaks existing VMs and people's keys.
- A claim about an outside source has to match it: read the source first, not a summary of it.
- Say what you tested in a merge request, and what you couldn't: a Mac, or a real VM build, say.
