# Set up a VM, step by step

The [quickstart](../README.md#quickstart) has the short path for each host. This page has each step
in full: the options, the warnings, and what to do when the host is on a VPN. Read the
[rules](../README.md#rules) first.

## 1. Get this repo

Linux: if `git` is missing, run `sudo apt install git` first (Ubuntu and Xubuntu don't include it).
Mac: the first `git` command offers to install Apple's Command Line Tools. Accept: they also bring
`python3`, which setup.sh needs.

```sh
git clone https://github.com/collinsworthgroupllc/sandbox-vm.git ~/sandbox-vm
cd ~/sandbox-vm
```

## 2. Prepare the host (once)

**Linux** (Ubuntu or Xubuntu on x86_64, virtualization on in the BIOS/UEFI, sudo rights):

```sh
host/linux/prepare-host.sh     # as yourself, not with sudo; it asks for your password
```

It installs KVM/libvirt and adds you to the `libvirt` and `kvm` groups
([details](linux-host.md#prepare-the-host)). It also turns off the VM window's keyboard and
mouse grab, so host windows in front of the VM's can always be typed in, and Alt+Tab goes to the
host, not the VM ([impact, undo and redo](linux-host.md#keyboard-and-mouse-grab)). Then
**log out and back in**.

**Mac:** install [UTM](https://getutm.app) 4 or newer, the free VM app for macOS, in /Applications
(the Mac App Store sells the same app), and GnuPG (`brew install gnupg`), which checks Ubuntu's
signature on the ISO's checksums. Run setup.sh in a terminal on the Mac's own desktop, not over SSH.
The first time setup.sh talks to UTM, macOS asks whether your terminal may control UTM: click
**Allow**. Every run talks to UTM, except `--help` while UTM is closed
([more](mac-host.md#allow-your-terminal-to-control-utm)).

## 3. Choose options

With no options you get a VM sized for this host, with NAT networking, clipboard sharing, sound
(with the microphone) and sb-agent's firewall on, and no AI tools.

> [!WARNING]
> **The clipboard is shared with the host by default, for convenience.** Code in the VM can read
> what you copy on the host and put text on your clipboard. If you'll copy anything sensitive on
> the host (passwords, tokens, keys), turn sharing off first: `--no-clipboard` when you create the
> VM, or [off and on again later](network.md#turn-it-off-or-on). Check what you paste from the
> VM, above all into a host terminal.
>
> **Sound is on by default, so you can talk to AI apps.** While the VM's window is open, code in the
> VM can record from this host's microphone. Nothing in the VM asks you first. Mute the microphone
> on the host when you aren't talking to an AI app, or leave sound out with `--no-sound`
> ([more](network.md#sound-and-the-microphone)).
>
> **On a VPN that carries all the host's traffic, with NAT, your router's real public address isn't
> blocked.** When the VPN is off, agents in the VM can reach your router's admin page through that
> address, until the VM's next hourly lookup blocks it. setup.sh warns when it sees such a VPN.
> Find the address on your router's status page, or on the host with the VPN off, and add
> `--block A.B.C.D` ([the VPN caveat](firewall.md#the-vpn-caveat)).
>
> **On a LAN with IPv6, with bridged networking or on a Mac, your router's own public IPv6 address
> may not be blocked.** Agents in the VM may reach the router's admin page through it. setup.sh warns
> (always with bridged networking, on a Mac when it has IPv6). Find the address on your router's
> status page and add `--block ADDRESS`
> ([the router's IPv6 address](firewall.md#the-routers-ipv6-address)).

Add the tool sets you want:

| Option | Installs |
|---|---|
| `--claude` | Claude Code, and the Claude desktop app, in beta (~640 MB) |
| `--codex` | Codex CLI, and the ChatGPT desktop app with the Codex app (~1.6 GB) |
| `--grok` | Grok Build, xAI's coding agent CLI |
| `--vscode`, `--cursor` | VS Code; Cursor, the AI code editor |
| `--jetbrains` | JetBrains Toolbox, to install WebStorm and other JetBrains IDEs from |
| `--android` | Java, Android SDK and Studio, phone and watch emulators. It accepts Google's Android SDK licenses for you ([which](android.md#googles-licenses)). Intel Mac: no emulators. Apple silicon (ARM): not available ([why](android.md)). |

AI tools are for sb-agent only ([how](tools.md#how-ai-tools-are-kept-to-sb-agent)). Every VM
also gets nvm + Node.js and Podman (with `docker` commands).

With `--android`, read [docs/android.md](android.md) before you test on a real phone or watch.

Other common options:

| Option | What it does |
|---|---|
| `-n NAME` | The VM's name. Default: the first unused `xubuntu<YY>-sb<N>`, e.g. `xubuntu26-sb1`. |
| `-c N`, `-m SIZE`, `-d SIZE` | CPUs, memory and disk, e.g. `-c 8 -m 16G -d 120G` (SIZE takes M, G or T). Defaults: 3/4 of the host's CPUs, half its memory, an 80G disk, lowered to fit this host. |
| `--network bridged` | NAT, the default, goes through the host's network, VPN and corporate filtering: the VM reaches what the host reaches over its VPN, but not sites corporate blocks. Bridged joins the LAN directly, past the VPN and filtering, and other machines on the LAN can reach the VM ([compare](network.md#choose-nat-or-bridged)). Linux needs a [host bridge](network.md#set-up-a-host-bridge-linux). |
| `--no-clipboard` | Turn off copy and paste between the host and the VM. See the warning above. |
| `--no-sound` | Leave out the VM's sound card. Sound is on by default, so you can talk to AI apps ([what it means for your microphone](network.md#sound-and-the-microphone)). |
| `--allow RULE` | From the first boot, sb-agent's firewall keeps it (and the containers and emulators it runs) off private networks, the host's LAN and your network's public addresses, which lead back into your router ([what and why](firewall.md#what-it-blocks-by-default-and-why)). With NAT, that includes corporate resources on private addresses that the host reaches over its VPN. `--allow` lets sb-agent reach just what it needs: a network (`10.20.0.0/16`), an address (`10.20.1.5`) or `ADDRESS:PORT[/udp]` (`10.20.1.5:8443`). Repeat it for more, or [change it later](../README.md#change-the-firewall). |
| `--block RULE` | Keep sb-agent off RULE too, in the same forms as `--allow`. Use it for your router's real public address on a VPN that carries all the host's traffic ([why](firewall.md#the-vpn-caveat)), and for its own IPv6 address with bridged networking or on a Mac ([why](firewall.md#the-routers-ipv6-address)). |
| `--dns ADDR[,ADDR]` | DNS servers of the VM's own, e.g. `1.1.1.1,1.0.0.1`, for a VPN that stops its DNS answering ([step 4](#4-create-the-vm)). |
| `--config FILE` | Read settings from a file: copy [vm.conf.example](../vm.conf.example). Options override it. |
| `--dry-run` | Check everything and show the VM it would create: no sudo, no ISO download, no changes. It makes small online lookups (cdimage.ubuntu.com and public IP services). |

`./setup.sh --help` lists every option with this host's defaults and limits (on a Mac, while UTM is
running). The rarer ones (`--bridge`, `--storage`, `-y`, the Ubuntu release) are in
[docs/options.md](options.md).

## 4. Create the VM

```sh
./setup.sh --claude --vscode     # with your options; as yourself, not with sudo
```

It checks the host first. If something's missing, it lists each problem with its fix and changes
nothing. Otherwise it shows a summary and asks `Create this VM? [y/N]`. Below, NAME is the VM's name.

**On a corporate VPN, with NAT,** some VPN clients stop the VM's DNS answering, and the install
fails. Turning the VPN off for the install isn't enough: the VM's DNS stops again once it's back on.

- **Mac:** when the VM launches before you click **Install**, open a terminal in the VM (Ctrl+Alt+T)
  and run `getent hosts ports.ubuntu.com`. If it prints nothing, [give the VM DNS servers of its
  own](dns.md#change-dns-in-a-vm) right there, then click **Install**. The installed VM keeps
  them.
- **Linux:** if the install stops at `apt-get update --error-on=any`, remove the VM
  (`./setup.sh --remove NAME`) and create it again with `--dns 1.1.1.1,1.0.0.1` added.

Public DNS servers don't resolve your company's or your LAN's names
([other fixes](dns.md#choose-a-fix)).

Then:

- **Linux:** setup.sh asks for your sudo password, downloads the installer ISO once (cached for every
  VM in `/var/cache/sandbox-vm`), creates the VM and boots it. The install runs by itself, in
  about 6-10 minutes. **Follow it in its log**, with the command setup.sh prints on a line of its
  own (`sudo tail -F /mnt/NAME/serial.log`, or in your `--storage` folder): the VM's window (Virtual Machine Manager) may show only static or a desktop with
  an install icon the whole time. Double-click that icon only if the log stops for a few minutes
  and no installer is open. Then setup.sh starts the VM
  ([details](linux-host.md#watch-the-install)).
- **Mac:** if macOS asks whether your terminal may access other apps' data, allow it. setup.sh
  downloads the installer ISO once (cached for every VM in `~/.cache/sandbox-vm`), adds the VM
  to UTM and starts it. In the VM's window, click **Install** (on Intel, double-click the install
  icon on the desktop first). The rest is
  automatic. Apple silicon (ARM) takes longer, because the install switches to Xubuntu
  ([details](mac-host.md#click-install)).

setup.sh ends with this VM's next steps, including its exact `sandbox-git` and recreate commands.

## 5. Log in as sb-admin, then as sb-agent

Both accounts start with the password `changeme`. It's published on purpose, because it guards
nothing outside the VM. The VM's login screen is only in its window on this host. SSH into the VM
takes only your keys, which are on this host, never a password. So only someone on this host can
use `changeme`, and this host controls the VM anyway: keep it safe. Inside the VM, the password does
matter: code running as
sb-agent must never use it to become sb-admin. So sb-agent can't run `su` or `su-rs`, any other
copy of su refuses it, and an admin prompt can't take sb-admin's password from it
([how](how-it-works.md#sb-agent-cant-become-sb-admin-or-root)). At an account's first login
you type `changeme` again, then a new password twice. **Give the two accounts different
passwords:**

- **sb-admin:** a strong password you use nowhere else. It's the sudo password, and root can turn
  sb-agent's firewall off.
- **sb-agent:** a simple one is fine (Ubuntu still refuses very short ones). Agents already run as
  sb-agent, and SSH logins are key-only. Treat it as known to them.

Log in in this order, because sb-agent signs in to the AI tools in a browser, and sb-admin's login
installs Google Chrome:

1. **sb-admin:** a notice explains sb-agent's firewall, and a terminal installs Google Chrome and
   removes Thunderbird (sudo asks for the new password).
2. Log out, then **sb-agent:** a terminal installs nvm + Node.js and its tool sets. Wait for
   "Sandbox setup complete", then sign in to the AI tools in one of the
   [two ways](sign-in.md).

To check the VM, wait for both accounts' setups to finish, then run this on the host:

```sh
./setup.sh --verify NAME
```

It logs in with your SSH key and runs `verify-vm` as sb-admin, then as sb-agent. It asks for
sb-admin's password once, for the checks that need root. It prints PASS, FAIL, WARN or SKIP for each
check, then lists anything that needs attention
([details](options.md#check-a-vm-from-the-host)). setup.sh prints this command last, with its
full path, and sb-agent's "Sandbox setup complete" names it too.

## 6. Connect from the host

The VM is running now. Later, start it and find its address (ADDRESS) like this:

| | Start the VM | Find its address |
|---|---|---|
| Linux | Virtual Machine Manager, or `virsh -c qemu:///system start NAME` | `virsh -c qemu:///system domifaddr NAME` (bridged: add `--source agent`) |
| Mac | Double-click it in UTM, or `/Applications/UTM.app/Contents/MacOS/utmctl start NAME` | `/Applications/UTM.app/Contents/MacOS/utmctl ip-address NAME` |

Connect with plain `ssh sb-agent@ADDRESS`, and copy files with `scp`; never add `-A` ([rule 5](../README.md#rules)).
Logins are key-only, with your `~/.ssh/id_*.pub` keys. A plain ssh tries only its default key
names (`id_ed25519`, `id_rsa`, `id_ecdsa` and their `_sk` forms) and what ssh-agent holds: for a key
named otherwise, add `-i ~/.ssh/NAME`, as setup.sh's step 4 does. If you had none, setup.sh made
`~/.ssh/sandbox-vm_ed25519`: add `-i ~/.ssh/sandbox-vm_ed25519`. The first SSH login to an
account still on `changeme` makes you change it, then disconnects. Until sb-agent's is changed, scp
and git sync fail with "Password change required but no TTY available"
([SSH details](network.md#ssh-into-the-vm)).

## 7. Share code through the host

Bring code out through the host ([rule 6](../README.md#rules)): you fetch the agent's work, it's scanned on the host, and
you review it and push it yourself. The scan covers only what comes through `sandbox-git`, not the
clipboard, `scp`, or what sb-agent sends to the internet. Below, replace NAME with the VM's name,
BRANCH with your branch and `origin` with your git hosting remote.

**Once,** install the scanners on the host, not the VM
([how](vulnerability-scanning.md#install-the-scanners)). Then check that they work
([what this does](vulnerability-test.md)):

```sh
~/sandbox-vm/tests/test-fetch.sh --real      # your scanners, on planted problems
~/sandbox-vm/tests/test-fetch.sh --vm NAME   # the same, through your VM
```

**Optional, once:** to type just `sandbox-git` instead of its full path, add an alias. Run this in
the sandbox-vm folder, then open a new terminal:

```sh
echo "alias sandbox-git='$PWD/sandbox-git'" >> ~/.bashrc   # on a Mac: ~/.zshrc
```

**Once per repo**, in your repo on the host:

```sh
git switch -c BRANCH                         # the branch the agent works on
~/sandbox-vm/sandbox-git --vm NAME init   # copies the repo into the VM, on BRANCH
```

In the VM, as sb-agent, run the agent in `~/development/REPO` (REPO is your repo's folder name). It
commits as it goes, as you: the first `init` gives sb-agent your git `user.name` and `user.email`
(and tells you how to set them if they aren't).

**Each time you take the agent's work**, in your repo on the host:

```sh
~/sandbox-vm/sandbox-git fetch BRANCH              # 1. pull the agent's commits and scan them
~/sandbox-vm/sandbox-git diff BRANCH               # 2. read every change, and fetch's scan results
git switch BRANCH && git merge --ff-only COMMIT    # 3. accept them: fetch prints this command
git push origin BRANCH                             # 4. push to your git hosting
```

`fetch` scans the exact commit it pulls, on the host, where the agent can't change the scanners
([why](vulnerability-scanning.md#scan-on-the-host-not-in-the-vm)). It never merges, and exit
status 2 means read its report first. A plain `git pull` from the `sandbox` remote that `init`
adds skips the scans ([plain git](git-sync.md#how-it-takes-effect)). To send your own commits
to the VM, use `~/sandbox-vm/sandbox-git push BRANCH`.

`init` also writes shell commands, which work from any folder: for a repo folder `hiit` with a
GitHub `origin`, `pullAgentHiit BRANCH` (step 1: fetch and scan the agent's work) and
`pushGithubHiit BRANCH` (step 4), plus `scanRepo`, which runs
[vulnerability-scanning.sh](vulnerability-scanning.md) on the repo you're in.

> **Personalize to your preferences.** They're a starting point: edit
> `~/.config/sandbox-git/aliases.sh` to change them or add more
> ([more](git-sync.md#shell-commands)).

When the agent's task is done, `~/sandbox-vm/sandbox-git remove` deletes the VM's copy, the remote
and those commands, but first checks that nothing in the VM is missing from the host.

The scans see the commit fetch pulled, not each commit before it, and steps 3 and 4 publish them
all. To publish only what was scanned, squash instead of step 3
([how](git-sync.md#squash-to-keep-the-agents-commits-out)). The scans catch mistakes and the
obvious, not an agent set on hiding something, so read the diff
([what they can't catch](vulnerability-scanning.md#what-the-scans-cant-catch)).
