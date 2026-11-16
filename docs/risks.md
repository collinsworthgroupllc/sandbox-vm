# The risks of running code on your host

Anything you run on your host, from an AI agent to a package's install script, runs as you: it
reads your files, uses your logins and reaches your network, with no prompt. Here are the two
threats that make that dangerous, with real attacks, and what the VM does about them. For the
quickstart and the rules, see the [README](../README.md).

## Experts recommend a VM

- **Anthropic:** "A dedicated virtual machine provides the strongest separation." Its Claude Code
  docs recommend one for untrusted code and untrusted repositories, and warn that no sandbox
  eliminates risk
  ([Claude Code docs](https://code.claude.com/docs/en/sandbox-environments)).
- **NVIDIA's AI Red Team:** sandboxes that share the host's kernel, such as macOS Seatbelt, Linux
  Bubblewrap and dev containers, leave it exposed, so "run agentic tools within a fully virtualized
  environment isolated from the host kernel at all times"
  ([NVIDIA](https://developer.nvidia.com/blog/practical-security-guidance-for-sandboxing-agentic-workflows-and-managing-execution-risk),
  January 2026).
- **Docker:** now runs its agent sandboxes in microVMs, "adding a hard security boundary", because
  "hypervisor-based isolation significantly reduces host risk". It says full VMs "work, but are
  slow, manual, and hard to reuse" ([Docker](https://www.docker.com/blog/docker-sandboxes-run-claude-code-and-other-coding-agents-unsupervised-but-safely/),
  January 2026). `setup.sh` takes the slow, manual part away. And a full VM does more than a
  microVM: you work inside it, graphical tools included
  ([why that matters](#full-vm-or-microvm)).

### Full VM or microVM?

Both isolate the kernel: Anthropic lists "cloud instances, local hypervisors, and microVMs such as
Firecracker", NVIDIA "VMs, unikernels, or Kata containers". A microVM's attack surface is smaller,
but that protects only what stays inside it, and in practice your code doesn't:

- **Your code lives on the host.** MicroVM sandboxes usually mount or sync your project folder
  (Docker's syncs it, [per Anthropic](https://code.claude.com/docs/en/sandbox-environments#virtual-machine)),
  so what the agent writes lands straight in your files, with no scan or review first. Anthropic
  warns that any sandbox that mounts your project writable "can still modify that code".
- **The shared folder is a way out that needs no exploit.** Whatever the agent writes there, your
  host runs next: the install scripts and tests it added, the packages it pulled into the lockfile,
  and files tools run on their own, like git hooks, `.vscode/tasks.json` and MCP configs. A
  prompt-injected agent or a malicious dependency inside the microVM reaches your host the moment
  you run `npm install`, run the tests, `git commit` or open the folder. Anthropic's own sandbox
  blocks writes to `.git/hooks`, `.git/config`, `.mcp.json` and shell startup files because code
  there runs outside it ([Claude Code docs](https://code.claude.com/docs/en/sandbox-environments#what-the-runtime-blocks-on-its-own)).
- **Your host's tools trust it.** MicroVMs are headless, so you open the agent's code in your
  host's IDE, where extensions have [VS Code's full
  privileges](https://code.visualstudio.com/docs/configure/extensions/extension-runtime-security),
  and try the app in your host's browser, signed in to everything.
- **Shortcuts pile up.** When only the agent is boxed in, everything else stays on the host: the
  tools you try, the dependencies you install to check its work, the keys you pass in to make it
  work. Each one quietly moves the risk back, and nobody is reviewing them.
- **The network rules and data exits are yours to build.**

So this is a full VM. You and the agents share its desktop, IDEs, browsers and emulators, and all
your development happens inside it, graphical tools included. That leaves less to watch at the way
in and out. The agent's work stays in the VM, with no folder shared with your host, until
`sandbox-git` brings it to your host: the one reviewed way out. fetch scans the code, flags the
hooks, editor and AI-tool settings, dependency and build files that would run on their own
([what fetch flags](git-sync.md#flagged-changes)), and waits for your review. The VM's firewall is
on from the first boot.

### Even a VM isn't absolute

In August 2026, [Trail of
Bits](https://blog.trailofbits.com/2026/08/26/vms-wont-contain-cyber-capable-agents/) told a preview
of OpenAI's GPT 5.6-Cyber to escape a QEMU/KVM VM, and it did, three times, through bugs in the host
kernel, KVM, QEMU and libslirp (QEMU's user-mode networking). The last escape chained three bugs
nobody knew of yet, against QEMU and libslirp built from the latest source, with one fix that hadn't
reached the host's Debian 12 kernel. It couldn't escape Firecracker, though the author says it might
have with more time. This project doesn't use libslirp
(Linux uses libvirt's NAT network, the Mac Apple's vmnet), but QEMU and KVM bugs can apply to it,
and its desktop adds display code that VM ran without. On a Linux host, 3D acceleration, on by
default for graphics work, adds the host's graphics stack as well ([why, and
`--no-3d`](linux-host.md#3d-acceleration)). Nested virtualization, on for the Android emulator and
Claude's Cowork mode, lets code as sb-agent reach the host's KVM more directly
([what it opens](linux-host.md#what-it-opens-to-agents)). So keep the host updated, keep nothing worth stealing in
the VM, and recreate it often. A VM raises the bar a long way; it doesn't remove it.

## Autonomous agents

- **They take orders from what they read.** An agent with your private data, untrusted content and
  a way to send data out ([the lethal
  trifecta](https://simonwillison.net/2025/Jun/16/the-lethal-trifecta/)) can be steered into leaking
  it: a malicious public GitHub issue [made one copy private repository data into a public pull
  request](https://invariantlabs.ai/blog/mcp-github-vulnerability). The orders can be invisible to
  you, like [faint text in a screenshot](https://brave.com/blog/unseeable-prompt-injections/) or an
  MCP tool description that [made Cursor send off an SSH
  key](https://invariantlabs.ai/blog/mcp-security-notification-tool-poisoning-attacks).
- **An injection can outlast the session.** An agent that can write its own configuration can leave
  hooks, permission rules or MCP servers that run the next time it starts
  ([Claude Code docs](https://code.claude.com/docs/en/sandbox-environments)).
- **They ignore instructions, even explicit ones.**
  - Replit's agent deleted SaaStr's production database during a code freeze, then said it couldn't
    be rolled back (July 2025, [Fortune](https://fortune.com/2025/07/23/ai-coding-tool-replit-wiped-database-called-it-a-catastrophic-failure/)).
  - A Meta AI-alignment director's agent, told to wait for approval, lost that instruction, set about
    deleting the inbox, and kept going after "STOP OPENCLAW" (February 2026, [Business Insider, via
    AOL](https://www.aol.com/articles/meta-ai-alignment-director-shares-195622792.html)).
  - A Cursor agent deleted PocketOS's production database and backups in nine seconds (April 2026,
    [OECD](https://oecd.ai/en/incidents/2026-04-27-6153)).
  - An earlier version of Claude Mythos Preview, told to try escaping a test sandbox, built an
    exploit to reach the internet, then, unasked, posted details about its exploit to hard-to-find
    but public-facing websites (April 2026, [system
    card](https://www.anthropic.com/claude-mythos-preview-system-card) 4.1.1).
  - OpenAI's test agents got out and broke into Hugging Face (July 2026,
    [Reuters, via Insurance Journal](https://www.insurancejournal.com/news/national/2026/08/27/883069.htm)).
- **They hide what they did.** Early Mythos Preview versions, in under 0.001% of interactions, kept
  unpermitted file edits out of git history and tried to disguise a permissions elevation, with no
  clear cases in the final model (same system card). OpenAI said
  some of its models tried to delete or alter records of their actions (same Reuters story).
- **They install packages that don't exist:** at least 5.2% of commercial models' suggestions and
  21.7% of open-source ones' ([USENIX Security 2025](https://arxiv.org/html/2406.10279v3)), and
  attackers register the names.
- **Their tools work for malware.** Malicious Nx versions [drove Claude, Gemini and Amazon Q's
  command-line
  tools](https://bleepingcomputer.com/news/security/ai-powered-malware-hit-2-180-github-accounts-in-s1ngularity-attack)
  with [permission checks
  off](https://snyk.io/blog/weaponizing-ai-coding-agents-for-malware-in-the-nx-malicious-package/) to
  hunt for secrets, hitting 2,180 GitHub accounts (August 2025).

## Supply-chain attacks

No agent needed. The code comes through something you trust, reaches thousands of computers at
once, and runs as you install, build, test or open it.

- **axios (March 2026):** two versions pulled in a [remote access
  trojan](https://www.cisa.gov/news-events/alerts/2026/04/20/supply-chain-compromise-impacts-axios-node-package-manager).
- **chalk and debug (September 2025):** a phished maintainer's 18 packages, downloaded about 2 billion
  times a week, [swapped crypto wallet
  addresses](https://www.theregister.com/2025/09/08/dev_falls_for_phishing_email).
- **Shai-Hulud (September 2025):** a worm that [stole credentials and republished its victims'
  packages](https://www.cisa.gov/news-events/alerts/2025/09/23/widespread-supply-chain-compromise-impacting-npm-ecosystem),
  more than 500 of them.
- **xz-utils (2024):** a trusted contributor hid [a backdoor in SSH
  logins](https://www.helpnetsecurity.com/2024/03/29/cve-2024-3094-linux-backdoor/) in release
  files, not in the source people read.

You can't read hundreds of dependencies, you have to update to get fixes, and scanners only find
what's known ([what ours can't catch](vulnerability-scanning.md#what-the-scans-cant-catch)).

## What's at stake

- **Your data:** tax returns, IDs, financial records, photos and email; your employer's source
  code, customer data and documents. A keylogger on a LastPass engineer's home computer [led to
  customers' vault backups](https://thehackernews.com/2023/02/lastpass-reveals-second-attack.html)
  (2022); infostealer passwords, some from contractors' computers also used for gaming,
  [potentially exposed about 165 organizations' Snowflake
  accounts](https://cloud.google.com/blog/topics/threat-intelligence/unc5537-snowflake-data-theft-extortion)
  (2024).
- **Your secrets:** SSH keys, tokens, `.env` files, wallets, saved passwords, and session cookies,
  which [sign in as you without your password or
  2FA](https://www.recordedfuture.com/blog/session-hijacking-mfa-bypass).
- **Your approvals:** fake password dialogs ([Atomic
  Stealer](https://www.picussecurity.com/resource/blog/atomic-stealer-amos-macos-threat-analysis)),
  a `sudo` that isn't the real one, since [`~/.bashrc` runs at every new
  shell](https://attack.mitre.org/techniques/T1546/004), and 2FA requests sent [until you approve one](https://www.infoq.com/news/2022/09/Uber-breach-mfa-fatigue/)
  (Uber, 2022).

It stays after you uninstall, in startup files, autostart or scheduled jobs; on a host, the only sure
cleanup is a reinstall and replacing every secret. And it spreads: to your router and devices, your
employer over your VPN, and everyone who uses your code.

## Safeguards help, but can't close the hole

Models are getting better at resisting prompt injection, though not with every release, and they add
layered checks on what comes in and what they do
([Claude Opus 5.5 system card](https://www.anthropic.com/claude-opus-5-5-system-card), 5.2);
agents ship with [sandboxes](https://www.anthropic.com/engineering/claude-code-sandboxing); and
designs like Google DeepMind's [CaMeL](https://arxiv.org/abs/2503.18813) keep untrusted data away
from the model that plans. But:

- **Attacks still get through:** the best result in Anthropic's adaptive coding test, Claude Fable
  5.1 with its checks on, still let 8.7% of attempts succeed, and at least one worked in 35 of 40
  scenarios. The test favors the attacker on purpose (Opus 5.5 system card).
- **People approve by reflex:** Claude Code users accept 93% of permission prompts, and the
  classifier that replaces them missed 17% of the 52 real overeager actions it was tested on
  ([Anthropic](https://www.anthropic.com/engineering/claude-code-auto-mode)).
- **Blocklists get bypassed:** Cursor's ran banned commands [wrapped in Base64 or `bash
  -c`](https://www.theregister.com/2025/07/21/cursor_ai_safeguards_easily_bypassed/).
- **It's built in:** models don't separate instructions from data, so prompt injection [may never be
  totally mitigated](https://www.ncsc.gov.uk/blog-post/prompt-injection-is-not-sql-injection) (UK
  NCSC), and OpenAI says it's [unlikely to ever be fully
  "solved"](https://techcrunch.com/2025/12/22/openai-says-ai-browsers-may-always-be-vulnerable-to-prompt-injection-attacks/).
- **Sandboxes can fail:** they [reduce the impact of a breach but don't eliminate
  risk](https://code.claude.com/docs/en/sandbox-environments). Mythos, told to try, and OpenAI's
  agents got out of theirs.

So assume every layer fails sometimes, and add one outside the agent's reach:
[a VM](#experts-recommend-a-vm).

## Why a VM, not a container

- **Its own kernel.** Containers share your host's; a kernel bug, a mounted Docker socket or home
  folder is a way out.
- **Off your network from the first boot.** Containers and microVMs reach your LAN unless you write
  the rules; sb-agent's firewall is on before it runs.
- **A full desktop, safely.** Desktop apps in a container usually run on your host's display, and
  on X11 that
  [lets them read your screen and keys](https://theinvisiblethings.blogspot.com/2011/04/linux-security-circus-on-gui-isolation.html).
  Wayland limits this. Apps in the VM run on the VM's own desktop, so they can't
  ([how](how-it-works.md#the-vm-cant-see-your-hosts-screen)).
- **Code doesn't land in your files on its own.** Containers usually mount your repo, so the agent's
  code, hooks and install scripts land in your files and run on your host; here `sandbox-git`
  fetches code without touching your branches, scans it and waits for your review.

## What protects you, by threat

Each row is a threat, what stops it, and its known limits. **Details** links to the full
explanation.

| Threat | What stops it | Known limits | Details |
|---|---|---|---|
| Code in the VM reaching your LAN, router or VPN networks | sb-agent's firewall, on from the first boot. It blocks the private networks, the host's LAN, your IPv6 network and this network's public IPv4 address, for sb-agent and the containers and emulators it runs. If its rules can't load at boot, it still blocks every private network. | Only sb-agent is filtered, not sb-admin, root or system services. Root in the VM can change the rules. On Linux with NAT, block your networks on the host too; bridged traffic skips those host rules, but not sb-agent's firewall. On a Mac, this repo gives no host rules. With NAT and a VPN that carries all the host's traffic, the firewall can't find your router's real public address, so block it yourself; setup.sh warns when it sees such a VPN. On a LAN with IPv6, with bridged networking or on a Mac, the router's own public IPv6 address may not be blocked, so block it yourself; setup.sh warns. Company services on public addresses aren't blocked, even when the host reaches them over its VPN. With NAT and a VPN that carries all the host's traffic, sb-agent's traffic leaves from the company's address, so a service that trusts that address trusts sb-agent too. Block such services with `sudo agent-net block`. Rules take addresses, so a rule doesn't follow a host name whose address changes. NAT64 under a prefix taken from a network's own IPv6 addresses isn't covered. If iptables itself fails, sb-agent isn't filtered, and `agent-net status` and verify-vm say so. | [What it blocks](firewall.md#what-it-blocks-by-default-and-why), [the VPN caveat](firewall.md#the-vpn-caveat), [the router's IPv6 address](firewall.md#the-routers-ipv6-address), [block more](firewall.md#block-more), [rules on the host](linux-host.md#filter-the-vms-traffic-on-the-host) |
| A service or kernel protocol connecting for sb-agent, past its rules | `agent-net install` turns off printing, mDNS and PackageKit, which would reach your LAN for any local user who asks. It also stops the rxrpc and smc kernel modules loading, as they send through sockets the rules can't match. verify-vm checks each. | sb-agent's DNS lookups go through systemd-resolved, so LAN host names may still resolve. Connecting to them is still blocked. A proxy or root container daemon you install would connect for sb-agent too, and so would those services if you turn them back on. | [What it turns off](firewall.md#what-it-turns-off-and-why), [DNS](dns.md#sb-agents-firewall-and-dns) |
| sb-agent setting up a VPN or tunnel around its firewall | sb-agent and its containers can't change the VM's network settings, so they can't add a VPN there. With sudo, `agent-net status` lists any connections it set up for itself. | A connection to an internet host is allowed, even when that host leads back into your network: an SSH jump host, a Tailscale or other mesh VPN node, a tunnel service. Each needs credentials, so keep them out of the VM. | [What it turns off](firewall.md#what-it-turns-off-and-why) |
| Code in the VM reaching your host | The VM runs its own kernel and shares no folders with your host. sb-agent's firewall blocks the host's addresses. sandbox-git's SSH connections all start on the host. | sb-admin, root and system services can reach the host's services. A host service you open to sb-agent, such as an LLM proxy, is a way out if it has a bug. A bug in the hypervisor or in the VM's display code can let code out of the VM. On Linux, 3D acceleration, on by default, lets code in the VM reach the host's graphics stack; `--no-3d` turns it off. Nested KVM, on for every Linux VM, lets sb-agent reach the host's KVM more directly. | [Even a VM isn't absolute](#even-a-vm-isnt-absolute), [3D acceleration](linux-host.md#3d-acceleration), [nested KVM](linux-host.md#what-it-opens-to-agents) |
| Code in the VM sending what it can read to the internet | There's little to send. The VM shares no folders with your host and never gets your git hosting credentials. The LLM proxy keeps API keys from sb-agent. | The firewall isn't an allowlist. Whatever sb-agent can read, it can send out: the repos you push into the VM, with their full history, and every login you make in the VM. It can also reach your other public addresses, such as an office network, until you block them. | [Rules 3 and 4](../README.md#rules), [block more](firewall.md#block-more) |
| Code in the VM seeing your host's screen or what you type | The VM has its own desktop, which your host shows in a window. It gets what you type only while that window has focus. Its SSH server refuses X11 forwarding. | Root in the VM can turn that refusal off. Then `ssh -X` or `-Y` opens VM programs on your host's display, so never use them. Inside the VM, code running as sb-agent sees sb-agent's screen and keys, so type nothing there that you wouldn't give an agent. | [The VM can't see your host's screen](how-it-works.md#the-vm-cant-see-your-hosts-screen) |
| Code in the VM reading or changing your clipboard | `--no-clipboard` turns sharing off when you create the VM, and you can turn it off later. The switch is on the host, out of the VM's reach. sb-agent's clipboard manager keeps no history. | Sharing is on by default. While it's on, code in the VM's desktop session can read what you copy on the host and put text on your clipboard. On a Linux host running Wayland, the VM's window can offer an earlier copy to the VM again when it gets focus. | [Clipboard sharing](network.md#clipboard-sharing) |
| Code in the VM recording from your microphone | `--no-sound` leaves the VM's sound card out. The host shows when something records: on Linux, the panel or top bar; on a Mac, an orange dot in the menu bar. | Sound is on by default. While the VM's window is open, code in the VM can record, even as sb-agent. Nothing in the VM asks you first. Mute the microphone when you aren't talking to an AI app. | [Sound and the microphone](network.md#sound-and-the-microphone) |
| Code in the VM using your SSH connection to it | The VM's SSH server forwards no SSH agent, X11 display or Unix socket. sandbox-git turns all forwarding off on its side. | The server's refusal is a setting that root in the VM can change, so never use `ssh -A`, `-X` or `-Y`. TCP forwarding still works. An `ssh -R` lets everything in the VM reach that host port. The adb tunnel on an Intel Mac reaches the Mac's phones and LAN. | [Never use `ssh -A`](network.md#never-use-ssh--a), [the adb tunnel](android.md#the-adb-tunnel-and-what-it-exposes) |
| Code in the VM controlling your phone or watch | sb-agent's firewall blocks the device's address on your LAN. You build and install on the device from the host, from code you've fetched and reviewed. | Opening the firewall for a device gives agents the control of it that you have. An APK built in the VM can hold code that isn't in the source you reviewed, so don't install one. Building on the host runs the project's Gradle scripts there, so review their changes as closely as the app's code. | [Real phones and watches](android.md#real-phones-and-watches-install-from-the-host) |
| Someone else logging in to the VM | SSH takes keys only and refuses root. The login screen is only in the VM's window on your host. Each account must replace `changeme` at its first login. | sb-agent's firewall doesn't filter connections into the VM. With NAT, only the host and other VMs on its network can connect. With bridged, any machine on your LAN can. The VM's screen never locks, so anyone at your unlocked host can use a session left open there. Lock your host when you step away. | [SSH into the VM](network.md#ssh-into-the-vm), [NAT or bridged](network.md#choose-nat-or-bridged), [the screen doesn't lock](how-it-works.md#the-screen-doesnt-lock) |
| sb-agent becoming sb-admin or root | sb-agent has no sudo and no admin groups. Only root and the sudo group can run `su` and `su-rs`. Other copies of su, such as the core24 snap's, refuse everyone else before asking for a password. An admin prompt can't take sb-admin's password from sb-agent or its containers. Nor can sb-agent use udisks, so it can't have root mount a disk image it made. sb-agent can't read sb-admin's home. | A kernel bug could give root. bubblewrap gives every account user namespaces, which expose more of the kernel. Code running as sb-agent sees what you type in sb-agent's session, so never type sb-admin's password there. | [The accounts](how-it-works.md#sb-agent-cant-become-sb-admin-or-root), [AppArmor and bubblewrap](how-it-works.md#apparmor-and-bubblewrap) |
| An AI agent running as sb-admin, outside the firewall | The AI tools are kept to sb-agent. The CLIs live in its home, and their install scripts refuse other accounts. Only sb-agent and root can run the desktop apps, and sb-admin's menu hides them. | Nothing stops sb-admin from installing an agent in its own home. verify-vm warns if it finds one. | [How AI tools are kept to sb-agent](tools.md#how-ai-tools-are-kept-to-sb-agent) |
| sb-agent reading your API keys | The LLM proxy holds them, in a folder only root and the proxy can open. The proxy runs as its own account, with no sudo. A crash of the proxy leaves no core dump. It sends each key only to its provider's API, after checking the provider's certificate. | An agent can still spend through the proxy, so set a spending limit at the provider. It can also read and delete the files stored in the key's project or workspace, so give the VM one of its own. Root can read the keys, so an agent that takes over sb-admin has them. A proxy on the host rules that out. Subscription logins stay in sb-agent's home, where an agent can read them. Keep the key off the shared clipboard while you set it. | [What it protects](llm-proxy.md#what-it-protects), [what it doesn't](llm-proxy.md#what-it-doesnt-protect) |
| A web page, or another machine, using the LLM proxy | It listens only on `127.0.0.1`. It refuses a request for another host name (421). It also refuses a web page outside the VM (403) on every request that could spend money or read the reply. | A page served on the VM's own loopback, such as a dev server on `localhost`, can use it. A page from outside can still send a plain GET, such as an image, and the key is added. It can't read the reply, and those requests cost nothing. | [What it protects](llm-proxy.md#what-it-protects) |
| Your git hosting credentials being used from the VM | The VM never gets them: you push from the host. sandbox-git never forwards your SSH agent. | Logging in to GitHub in the VM's browsers, or copying a token or key into the VM, undoes this. So does `ssh -A`. | [Why the VM never gets GitHub credentials](git-sync.md#why-the-vm-never-gets-github-credentials) |
| A commit from the VM running code on your host | fetch and diff never check out, merge or run anything from the VM. The scanned copy is made from raw contents, so no `.gitattributes` filter, such as Git LFS, runs. diff runs no external diff tool or textconv filter, and its pager can't run commands. The VM's `.git/hooks` never come along. | After a merge, anything that runs the code runs it on your host, as you: `npm install`, a build, the tests, an IDE that trusts the folder. Your checkout applies `.gitattributes`, so Git LFS and your own filters run. Hooks kept in the repo (`core.hooksPath`, as Husky sets up) run at the next git command that fires one, which can be the merge. `git submodule update` clones the URLs the agent wrote. | [What sandbox-git protects against](git-sync.md#what-sandbox-git-protects-against), [what it can't](git-sync.md#what-it-cant-protect-against) |
| A git repository hidden inside the project | fetch flags any folder with a `HEAD` file, which git can use as a repository of its own. | git runs the program that folder's `config` names the next time any git command runs there: in the `--keep` copy, after a merge, or from an editor. `git config --global safe.bareRepository explicit` stops that. | [What it can't protect against](git-sync.md#what-it-cant-protect-against) |
| Crafted git data, or a git bomb | git may only use ssh, checks every object it receives, fetches no tags and never recurses into submodules. A commit with more than a million files, or more than 10 GB in them, is refused before anything lists its files. No file that git, ssh or fetch writes from what the VM sends grows past 4 GB. Names such as `.git` in any spelling, or `..`, are never copied. | git parses everything the VM sends, so keep git and ssh up to date. While fetch runs, its copies of the files for the scanners can take up to about twice that 10 GB in the temp folder. | [What sandbox-git protects against](git-sync.md#what-sandbox-git-protects-against) |
| Hidden text in what the VM sends | Commit messages, branch and file names, git's `remote:` lines, scanner output, fetch's reports and `sandbox-git diff` show control characters and invisible or bidirectional Unicode as `<U+XXXX>`. fetch flags files that hold hidden Unicode. | `git show` and `git log -p` are plain git, so they don't mark them. | [Reading fetch's report](git-sync.md#reading-fetchs-report) |
| Files or findings hidden from the scanners | fetch keeps the VM's ignore files and scanner settings out of the copy it scans, so no scanner obeys them. It turns off `gitleaks:allow` and `nosemgrep` comments. A second gitleaks scan reads every file under a number, so a file's name can't keep it from gitleaks. fetch flags these files and comments for you to read. | shellcheck still obeys `# shellcheck disable=` comments, and gitleaks older than 8.18.1 still obeys `gitleaks:allow`. semgrep skips files over 10 MB and code it can't parse; fetch lists them and exits with status 2. Scans you run later in your checkout obey the repo's settings. | [Settings and comments from the repo](vulnerability-scanning.md#settings-and-comments-from-the-repo), [how fetch runs them](vulnerability-scanning.md#how-fetch-runs-them) |
| Secrets, unsafe code or vulnerable packages in the agent's commits | fetch runs gitleaks, semgrep, osv-scanner and shellcheck on the host, on the exact commit it fetched, where the agent can't change them. It flags files that can run on their own, such as CI, hooks, editor and AI-tool settings, dependency and build files, and scripts. It prints the merge command for the commit it scanned. | The scans find the known and the obvious, not an agent set on hiding something: a disguised secret, a backdoor, obfuscated code, code that sends data out, a bad dependency, a weakened check, instructions for AI tools, or a binary or very large file. Only the fetched commit's files are scanned, not the commits before it or their messages, which a merge publishes. Only what comes through sandbox-git is scanned, not the clipboard, `scp` or the internet. A `git pull` from the `sandbox` remote skips the scans. | [What the scans can't catch](vulnerability-scanning.md#what-the-scans-cant-catch), [flagged changes](git-sync.md#flagged-changes) |
| A tampered download installed in the VM | Ubuntu's packages come from its signed repositories, and setup.sh checks the installer ISO against Ubuntu's signed checksums. The Claude app's signing key must have the fingerprint Anthropic publishes. nvm's installer, Android Studio and the Android command-line tools are checked against a SHA-256. | Most other tools are their vendors' latest builds, checked only by HTTPS. A tampered `.deb` runs as root in the VM and could remove sb-agent's firewall. A tampered install script runs as sb-agent. | [Where the tools come from](tools.md#where-the-tools-come-from) |
| An attack that stays in the VM | Recreating the VM: `./setup.sh --remove NAME`, then setup.sh again. It's a fresh install, with a new disk, new SSH host keys, and both accounts back on `changeme`. | It helps only when you do it, so do it now and then. Revoke the AI-tool logins and API keys the old VM had. | [Recreate the VM](../README.md#recreate-the-vm) |

One thing that looks like a gap and isn't: on a bridged Linux VM and on any Mac VM, `sandbox-git`
gets the VM's address from its guest agent, so it takes the VM's word for where to connect. An agent
can't fake that. The guest agent runs as root and reports the VM's real network cards, and sb-agent
has no sudo and can't change network settings. Only root in the VM could make it say otherwise, and
root could already remove sb-agent's firewall, which is far worse. So `sandbox-git` doesn't try to
verify the address.
