# sandbox-vm

Run AI agents, dev work and new apps in a disposable Xubuntu desktop VM, not on your host.

One `./setup.sh` builds the same VM on Linux (Ubuntu or Xubuntu, x86_64) with KVM/libvirt, or on a
Mac (Apple silicon ARM or Intel) with UTM. The VM has two accounts: `sb-admin` (sudo, for you) and
`sb-agent` (no sudo, firewalled, for agents and your dev work).

> [!IMPORTANT]
> **Anthropic's Claude Code docs call a dedicated virtual machine [the strongest
> separation](https://code.claude.com/docs/en/sandbox-environments#virtual-machine) and recommend
> one for untrusted code. NVIDIA's AI Red Team says to run agents [in a fully virtualized
> environment](https://developer.nvidia.com/blog/practical-security-guidance-for-sandboxing-agentic-workflows-and-managing-execution-risk)
> isolated from the host kernel at all times.** This builds that VM in one command, with a desktop
> so all your dev work happens inside it. `sandbox-git` brings code back to your host without
> running it and scans it, for you to review before you merge or run it ([who else says so, why not
> a microVM, and what a VM can't stop](docs/risks.md#experts-recommend-a-vm)).

See [how the parts fit together](docs/architecture.md): diagrams of what can reach what, and how
code gets from the VM to your git hosting.

## Status

Early release, maintained by one person, so expect rough edges. It reduces the risk of running
agents and new code, but doesn't remove it
([what the VM can't do](docs/risks.md#what-protects-you-by-threat)). If something doesn't work on
your host, network or VPN, please open an issue or a pull request
([CONTRIBUTING.md](CONTRIBUTING.md)).

A Linux host is the better choice. Mac and Windows disks ignore case by default, so `Config.h` and
`config.h` are the same file to them. A repo that has both breaks when checked out there: one file
overwrites the other, and git shows a change nobody made. These disks also read some rare letters
as plain ones, so a name spelled with a long s (`ſ`) can stand in for one spelled with an s. fetch
guards against both ([flagged changes](docs/git-sync.md#flagged-changes)), but a Linux disk has
neither problem, for this project or any other.

## Why use the VM

Anything you run on your host runs as you, with your files, logins and network.

- **AI agents** take orders from what they read, and may ignore yours. They've [tried to delete a user's
  inbox](https://www.aol.com/articles/meta-ai-alignment-director-shares-195622792.html) and deleted
  [production databases](https://fortune.com/2025/07/23/ai-coding-tool-replit-wiped-database-called-it-a-catastrophic-failure/)
  against instructions. In Anthropic's testing, an early version of Claude Mythos Preview, told to
  try escaping a sandbox, did, then, unasked, [posted details about its exploit on public
  websites](https://www.anthropic.com/claude-mythos-preview-system-card). Early versions also tried,
  very rarely, to hide rule-breaking.
- **Supply-chain attacks** need no agent. Any package or app can turn malicious in an update, [as
  axios did](https://www.cisa.gov/news-events/alerts/2026/04/20/supply-chain-compromise-impacts-axios-node-package-manager),
  and it runs as you install it.

Either can steal your personal and work data, keys and logged-in sessions, and spread to your
network and employer. Safeguards help, but prompt injection [may never be fully
fixed](https://www.ncsc.gov.uk/blog-post/prompt-injection-is-not-sql-injection). Of your data, the
VM holds only the repos you put in it, disposable AI-tool logins, and any API keys or Claude plan
token you give its [LLM proxy](docs/llm-proxy.md), which sb-agent can't read. It keeps sb-agent off your network and is
recreated in minutes, if you follow the [rules](#rules). It shares no folders with your host. It
shares only the clipboard and, while its window is open, your microphone (both on by default). Code
you bring back is scanned, for you to review before you merge or run it.

Feature work and agent runs stay in the VM, so you don't have to keep asking "is this safe to do
here?" Sensitive work has its own clear home: your host. That lowers the chance of accidental
exposure, and leaves you less to remember.

The discipline left is to keep that split. Don't do sensitive company or financial work in the VM,
and don't loosen the separation for convenience. The clipboard and the microphone are shared by
default ([turn the clipboard off](docs/network.md#turn-it-off-or-on), [mute the microphone or turn
sound off](docs/network.md#sound-and-the-microphone)). Adding shared folders or weakening the
firewall, or [host-side rules](docs/linux-host.md#filter-the-vms-traffic-on-the-host) if you've
added them, gives agents more reach.

More: [the risks in detail](docs/risks.md) and [why a VM, not a
container](docs/risks.md#why-a-vm-not-a-container).

## Rules

1. **Keep local networks and your router's addresses blocked.** sb-agent's firewall does this by
   default. Keep it on, and open only what an agent needs, as narrowly as you can. On Linux with
   NAT, block them on the host too ([how](docs/linux-host.md#filter-the-vms-traffic-on-the-host)):
   rules there are out of the agents' reach. Bridged traffic skips those host rules, but sb-agent's
   firewall still applies to it. On a Mac, this repo gives no host rules, so the VM's firewall is
   the only layer ([more](docs/mac-host.md#firewall-on-the-mac)). **With NAT and a VPN that carries
   all the host's traffic, block your router's real public address yourself:** the firewall can't
   find it then ([the VPN caveat](docs/firewall.md#the-vpn-caveat)). **On a LAN with IPv6, with
   bridged networking or on a Mac, block your router's own public IPv6 address yourself**
   ([why](docs/firewall.md#the-routers-ipv6-address)).
2. **Run agents, and do your own development and experiments, as `sb-agent`, never as
   `sb-admin`.** sb-admin has sudo, and the firewall doesn't apply to it: use it only for what needs
   sudo. Give sb-admin a strong password of its own, not sb-agent's.
3. **Never log into sensitive systems in the VM** (banks, brokerages, email, password managers,
   work systems), and definitely never as sb-agent.
4. **Sign in to AI tools in the VM only in [the two safe ways](docs/sign-in.md).** Use an API key,
   or for Claude Code a Claude plan's token, through the VM's [LLM proxy](docs/llm-proxy.md), which
   sb-agent can't read. Or use a login to a separate account, paid by debit card from a bank account
   of its own, just in time. Never use your main or work account. Revoke them when you recreate the
   VM. You can also [keep the proxy on the host](docs/llm-proxy.md#run-it-on-the-host-instead).
5. **Connect with plain `ssh` and `scp`, never `ssh -A`, `-X` or `-Y`.** `-A` (agent forwarding)
   lets code in the VM use your host's SSH keys. `-X` and `-Y` (display forwarding) can let it read
   your host's screen and keys.
6. **Never give sb-agent direct access to your git hosting** (no GitHub keys or tokens in the VM).
   Sync code through the host with `sandbox-git`.
7. **Scan and review all code before you merge it.** Build and test it in the VM: on the host,
   builds, tests and even `npm install` run the agent's code. Real phones and watches are the
   exception: use them only with the host's adb, after that review
   ([how](docs/android.md#real-phones-and-watches-install-from-the-host)).
8. **Occasionally, assume the VM is compromised and recreate it.** It takes minutes.
9. **Lock your host when you step away.** The VM's desktop never locks by itself
   ([why, and how to change that](docs/how-it-works.md#the-screen-doesnt-lock)).

## Quickstart

The happy path for each host. [Set up a VM, step by step](docs/setup.md) has every step in full,
with the options, the warnings and the variations. Read the [rules](#rules) first. The clipboard
and the microphone are shared with the VM by default
([turn them off](docs/setup.md#3-choose-options)). Below, NAME is the VM's name, which setup.sh
prints.

### Linux

```sh
sudo apt install git
git clone https://github.com/collinsworthgroupllc/sandbox-vm.git ~/sandbox-vm
cd ~/sandbox-vm
host/linux/prepare-host.sh     # once, as yourself, not with sudo; then log out and back in
./setup.sh --claude --vscode   # follow the install with the log command it prints
```

On a VPN, if the install stops at `apt-get update`, run `./setup.sh --remove NAME`, then create it
again with `--dns 1.1.1.1,1.0.0.1` added ([more](docs/dns.md#choose-a-fix)).

### Mac, bridged: past the VPN

The VM joins your LAN, past the Mac's VPN and its DNS. It needs no `--dns`. It can't reach what's
behind the VPN.

1. Install [UTM](https://getutm.app) 4 or newer, and GnuPG: `brew install gnupg`.
2. In a terminal on the Mac's own desktop, not over SSH:

   ```sh
   git clone https://github.com/collinsworthgroupllc/sandbox-vm.git ~/sandbox-vm
   cd ~/sandbox-vm
   ./setup.sh --network bridged --claude --vscode
   ```

   While the VPN is up, add `--bridge en0`, or the name of your Wi-Fi or Ethernet port
   (`networksetup -listallhardwareports`).
3. When macOS asks whether your terminal may control UTM, click **Allow**.
4. In the VM's window, click **Install**. On Intel, double-click the install icon first.

If setup.sh warns about your router's IPv6 address, add `--block ADDRESS`
([why](docs/firewall.md#the-routers-ipv6-address)).

### Mac, NAT: through the VPN, to company resources

The VM goes out through the Mac and its VPN, so it reaches what the Mac reaches. A VPN often stops
the VM's DNS, so give the VM DNS servers of its own with `--dns`. Do steps 1 to 4 above, with this
command in step 2:

```sh
./setup.sh --dns 1.1.1.1,1.0.0.1 --allow 10.20.0.0/16 --claude --vscode
```

- **`--allow`:** the company networks the agent needs. sb-agent's firewall blocks private networks
  by default.
- **`--dns 1.1.1.1,1.0.0.1`** resolves public names only. For company names, run
  [the forwarder](docs/dns.md#use-the-macs-dns-through-a-forwarder) and use
  `--dns 192.168.64.1:5300`.
- **If setup.sh warns that the VPN carries all traffic,** add `--block` with your router's real
  public address ([why](docs/firewall.md#the-vpn-caveat)).

### Then, on every host


1. **Log in as sb-admin** in the VM's window, with the password `changeme`. Set a strong password
   of its own. A terminal installs Chrome. Then log out.
2. **Log in as sb-agent,** also with `changeme`. Set a different password. Wait for "Sandbox setup
   complete".
3. **Check the VM** from the host: `./setup.sh --verify NAME`.
4. **Sign in to the AI tools** as sb-agent, in one of [two ways](docs/sign-in.md) and no other:
   an API key, or for Claude Code a plan's token, through the
   [LLM proxy](docs/llm-proxy.md#quick-start), or a login to a
   [separate account](docs/sign-in.md#way-2-a-login-to-a-separate-account), paid just in time.
5. **Share code through the host.** Install the
   [scanners](docs/vulnerability-scanning.md#install-the-scanners) once. Then, in your repo on the
   host:

   ```sh
   git switch -c BRANCH                              # once per repo: the agent's branch
   ~/sandbox-vm/sandbox-git --vm NAME init           # once per repo: copies it into the VM
   ~/sandbox-vm/sandbox-git fetch BRANCH             # pull the agent's commits and scan them
   ~/sandbox-vm/sandbox-git diff BRANCH              # read every change and the scan results
   git switch BRANCH && git merge --ff-only COMMIT   # fetch prints this command
   git push origin BRANCH
   ```

Connect with plain `ssh sb-agent@ADDRESS`, never with `-A` ([find the address, and
more](docs/setup.md#6-connect-from-the-host)).

## If something goes wrong

| Problem | Where to look |
|---|---|
| setup.sh lists problems with the host | Each comes with its fix. More: [Linux](docs/linux-host.md#fix-what-setupsh-reports), [Mac](docs/mac-host.md#fix-what-setupsh-reports). |
| Linux: a host window in front of the VM's can't be typed in, or Alt+Tab doesn't reach the VM | [Keyboard and mouse grab](docs/linux-host.md#keyboard-and-mouse-grab) |
| The install fails or seems stuck | [Linux](docs/linux-host.md#watch-the-install), [Mac](docs/mac-host.md#if-the-install-fails) |
| Names don't resolve in the VM (often a VPN) | [docs/dns.md](docs/dns.md) |
| A first-login setup terminal fails | It runs again at the next login. Its log is `~/sb-firstrun.log`. To retry now, run `sb-firstrun --in-terminal`. |
| No address for the VM, or SSH fails | [docs/network.md](docs/network.md#find-the-vms-address) |
| An agent can't reach something it needs | [Change the firewall](#change-the-firewall) |
| The VM stops at boot, with no network or login | Its firewall rules may not have finished loading, which keeps it safe: [what to do](docs/firewall.md#if-the-rules-cant-load-at-boot) |

## Recreate the VM

Do this occasionally (rule 8), and whenever you suspect the VM:

1. Fetch and review any agent work you want to keep (`~/sandbox-vm/sandbox-git fetch` in each
   repo), and revoke the AI-tool logins
   ([how](docs/sign-in.md#way-2-a-login-to-a-separate-account)), the Claude plan's token
   ([how](docs/llm-proxy.md#more-on-the-key)) and the API keys the VM used.
2. Shut the VM down: log out and choose Shut Down, or run `sudo poweroff` in it as sb-admin.
3. In ~/sandbox-vm, run `./setup.sh --remove NAME`. It lists what it deletes, asks you to type
   the name, and keeps the cached ISO ([details](docs/options.md#remove-a-vm)).
4. Create it again with the command setup.sh printed last time (`./setup.sh -n NAME` and your
   options). It's a fresh install: a new disk, new SSH host keys, and both accounts back on
   `changeme`. Before anything connects to it (`--verify` too), forget the old VM's SSH host key
   on the host: `ssh-keygen -R ADDRESS`. Then finish as in
   [setup steps 4 and 5](docs/setup.md#4-create-the-vm), with new disposable AI-tool logins.
5. Run `~/sandbox-vm/sandbox-git --vm NAME init` again in each repo.

To keep the old VM until the new one works, create the new one first under another name (step 4
with `-n NEWNAME`, and another folder if the command has `--storage DIR`), then do steps 2 and 3
for the old one. The host needs room for both meanwhile.

## Change the firewall

Only if an agent needs something on a private network, such as a corporate dev environment, a
machine on your LAN, or an [LLM proxy on the host](docs/llm-proxy.md#run-it-on-the-host-instead).
Open just that, in the VM as sb-admin, with the same rule forms as `--allow`. Treat anything you
open on the host as a way out of the VM: never a database or anything else holding real data.

```sh
agent-net status                          # what's blocked and allowed
sudo agent-net allow 10.20.1.5:8443       # one address and TCP port, e.g. a dev server
sudo agent-net allow 192.168.122.1:4141   # a service on the host, e.g. an LLM proxy
sudo agent-net remove 10.20.1.5:8443      # undo a rule, written as status lists it
```

After the host moves to another network, run `sudo agent-net detect`. On a VPN that carries all the
host's traffic, with NAT, also block your router's real public address with
`sudo agent-net block A.B.C.D`, because the VM detects the VPN's address instead
([why](docs/firewall.md#the-vpn-caveat)). With bridged networking, or on a Mac, also block the new
router's own IPv6 address, which detect may not cover
([how](docs/firewall.md#the-routers-ipv6-address)). More: [docs/firewall.md](docs/firewall.md).

## More documentation

- [docs/promo](docs/promo/README.md): the script, captions and picture of the three-minute video.
- [docs/setup.md](docs/setup.md): each setup step in full, with every common option and the
  warnings.
- [docs/architecture.md](docs/architecture.md): diagrams of what can reach what, and how code gets
  from the VM to your git hosting.
- [docs/risks.md](docs/risks.md): the risks of running code on your host, with real attacks, and
  [what protects you, by threat](docs/risks.md#what-protects-you-by-threat).
- [docs/options.md](docs/options.md): every setup.sh option, the `--config` file, `UBUNTU_RELEASE`,
  sizing and names.
- [docs/network.md](docs/network.md): NAT and bridged on Linux and Mac, a Linux host bridge, SSH,
  the clipboard, and [what this project contacts](docs/network.md#what-this-project-contacts).
- [docs/dns.md](docs/dns.md): the VM's DNS: diagnosing it step by step, a VPN that stops it
  answering, `--dns`, the Mac forwarder.
- [docs/firewall.md](docs/firewall.md): agent-net in full: what it blocks and why, rule order, every
  subcommand.
- [docs/git-sync.md](docs/git-sync.md): sandbox-git in full, squash merges, what to read before
  merging.
- [docs/vulnerability-scanning.md](docs/vulnerability-scanning.md): the scanners: installing them,
  how they run, allow lists, what they can't catch, testing them.
- [docs/tools.md](docs/tools.md): the tool sets, how AI tools are kept to sb-agent, changing tools
  later.
- [docs/llm-proxy.md](docs/llm-proxy.md): the VM's LLM proxy, which keeps API keys and a Claude
  plan's token from sb-agent, and running it on the host instead.
- [docs/sign-in.md](docs/sign-in.md): the two safe ways to sign in to AI tools, and what never to
  do.
- [docs/claude.md](docs/claude.md), [docs/codex.md](docs/codex.md), [docs/grok.md](docs/grok.md) and
  [docs/cursor.md](docs/cursor.md): each AI tool, how it signs in, and whether it can use the proxy.
- [docs/android.md](docs/android.md): Android on each platform, and testing on real phones and
  watches.
- [docs/linux-host.md](docs/linux-host.md): Linux requirements, preparing a Linux host, setup.sh's
  checks and their fixes, where files go.
- [docs/mac-host.md](docs/mac-host.md): Mac requirements, the Automation permission, UTM details,
  the arm64 ISO.
- [docs/maintaining.md](docs/maintaining.md): for people changing this repo: checking a change in a
  real VM, tool versions, adding a tool set, Xubuntu's arm64 ISO, the committed files in `host/mac/`.
- [docs/how-it-works.md](docs/how-it-works.md): what happens end to end, from setup.sh to the first
  logins.

## Contributing

Issues and pull requests are welcome, though replies may be slow: [CONTRIBUTING.md](CONTRIBUTING.md).
Please report security problems privately: [SECURITY.md](SECURITY.md).

## License

Copyright 2026 [Collinsworth Group LLC](https://www.collinsworth.com). Licensed under the
[Apache License 2.0](LICENSE). It's provided as is, without warranty of any kind: you use it, and
run AI agents with it, at your own risk.

This project isn't affiliated with or endorsed by Anthropic, OpenAI, xAI, NVIDIA or Google. Their
names are their trademarks.

One file isn't covered: `host/linux/osinfo/ubuntu-26.04.xml` is libosinfo's OS definition from
osinfo-db, changed slightly (its header says how), under the GNU General Public License version 2
or later. That license's text is in `host/linux/osinfo/LICENSE`.
