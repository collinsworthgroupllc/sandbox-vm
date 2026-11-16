# Mac host

What's specific to a Mac host (Apple silicon ARM or Intel, with UTM). For the steps from start to
finish, see the [quickstart](../README.md#quickstart).

Below, NAME is the VM's name, and `utmctl` is `/Applications/UTM.app/Contents/MacOS/utmctl`, the
command-line tool that comes with UTM. setup.sh doesn't put it on your PATH, so type the full path.

## What the Mac needs

- **An Apple silicon (ARM) or Intel Mac** with at least 3 CPUs (the VM gets at least 2, and one stays for
  macOS), 8 GiB of memory (the VM gets at least 4 GiB, and 4 GiB stays for macOS) and about 40 GiB
  free (a 25 GiB disk, 10 GiB kept free, and 5 GiB for the ISO unless it's cached on that volume).
  Sizes: [docs/options.md](options.md#size-the-vm).
- **UTM 4 or newer (5.x included)** at `/Applications/UTM.app`, from
  [mac.getutm.app](https://mac.getutm.app) or the Mac App Store.
- **python3** (3.9 or newer), from Apple's Command Line Tools, and **macOS's own tools**: `curl`,
  `hdiutil`, `plutil`, `xattr` and `uuidgen`, all in `/usr/bin`. setup.sh checks the VM's
  autoinstall config with PyYAML or, if that isn't installed, with `ruby` (macOS ships it). With
  neither, it warns and goes on.
- **GnuPG** (`brew install gnupg`), to check Ubuntu's signature on the ISO's checksums
  ([how](options.md#pick-the-ubuntu-release)). Without it, setup.sh stops before it changes
  anything, unless you run it with `--no-signature-check`. It's the only thing setup.sh needs from
  [Homebrew](https://brew.sh). Other parts of the project need more from it:
  - the scanners, for `sandbox-git fetch` ([how](vulnerability-scanning.md#install-the-scanners));
  - dnsmasq, only if your VPN stops the VM's DNS answering
    ([how](dns.md#use-the-macs-dns-through-a-forwarder));
  - adb, only to install apps on a real phone or watch from the Mac:
    `brew install --cask android-platform-tools` ([how](android.md#set-up-adb-on-the-host-and-connect-the-device)).
- **A terminal on the Mac's logged-in desktop**, run as yourself
  ([below](#allow-your-terminal-to-control-utm)).
- **Network access**, for the ISO download and during the install, which installs packages.

### Fix what setup.sh reports

setup.sh lists each problem with its fix and stops, before it downloads or changes anything
([the checks](how-it-works.md#the-checks-in-order)); `--help` lists them under "A run would stop
here:" while UTM is running. On a Mac:

| Problem | Fix |
|---|---|
| setup.sh runs as root (or with sudo) | Run it as yourself, without sudo. UTM and its VMs belong to your login, and utmctl doesn't work under sudo. |
| utmctl can't reach UTM from this session | Open Terminal on the Mac's own desktop and run setup.sh there. |
| macOS doesn't let your terminal control UTM | Turn on its Automation permission ([below](#allow-your-terminal-to-control-utm)). |
| utmctl couldn't list UTM's VMs, or `utmctl list` failed | Open UTM once by hand to check that it starts, then run setup.sh again. |
| UTM isn't installed at `/Applications/UTM.app`, is too old, or its version (from `UTM.app/Contents/Info.plist`) can't be read | Install it, or update it (UTM → Check for Updates), or reinstall it from https://mac.getutm.app. |
| UTM's blank UEFI variable store is missing | Reinstall UTM. setup.sh copies `UTM.app/Contents/Resources/qemu/edk2-arm-vars.fd` (Apple silicon ARM) or `edk2-i386-vars.fd` (Intel) into each VM. |
| python3 (3.9 or newer) is missing | `xcode-select --install`, then run setup.sh again. |
| python3 won't run in this Rosetta (x86_64) shell | Run it from a native shell: `arch -arm64 /bin/bash ./setup.sh`. |
| `curl`, `hdiutil`, `plutil`, `xattr` or `uuidgen` wasn't found | They're part of macOS: check that `/usr/bin` is on your PATH. |
| `host/mac/template.plist` or `host/mac/empty-disk.qcow2` is missing | Restore it from git: setup.sh prints the `git -C REPO checkout -- host/mac/FILE` command. |

## Allow your terminal to control UTM

Run setup.sh as yourself in a terminal on the Mac's logged-in desktop: Terminal, iTerm, VS Code's
terminal and so on. utmctl talks to UTM through Apple Events, which work only in a desktop session:
not over SSH, not with sudo, not before logging in. There's no permission to turn on there.

setup.sh asks UTM for its list of VMs on every run, `--dry-run` and `--remove` included, which
starts UTM in the background if it isn't running. `--help` doesn't start it: it leaves out this
Mac's defaults and limits until UTM is running. The first time, macOS asks whether your terminal app
may control UTM: click **Allow**. The permission belongs to the terminal app, not to
setup.sh, so each terminal app you use asks once. If you clicked **Don't Allow**, setup.sh stops
with:

```
[✗] This host isn't ready to create the VM; fix these, then run setup.sh again:
    • macOS doesn't let Terminal control UTM (its Automation permission is off), so setup.sh can't use utmctl. Turn it on in System Settings → Privacy & Security → Automation → Terminal → UTM, then run setup.sh again. (Or run: tccutil reset AppleEvents com.apple.Terminal — macOS then asks again; click Allow.)
```

It names your terminal app (Terminal, iTerm, Visual Studio Code or Warp; others are "your terminal
app"), and adds the `tccutil` command only when it can tell the app's bundle id. That command resets
every Automation permission of the app.

A real run also moves the VM into UTM's folder, which is inside UTM's app container
(`~/Library/Containers/com.utmapp.UTM`). macOS may ask whether your terminal may access data from
other apps: allow it. If the move fails, setup.sh stops with "Couldn't move the staged bundle
into ..."; allow the access and run setup.sh again.

## Click Install

setup.sh adds the VM to UTM and starts it. Then, in the VM's window in UTM:

- **Apple silicon (ARM):** click **Install** when the installer asks.
- **Intel:** the live Xubuntu desktop doesn't open the installer by itself. Double-click the install
  icon, then click **Install**.

The rest is automatic. The installer reads its config from the seed CD (label `cidata`), installs,
runs the sandbox's system setup (packages, sb-agent's firewall, the apps of the tool sets you
chose) and restarts at Xubuntu's login screen. Then log in as in the
[setup steps](setup.md#5-log-in-as-sb-admin-then-as-sb-agent). To start the VM later and find
its address, see the [setup steps](setup.md#6-connect-from-the-host).

To follow the install, open a terminal in the VM (Ctrl+Alt+T) and run `journalctl -f`. There's no
`serial.log` to follow from the Mac as on a [Linux host](linux-host.md#watch-the-install): that
needs `console=ttyS0` on the kernel command line, which, like `autoinstall` (below), UTM could add
only with custom QEMU arguments.

The click stays because the installer skips its confirmation only when `autoinstall` is on the
kernel command line. UTM boots the ISO through UEFI like any VM, and could add that only with custom
QEMU arguments, which make UTM show a "potentially dangerous" warning, or with a remastered ISO.
setup.sh uses neither.

If UTM doesn't open, list or start the VM, setup.sh says why, still prints the next steps, and
exits with an error. The bundle is in UTM's folder by then. Do what the message says: open the
bundle in Finder to add it to UTM, or start the VM in UTM's window (▶), which shows why if it
can't start.

Both CDs stay attached after the install, but UEFI boots the disk first and
[cloud-init is off](how-it-works.md#cloud-init-is-off), so they're ignored. To remove
them, shut the VM down and remove both CD drives in its settings in UTM.

## If the install fails

The installer's "Installation failed" dialog shows only the command that failed, under
**Technical details**. What the command printed is in the live session's journal. Leave the VM
running, open a terminal in it (Ctrl+Alt+T) and run this, with the number from the dialog's
`--identifier=subiquity_log.NNNN`:

```sh
journalctl -t subiquity_log.NNNN --no-pager | tail -50
```

Once you've fixed the cause, remove the VM (`./setup.sh --remove NAME`) and create it again.

### A VPN and DNS

With NAT, a VPN on the Mac can stop the VM's DNS answering, and the install then fails at
`apt-get update --error-on=any` with `Temporary failure resolving 'ports.ubuntu.com'`. Check with
`getent hosts ports.ubuntu.com` in the live session before you click **Install**. If it prints
nothing, [fix DNS there](dns.md#change-dns-in-a-vm), or [choose a fix](dns.md#choose-a-fix) such as
`--dns`. [dns.md](dns.md#signs-of-a-dns-problem) has the full diagnosis.

## Remove a VM

Shut the VM down (resume it first if it's paused), then run `./setup.sh --remove NAME`, with
`--dry-run` first to see what it would delete. What it checks and asks:
[docs/options.md](options.md#remove-a-vm). To recreate a VM: [README](../README.md#recreate-the-vm).
On a Mac:

- It lists the bundle and each file in its `Data/` with its size. Then it deletes the VM with
  `utmctl delete`, which asks nothing (so `--remove` has you type the name first), and UTM deletes
  the bundle. If the bundle is still there after about 15 seconds, setup.sh says so: quit UTM, then
  move the folder to the Trash.
- It looks for the first sentence of the notes setup.sh gives every VM in UTM (shown when you
  select the VM): "Created by sandbox-vm setup.sh. Delete it with: /path/to/setup.sh --remove
  NAME", with setup.sh's full path. Keep it in the notes.
- It refuses a VM that isn't stored in UTM's folder. It also refuses one that shares its name with
  another VM in UTM, or its UUID with another VM or bundle (a copy made in Finder keeps the UUID):
  setup.sh can't tell which one utmctl would delete.

**A VM setup.sh didn't make** has no such notes, so `--remove` refuses it:

```
[✗] VM 'NAME' wasn't created by this setup.sh (its notes in UTM lack "Created by sandbox-vm setup.sh."). If you're sure, delete it in UTM (right-click it → Delete).
```

Delete those, and any VM `--remove` refuses, in UTM: shut it down, right-click it and choose
**Delete**.

## Apple silicon (ARM) and Intel

The Mac's CPU picks the VM's architecture, so the VM always runs natively, accelerated by Apple's
Hypervisor framework. setup.sh never builds a VM for the other architecture: full CPU emulation is
far too slow for a desktop.

| | Apple silicon (ARM) | Intel |
|---|---|---|
| VM | `aarch64`, UTM target `virt` | `x86_64`, UTM target `q35` |
| Installer ISO ([more](options.md#pick-the-ubuntu-release)) | `ubuntu-VERSION-desktop-arm64.iso`, switched to `xubuntu-desktop` during the install | `xubuntu-VERSION-desktop-amd64.iso`: `xubuntu-desktop` straight from the ISO |
| `--android` | refused | everything but the emulators |

Xubuntu publishes no arm64 ISO, so on Apple silicon (ARM) the install starts from the Ubuntu Desktop
arm64 ISO's minimal install. Its late-commands then install `xubuntu-desktop` (Xfce, LightDM and
Xubuntu's apps) and remove GNOME, GDM and the other Ubuntu desktop packages in one apt transaction,
keep Firefox, and make LightDM the display manager. Both end with the same desktop. The switch
downloads Xubuntu's apps, LibreOffice among them, from the archive, so it takes longer than on Intel
and needs working DNS
([A VPN and DNS](#a-vpn-and-dns)).

**Rosetta.** If setup.sh runs in a shell under Rosetta on Apple silicon ARM (an x86_64 terminal, say),
it still builds the native arm64 VM; the summary says so on a "Rosetta" line. setup.sh checks
`sysctl hw.optional.arm64`, because `uname -m` says `x86_64` under Rosetta.

## Where setup.sh puts things

| What | Where |
|---|---|
| The installer ISO, for every VM | `~/.cache/sandbox-vm/`: `ubuntu-VERSION-desktop-arm64.iso` (Apple silicon) or `xubuntu-VERSION-desktop-amd64.iso` (Intel) |
| The VM's bundle, while setup.sh builds it | `~/.cache/sandbox-vm/staged-bundle/NAME.utm`, moved into UTM's folder once it's complete ([why](#utm-notes)) |
| The VM | `~/Library/Containers/com.utmapp.UTM/Data/Documents/NAME.utm` |
| The seed, while setup.sh renders it | a temporary folder in `$TMPDIR`, deleted when setup.sh exits |

The cache is outside the repo, so deleting or replacing the repo keeps it, and `--remove` keeps it
too. Each real run checks the cached ISO against `SHA256SUMS`, and a new release adds a file
without deleting the old one
([more](options.md#pick-the-ubuntu-release)).
`--storage` is for Linux only: UTM keeps its VMs in its own folder.

A VM's bundle holds:

| File | What it is |
|---|---|
| `config.plist` | UTM's settings for the VM, rendered from `host/mac/template.plist` |
| `Data/disk.qcow2` | The VM's disk. It starts at about 200 KB and grows as the VM writes, up to its full size. |
| `Data/efi_vars.fd` | The VM's UEFI variables, a copy of UTM's blank store |
| `Data/ubuntu.iso` | The installer ISO, on a USB CD drive |
| `Data/seed.iso` | The seed CD: the autoinstall config and the sandbox's files ([docs/how-it-works.md](how-it-works.md)) |

**The ISO's space.** `Data/ubuntu.iso` is a hard link to the cached ISO, so the VMs made from it
share one copy, and deleting the cached ISO frees nothing while those VMs exist. If `~/.cache` is
on another volume than UTM's folder, each bundle gets a full copy (about 5 GiB), and the download
needs about 5 GiB free on that volume too, or setup.sh stops with "Not enough
free space to download the installer ISO".

## Limits

- **No nested virtualization.** UTM can't give the VM hardware virtualization, so there's no
  `/dev/kvm` in it: hence the `--android` row [above](#apple-silicon-arm-and-intel)
  ([what to do instead](android.md)). `verify-vm` prints SKIP for the KVM and
  emulator checks.
- **No 3D acceleration.** setup.sh gives the VM UTM's `virtio-gpu-pci` display card
  (`host/mac/template.plist`), which has no GL, so the VM renders in software. UTM also has GL
  cards (virgl), marked experimental. WebGL in Chrome may need `--enable-unsafe-swiftshader`.
  `verify-vm` prints SKIP for it. The desktop does follow the window's size: UTM's dynamic
  resolution is on, and `auto-resize.sh` in the VM applies the new size, with `spice-vdagent`.
- **Names that differ only in case clash.** macOS folder names ignore case, so setup.sh treats
  `Xubuntu26-sb2` as taken when `xubuntu26-sb2` exists; utmctl matches names exactly, with case.
  More on names: [docs/options.md](options.md#name-the-vm).
- **UTM reads its folder only when it starts.** A bundle copied into it by hand doesn't show up in
  UTM until you quit and reopen UTM, but setup.sh counts its name as taken.

## Firewall on the Mac

sb-agent's firewall runs inside the VM ([docs/firewall.md](firewall.md)). This repo gives no host
rules for a Mac, so that firewall is the only layer, and root in the VM can change it. The Mac's pf
firewall could filter the VM's traffic as well, but nothing here sets it up.

With NAT and a VPN that carries all the Mac's traffic, your router's real public address isn't
blocked, so agents can reach its admin page when the VPN is off. setup.sh warns when it sees such a
VPN. Block the address yourself ([the VPN caveat](firewall.md#the-vpn-caveat)).

On a LAN with IPv6, the VM probably gets IPv6 too, even with NAT: UTM's shared network gives it
IPv6 through NAT66 by default. Then your router's own public IPv6 address may not be blocked.
setup.sh warns when the Mac has a public IPv6 address. In the VM, `ip -6 route show default` shows
whether it has IPv6. Block the router's address yourself
([the router's IPv6 address](firewall.md#the-routers-ipv6-address)).

## UTM notes

- **Bundles are built outside UTM.** UTM tends to crash, or show "Cannot import this VM", when it
  reads a half-written bundle or a `config.plist` edited after UTM imported it. So setup.sh builds
  the whole bundle in `~/.cache/sandbox-vm/staged-bundle/`, clears its extended attributes
  (`xattr -cr`, so the download's quarantine flag doesn't follow it into UTM's sandbox), moves it
  into UTM's folder, and opens it with `open -a UTM`. Change a VM's settings in UTM, not in its
  `config.plist`.
- **No custom QEMU arguments.** setup.sh empties `QEMU.AdditionalArguments`: with any there, UTM
  shows its "potentially dangerous" dialog, which needs a click. That's also why the Install click
  stays ([above](#click-install)).
- **QEMU, not Apple Virtualization.** The VM uses UTM's QEMU backend, not Apple's Virtualization
  framework.
- **Network.** `--network nat` is UTM's Shared Network, and `--network bridged` its Bridged mode
  ([which to choose](network.md#choose-nat-or-bridged),
  [which interface](network.md#choose-the-interface-for-bridged-mac)). Each VM gets a random,
  locally administered MAC address.
- **Clipboard.** [docs/network.md](network.md#clipboard-sharing) has the risks, `--no-clipboard`,
  and how to change it later in UTM.
- **Sound.** The VM has a sound card, and macOS asks before UTM can use the microphone.
  [docs/network.md](network.md#sound-and-the-microphone) has the risks, `--no-sound`, and how to
  turn it off later.
- **Shared folders.** setup.sh shares no Mac folder with the VM. If you add one in UTM's settings,
  the VM gets read and write access to it unless you make it read-only.
- **The guest agent.** The VM has `qemu-guest-agent`, which `utmctl ip-address` needs. It also lets
  whatever runs utmctl as you on the Mac run commands in the VM as root (`utmctl exec`) and copy
  files in and out (`utmctl file pull`, `utmctl file push`). It gives the VM nothing on the Mac.
- **utmctl quirks setup.sh works around.** utmctl exits with status 0 when macOS refuses its Apple
  Events, so setup.sh reads its output instead. `utmctl start` exits with 0 even when the VM didn't
  start, so setup.sh waits up to 60 seconds for UTM to report it started.
