# Linux host

What's specific to a Linux host (Ubuntu or Xubuntu on x86_64, with KVM/libvirt). For the steps from
start to finish, see the [quickstart](../README.md#quickstart).

Below, NAME is the VM's name, such as `xubuntu26-sb2`. setup.sh uses libvirt's system connection,
so every `virsh` command here starts with `virsh -c qemu:///system`. That needs the `libvirt`
group. Read-only commands also work for anyone with `virsh -r`, for example
`virsh -r -c qemu:///system list --all`.

## What the host needs

- **Ubuntu or Xubuntu on x86_64** with at least 3 CPUs (the VM gets at least 2, and one stays for the
  host) and at least 8 GiB of memory as Linux reports it (the VM gets at least 4 GiB, and 4 GiB stays
  for the host).
- **More than 8 GB installed.** Linux counts the memory it can use, which is a little less than
  what's installed, so a machine sold with 8 GB falls short and `setup.sh` stops. To see what Linux
  reports: `free -h`, under `total`.
- **About 40 GiB free:** a 25 GiB disk, 10 GiB kept free, and 5 GiB for the ISO unless it's
  [already cached](#the-iso-cache).

Sizes: [docs/options.md](options.md#size-the-vm).

## Prepare the host

Once, in this repo's folder, as yourself (not with sudo; it asks for your password):

```sh
host/linux/prepare-host.sh
```

It:

- updates apt's package lists (`apt update`). It doesn't run `apt upgrade` or clean up anything,
  but the install below also upgrades installed packages, such as shared libraries, when the new
  packages need newer versions of them;
- installs Virtual Machine Manager, libvirt, QEMU/KVM and the tools setup.sh uses (`virt-manager`,
  `libvirt-daemon-system`, `qemu-system-x86`, `qemu-utils`, `xorriso`, `curl`), with their
  recommended packages, such as QEMU's SPICE and OpenGL display modules, even on a host set to skip
  them;
- brings in libvirt's `default` network with those packages. NAT uses it, and it starts at boot.
  It has the `virbr0` bridge, a dnsmasq that gives the VMs their addresses and DNS, and firewall
  rules for the NAT. When the network starts, libvirt turns on IP forwarding
  (`net.ipv4.ip_forward`) for the whole host, not only for the VMs. What the undo leaves:
  [Undo prepare-host.sh](#undo-prepare-hostsh);
- adds you to the `libvirt` and `kvm` groups. The `libvirt` group can manage the system's VMs and
  their disks, so it's [as good as root on the
  host](https://bugzilla.redhat.com/show_bug.cgi?id=1284447): one more reason not to run untrusted
  code there;
- sets Virtual Machine Manager's preferences: a tray icon, no display scaling, and **Auto resize VM
  with window** on. These need your user's D-Bus session. An SSH login normally has one; a cron job
  doesn't. If it can't set them, it warns, and you turn auto-resize on yourself
  ([Open the VM](#open-the-vm));
- turns off the VM window's keyboard and mouse grab in X11 sessions (`export SPICE_NOGRAB=1` in
  `~/.xsessionrc`, from the next login). Its impact, and how to undo or redo it:
  [Keyboard and mouse grab](#keyboard-and-mouse-grab).

Then **log out of the desktop and back in**, or reboot. New groups reach only programs started after
a new login, so a new terminal window isn't enough. `id -nG` should now list `libvirt` and `kvm`.

## Fix what setup.sh reports

If the host isn't ready, setup.sh lists each problem with its fix and stops
([docs/how-it-works.md](how-it-works.md#the-checks-in-order)). On Linux:

| Problem | Fix |
|---|---|
| setup.sh runs as root (or with sudo) | Run it as yourself. It asks for your sudo password when it needs it, and the VM gets your SSH keys from your `~/.ssh`. |
| The CPU isn't x86_64 | None: on Linux, setup.sh supports x86_64 hosts only. |
| `/dev/kvm` is missing | Turn on virtualization (Intel VT-x, or AMD-V/SVM) in the computer's BIOS/UEFI setup. `kvm-ok` (`sudo apt install cpu-checker`) shows what's missing. |
| You can't use `/dev/kvm`, or you're not in the `libvirt` or `kvm` group | Run `host/linux/prepare-host.sh` (it adds you to both groups), then log out and back in. |
| Missing commands (any of `virsh`, `virt-install`, `qemu-img`, `xorriso`, `python3`, `curl`, `sudo`, `ip`) | Run `host/linux/prepare-host.sh`, then log out and back in. `python3`, `sudo` and `ip` come with Ubuntu (packages `python3`, `sudo`, `iproute2`); prepare-host.sh installs the others. |
| You're in the group, but this login session doesn't have it yet | Log out and back in (or reboot). |
| Can't connect to libvirt (`qemu:///system`) | If libvirt isn't installed, run `host/linux/prepare-host.sh`. Otherwise start it: `sudo systemctl start libvirtd.socket`. |
| virt-install is older than 4.0 | Upgrade the host (Ubuntu 22.04 and later have 4.0 or newer), then run `host/linux/prepare-host.sh`. |
| NAT: libvirt has no network named `default`, or it isn't running | Create or start it (below). |

To create the `default` network, start it and have it start at boot (if it exists, skip the first
line):

```sh
virsh -c qemu:///system net-define /usr/share/libvirt/networks/default.xml
virsh -c qemu:///system net-start default
virsh -c qemu:///system net-autostart default
```

libvirt starts when a program connects and exits when idle with no VM running, so
`systemctl status libvirtd` showing it inactive is normal. To see whether it answers, as setup.sh
does: `virsh -c qemu:///system uri` prints `qemu:///system`.

These only warn (`[!]`) and don't stop setup.sh:

- **You're not in the `sudo` group** (or `admin`, `wheel`). setup.sh needs sudo for the ISO cache,
  the VM's folder and virt-install. virt-install needs it because, as an ordinary user, it unpacks
  the installer's kernel into your home folder, which QEMU's user normally can't read; as root it
  uses `/var/lib/libvirt/boot`. If sudo doesn't let you in, ask an administrator to add you
  (`sudo usermod -aG sudo USER`), then log out and back in.
- **The `default` network doesn't start at boot.** After a reboot the VM can't start until you run
  the `net-start` line above; the `net-autostart` line fixes that for good.
- **Nested virtualization is off** ([below](#turn-on-nested-virtualization)).

Then setup.sh checks the VM's name ([docs/options.md](options.md#name-the-vm)), its sizes
([docs/options.md](options.md#size-the-vm)), its folder ([below](#the-vms-folder)), the room for
the ISO ([below](#the-iso-cache)) and, with `--network bridged`, the host bridge
([docs/network.md](network.md#set-up-a-host-bridge-linux)). Each stops it with the reason and what
to do.

## Turn on nested virtualization

Nested virtualization lets the VM run KVM itself, which the Android emulator (`--android`,
[docs/tools.md](tools.md)) needs. It takes three things: nested virtualization on in the host's kvm
module (Ubuntu's default), the host's CPU passed through (setup.sh uses `--cpu host-passthrough`),
and sb-agent in the VM's `kvm` group (the install does that). On AMD, use `kvm_amd` instead of
`kvm_intel` below. Check the host:

```sh
cat /sys/module/kvm_intel/parameters/nested     # Y or 1: on
```

When it's off, setup.sh warns but doesn't change the host's kernel module settings. To turn it on,
run this, then reboot:

```sh
echo 'options kvm_intel nested=1' | sudo tee /etc/modprobe.d/kvm-nested.conf
```

In the VM, `verify-vm`'s "Nested virtualization (KVM)" section checks the result.

### What it opens to agents

Every VM on a Linux host gets nested virtualization, because the Android emulator and the Claude
app's Cowork mode need it. This project accepts the risk that comes with it:

- Code running as sb-agent can open `/dev/kvm`, and so can start VMs of its own inside the VM.
  sb-agent is in the `kvm` group. Also, whoever's desktop is on the VM's screen gets access through
  an ACL that systemd adds (`getfacl /dev/kvm` shows it). The `kvm` group also opens
  `/dev/vhost-net`, `/dev/vhost-vsock` and `/dev/udmabuf` in the VM, the devices those nested VMs
  use for fast networking, host sockets and shared memory.
- Those nested VMs run on your host's KVM. That reaches code in your host's kernel that ordinary
  code in the VM can't reach, and nested virtualization has had bugs that let a VM out
  ([more](risks.md#even-a-vm-isnt-absolute)).
- Keep the host's kernel updated.

If you don't need the emulator or Cowork, you can turn nested virtualization off for one VM. Taking
sb-agent out of the `kvm` group isn't enough, because of the ACL. Instead, on the host, with the
VM shut down, run `virt-xml -c qemu:///system NAME --edit --cpu host-passthrough,disable=vmx` (on
AMD: `disable=svm`). `/dev/kvm` is then gone from the VM, and verify-vm reports it as missing. To
turn it back on: `virt-xml -c qemu:///system NAME --edit --cpu host-passthrough,clearxml=yes`.

## Watch the install

virt-install boots the ISO's kernel with `autoinstall` and waits, with no time limit, until the
install is done: about 6-10 minutes, longer with desktop apps. Follow it in its log, with the
command setup.sh prints:

```sh
sudo tail -F /mnt/NAME/serial.log
```

The install usually runs in the background with nothing to click. The VM's window in Virtual
Machine Manager ([Open the VM](#open-the-vm)) may show only static, or the live Xubuntu desktop
with an install icon, the whole time, so the log is what shows it's working. Double-click that
install icon only if the log has shown no new lines for a few minutes and no installer is open in
the window.

`serial.log` is the VM's serial console. The installer boots with
`console=ttyS0,115200 systemd.journald.forward_to_console=1`, so its kernel, systemd and journal
messages go there. setup.sh's own output can't show whether the installer started: virt-install
prints "Waiting for the installation to complete." when the VM starts, then nothing more until the
install is done. So if the install seems stuck, look in `serial.log` first, then at the VM's window
(the live desktop may be waiting for that double-click).

When the install is done, setup.sh ejects the seed disc (so cloud-init in the installed system never
sees the installer's config), starts the VM ("Installation complete. Starting NAME...") and prints
the next steps.

If virt-install fails, setup.sh says how to clean up. If libvirt has the half-made VM, it points at
`serial.log` (`sudo less /mnt/NAME/serial.log`) and gives `./setup.sh --remove NAME`. Otherwise it
gives a `sudo rm` command for what virt-install left in the folder. If virt-install made a storage
pool for the folder ([The libvirt storage pool](#the-libvirt-storage-pool)), it adds the
`virsh pool-destroy` and `pool-undefine` commands that remove it. Read the log before you delete
it.

## Open the VM

The display has no network listener (`listen=none`), so open it on this host:

- **Virtual Machine Manager** (`virt-manager`): double-click the VM's name.
- **virt-viewer**: `virt-viewer --connect qemu:///system NAME`. If it's missing:
  `sudo apt install virt-viewer`.

setup.sh doesn't make the VM start at boot. After the host restarts, start it in Virtual Machine
Manager or with `virsh -c qemu:///system start NAME`. To find its address, see the
[setup steps](setup.md#6-connect-from-the-host) and [docs/network.md](network.md#find-the-vms-address).

**Auto-resize.** With Virtual Machine Manager's **View → Scale Display → Auto resize VM with
window** on, the VM's desktop follows the window's size. In the VM, `auto-resize.sh` applies the new
size, since Xfce 4.20 doesn't. It starts at every desktop login and needs `spice-vdagent`, which
runs by default. `verify-vm` checks both.

## Keyboard and mouse grab

While the VM's window has focus, its SPICE display (Virtual Machine Manager, virt-viewer) grabs the
host's keyboard and mouse. On Xubuntu 26.04 the grab can stay after a host window comes in front of
the VM's, so that window gets no keys or clicks. prepare-host.sh turns the grab off by adding this
to `~/.xsessionrc`, which X11 desktop sessions read at login:

```sh
# sandbox-vm (host/linux/prepare-host.sh): the VM's window doesn't grab the keyboard and mouse,
# ...
export SPICE_NOGRAB=1
```

| | Grab off (`SPICE_NOGRAB=1`, prepare-host.sh's setting) | Grab on (SPICE's default) |
|---|---|---|
| A host window in front of the VM's | Can always be typed in and clicked | On Xubuntu 26.04, may get no keys or clicks |
| Alt+Tab and other host desktop shortcuts, with the VM's window in focus | Go to the host: switch the VM's windows with its mouse instead | Go to the VM |
| Leaving the VM's window | Just move the pointer out | Ctrl+Alt releases the pointer and keyboard |

Check which one this session has, in a new terminal: `echo "${SPICE_NOGRAB:-unset}"` (`1` means
the grab is off).

A Wayland session doesn't read `~/.xsessionrc`, so the grab stays on there. To see which kind you
have: `echo "$XDG_SESSION_TYPE"`. On Wayland, turn it off each time you start Virtual Machine
Manager, with **Try either without logging out** below.

**Undo** (grab on again):

1. Delete the block above from `~/.xsessionrc` (from its `# sandbox-vm` line through
   `export SPICE_NOGRAB=1`). If nothing else is in the file, delete the file instead:
   `rm ~/.xsessionrc`.
2. Log out of the desktop and back in.

**Redo** (grab off again): run `host/linux/prepare-host.sh` again, or add the line yourself, then
log out and back in:

```sh
echo 'export SPICE_NOGRAB=1' >> ~/.xsessionrc
```

**Try either without logging out:** quit Virtual Machine Manager (**File → Quit**; closing its
window leaves it running in the tray), then start it from a terminal with the grab off
(`SPICE_NOGRAB=1 virt-manager`) or on (`env -u SPICE_NOGRAB virt-manager`). virt-viewer takes the
same prefixes.

## 3D acceleration

When the host has an Intel or AMD GPU, the VM gets 3D acceleration (virgl) on it by default.
setup.sh names the GPU's render node by its PCI address, because `renderD` numbers can swap between
boots. With both, it takes the Intel one. Other GPUs, NVIDIA's included, aren't used: virgl on
NVIDIA's driver is unreliable. The summary's "Display" line shows the choice:

```
  Display    SPICE with 3D acceleration (virgl) on the Intel GPU
             (/dev/dri/by-path/pci-0000:00:02.0-render). Code in the VM can reach this host's
             graphics stack; --no-3d turns it off.
```

With no Intel or AMD render node, it says "SPICE without 3D acceleration": the VM renders in
software, which works, with slower graphics. In the VM, run `verify-vm` in a desktop terminal: its
Display section shows the OpenGL renderer, and with 3D acceleration it names virgl.

**Why it's on.** Graphics work needs it. Without a GPU, Chrome may refuse to create WebGL contexts
unless it's started with `--enable-unsafe-swiftshader`, and the desktop renders on the CPU.

**What it costs.** virgl adds the host's graphics stack to what code in the VM can reach, all the
time, with nothing needed from you. Graphics commands from the VM are processed on the host, by
virglrenderer inside the QEMU process and then by the host's GPU drivers, and a bug there is a way
out of the VM. For work you trust less than usual, turn it off:

- When you create the VM: `--no-3d`, or `GPU_ACCEL=false` in a config file.
- On an existing VM, or if its display stays black: shut the VM down, run
  `virsh -c qemu:///system edit NAME`, delete the `<gl .../>` line in `<graphics type='spice'>`, and
  change `accel3d='yes'` to `accel3d='no'`.

**What it doesn't give you.** virgl is OpenGL only, so don't expect hardware WebGPU, which needs
Vulkan on Linux. On a host with both Intel and NVIDIA GPUs the VM uses Intel's, so graphics speed in
the VM says little about the host's best GPU.

## Filter the VM's traffic on the host

sb-agent's firewall runs inside the VM ([docs/firewall.md](firewall.md)), so root in the VM can
change it, but not the host's firewall. setup.sh doesn't touch the host's networking or firewall.
With NAT, these rules on the host stop every VM on libvirt's default network, sb-admin included,
from reaching private networks, including the corporate ones the host reaches over its VPN:

```sh
sudo nft add table inet sandbox_vm
sudo nft add chain inet sandbox_vm forward '{ type filter hook forward priority -10; }'
sudo nft add rule inet sandbox_vm forward iifname virbr0 ip daddr '{ 10.0.0.0/8, 172.16.0.0/12, 192.168.0.0/16, 169.254.0.0/16, 100.64.0.0/10 }' reject
```

They leave out the host's own addresses and your network's public address. So the VM can still
reach the host's services, and your router through its public address. They don't last after the
host restarts, so run them again after each restart. `sudo nft delete table inet sandbox_vm`
removes them sooner.

With bridged, the VM's traffic skips these rules: it goes through the host bridge onto the LAN, not
through `virbr0`. sb-agent's firewall in the VM still applies, the same as with NAT. For a second
layer with bridged, filter on your router, or use NAT.

sb-agent's firewall blocks your network's public address. With NAT and a VPN that carries all the
host's traffic, it finds the VPN's address instead, so your router's real one isn't blocked.
setup.sh warns when it sees such a VPN. Block the address yourself
([the VPN caveat](firewall.md#the-vpn-caveat)).

## Remove a VM

Shut the VM down, then, in this repo's folder, run `./setup.sh --remove NAME` (first with
`--dry-run` to see the list) and type the VM's name when asked; what it checks and refuses:
[docs/options.md](options.md#remove-a-vm). Deleting needs the `libvirt` group in this login
session, and sudo.

| Deleted | Kept |
|---|---|
| The VM's definition in libvirt, with its UEFI variables, TPM state, snapshot and checkpoint metadata, and saved state, if it has them | The installer ISO in `/var/cache/sandbox-vm` |
| Its disks that are plain files, except one another VM uses too | Disks that aren't plain files, files another VM uses too, in its running config or the one it starts with next (a disk another VM's disk is built on, as a linked clone's is, counts; libvirt shows that for a VM that's running, or whose disk is in a storage pool), and CD images other than its own `seed.iso` |
| `seed.iso`, `serial.log` and its other logs in its folder | Logs outside its folder |
| The folder and its storage pool, if setup.sh made the folder and nothing else is left in it | A folder that still holds other files, or that was there before setup.sh put the VM in it; its pool stays too |

It checks the VM again just before it deletes anything. If the VM changed since the list, it stops:
"nothing was deleted". If the VM was started at that moment, libvirt drops its definition but keeps
it running, so setup.sh deletes none of its files and lists them for you to delete once it's off.

To make the VM again, see [Recreate the VM](../README.md#recreate-the-vm) in the README.

### VMs setup.sh didn't make

setup.sh marks every VM it makes with a description in libvirt, such as "Created by sandbox-vm
setup.sh; files in /mnt/xubuntu26-sb2 (folder made by setup.sh); remove it with setup.sh --remove
xubuntu26-sb2". `--remove` reads the VM's folder from it, so leave it as it is. To see a VM's
description: `virsh -c qemu:///system desc NAME`, or the VM's Overview in Virtual Machine Manager.

`--remove` refuses every VM without that mark:

```
[✗] VM 'NAME' wasn't created by setup.sh (its description in libvirt doesn't start with "Created by sandbox-vm setup.sh"), so setup.sh won't delete it. If you're sure, delete it in Virtual Machine Manager.
```

setup.sh leaves such a VM alone, and never reuses its name or folder (`-n` with its name stops and
suggests a free name).

To delete a VM setup.sh didn't make, when you no longer need it: shut it down, then in Virtual
Machine Manager right-click it, choose Delete, and choose whether to delete its storage files. Its
storage pool and its folder stay.

Then remove the pool (or in Edit → Connection Details → Storage; `pool-destroy` only stops the
pool and deletes no files), check what's left in the folder (`ls -la FOLDER`) and, if nothing there
is needed, delete it:

```sh
virsh -c qemu:///system pool-destroy POOL
virsh -c qemu:///system pool-undefine POOL
sudo rm -r FOLDER
```

## Undo prepare-host.sh

In this repo's folder, as yourself (it asks for your password):

```sh
host/linux/unprepare-host.sh
```

It refuses while libvirt has any VM, running or not, and lists them:

```
Error: these libvirt VMs still exist:
  NAME
Removing libvirt would delete their definitions and the state libvirt keeps for them (UEFI
variables, TPM, saved state), so this stops here. Delete them first: ./setup.sh --remove NAME
for VMs setup.sh made, Virtual Machine Manager for the others. Then run this again.
```

It also stops when it can't tell which VMs exist (libvirt doesn't answer, and `/etc/libvirt/qemu`
can't be read). Start libvirt with `sudo systemctl start libvirtd.socket` and run it again.

Otherwise it says what it will do and asks once, before it changes anything. Answering no stops it,
with nothing changed. Then it:

- resets the three Virtual Machine Manager preferences prepare-host.sh set, first, while
  Virtual Machine Manager is still installed (gsettings needs it). Each one is reset only if it still
  has prepare-host.sh's value, so one you changed stays. Like setting them, this needs your user's
  D-Bus session. If it can't, it prints the `dconf reset` commands to run on your desktop;
- stops libvirt's `default` network if it's running (`virsh net-destroy default`), so its bridge,
  dnsmasq and firewall rules go now. Removing libvirt doesn't stop them, so they would stay until a
  reboot. If `apt purge` then stops (you answered no, or it failed), it starts the network again;
- removes `virt-manager`, `libvirt-daemon-system`, `qemu-system-x86` and `qemu-utils` with their
  settings (`apt purge`). **apt lists everything it will remove and asks first, so read the list.**
  It includes anything that depends on these packages, such as other virtualization tools, and if
  you used libvirt or QEMU before prepare-host.sh, those go too: this can't tell them apart.
  Answering no stops here, with nothing removed;
- runs `apt autoremove --purge`, which asks too. That's how the libvirt and QEMU packages they
  brought in go, but its list can include unrelated packages that were already unused. Answering no
  keeps them all, and the rest carries on;
- takes you out of the `libvirt` and `kvm` groups, even if you were in them before prepare-host.sh.
  Without the `kvm` group, other programs that use `/dev/kvm` (the Android emulator, other VMs)
  work only while you're logged in at this machine's desktop, through an ACL systemd adds. To add
  yourself back: `sudo usermod -aG kvm USER`, then log out and back in;
- deletes `/etc/libvirt` and `/var/lib/libvirt`, once no package with `virt-manager` or `libvirt`
  in its name is left. If one is, for example because you kept apt's autoremove list or use libvirt
  for something else, it keeps both folders and lists those packages. Remove them if they aren't
  yours, then run it again. Files in `/var/lib/libvirt/images`, `/var/lib/libvirt/boot` and any
  other folder there that isn't libvirt's own state (a storage pool you made, say) belong to no VM
  any more, but may be disk images or ISOs you want, so it keeps and lists them;
- removes prepare-host.sh's block from `~/.xsessionrc` if it's there word for word. An edited block
  stays, with a note;
- checks that the packages it removed are gone, and prints `SUCCESS` or what's left. Other packages
  with `libvirt` in their name aren't touched.

It keeps `xorriso` and `curl`, the ISO cache `/var/cache/sandbox-vm` and setup.sh's
`/etc/osinfo` additions, and it doesn't touch `/mnt`. Delete those yourself if you like. It leaves
IP forwarding as it is, because other programs may need it. A reboot turns it off, unless something
else on the host (Docker, say) turns it on. The group change reaches new logins only: log out and
back in, or reboot (`exec su -l USER` refreshes just that terminal).

## Where setup.sh puts files

| What | Where |
|---|---|
| The VM's disk, seed disc and log | `/mnt/NAME/`: `disk.qcow2`, `seed.iso`, `serial.log` |
| The installer ISO, shared by every VM | `/var/cache/sandbox-vm/` |
| The VM | libvirt's system connection, with a description that marks it as setup.sh's ([VMs setup.sh didn't make](#vms-setupsh-didnt-make)) |
| A storage pool for the VM's folder | libvirt, named after the folder: `NAME` |
| A storage pool for the ISO cache | libvirt: `sandbox-vm`, kept for the next VMs |
| Ubuntu 26.04's OS definition, if virt-install lacks it | `/etc/osinfo/os/ubuntu.com/ubuntu-26.04.xml` |

What's on the seed disc, and how the install uses it: [docs/how-it-works.md](how-it-works.md).

### The VM's folder

A VM keeps its files in `/mnt/NAME` (e.g. `/mnt/xubuntu26-sb2`), or in the folder `--storage DIR`
(or `STORAGE=` in a `--config` file) names. The summary's "VM files" line shows it. If it doesn't
exist, setup.sh creates it, root's, mode 0755.

| File | What it is |
|---|---|
| `disk.qcow2` | The VM's disk. It's sparse: it grows on the host as the VM writes, up to its full size. |
| `seed.iso` | The seed disc (label `cidata`). It's ejected after the install. |
| `serial.log` | The installer's console ([Watch the install](#watch-the-install)). |

setup.sh never mixes two VMs' files:

- Without `--storage`, a `/mnt/NAME` that isn't empty, is a symbolic link or is a drive's mount
  point (mounted now, or listed in `/etc/fstab`) makes the name taken; an empty folder is used again
  ([docs/options.md](options.md#when-a-name-is-taken)).
- It stops if the folder, or one above it, is a mount point in `/etc/fstab` with nothing mounted
  there now: the VM's files would be hidden once the drive is mounted.
- It stops if the folder holds another VM's files (`*.qcow2`, `*.img`, `*.raw`, `seed.iso`,
  `*-seed.iso`, `serial.log`, `*-serial.log`), if another VM keeps files in it, or if it's inside
  another VM's folder.

A real run checks all of this, and the name, again before and after the ISO download, with a fresh
look at libvirt's VMs (another setup.sh run may have made one since). What `--storage DIR` accepts
(a full path of plain characters; a folder of its own, not a shared one such as `/mnt` or your
home): [docs/options.md](options.md#choose-where-a-linux-vms-files-go).

QEMU runs as the user `libvirt-qemu` and opens the disk itself, so every folder on the way to the
VM's files, the VM's folder included, must let it through. Ubuntu's home folders (mode 0750)
don't, so keep VMs outside your home folder (the default, under `/mnt`, is fine). Otherwise
setup.sh stops, names the folder that blocks QEMU, and gives the command that lets it through:
`sudo setfacl -m u:libvirt-qemu:x DIR`. If that folder already has an ACL, it only warns.

### The ISO cache

`/var/cache/sandbox-vm` holds the installer ISO, e.g. `xubuntu-26.04.1-desktop-amd64.iso` (about
5 GiB), for every VM. setup.sh creates it as root's (folder 0755, ISO 0644), outside every home
folder, so QEMU can read it. curl downloads the ISO as you, not as root, so your proxy settings
apply. It writes into a folder of yours in the cache (`.download-USER`, mode 0700), and setup.sh
checks the ISO there, then moves it into the cache as root's. Each run downloads into a file of its
own, so two runs at once don't spoil each other's download. Each real run checks the ISO against
`SHA256SUMS`; `--remove` and `unprepare-host.sh` keep it; a new release adds a file, so delete old
ISOs yourself with `sudo rm /var/cache/sandbox-vm/FILE`
([docs/options.md](options.md#pick-the-ubuntu-release)).

- The download needs about 5 GiB free in the cache. When the cache and the VM's folder are on the
  same filesystem, that comes off the largest disk allowed. On another filesystem with less than
  that free, setup.sh stops: "Not enough free space to download the installer ISO into
  /var/cache/sandbox-vm".

### The libvirt storage pool

When virt-install creates a disk in a folder libvirt doesn't know, it registers the folder as a
storage pool named after the folder's last part (`NAME` for the default `/mnt/NAME`; `-1`, `-2`...
added when another pool has that name), starts it, and has it start at boot. A folder libvirt has a
pool for already keeps that pool. It does the same for the ISO cache, as the pool `sandbox-vm`.
Virtual Machine Manager shows the pools under Edit → Connection Details → Storage, and
`virsh -c qemu:///system pool-list --all` lists them. `--remove` deletes the VM folder's pool along
with the folder ([Remove a VM](#remove-a-vm)).

virt-install does this while it reads its options, even with its own `--dry-run` or `--print-xml`.
That's why `./setup.sh --dry-run` only prints the virt-install command. Don't run that command
yourself to test something.

### The OS definition

virt-install tunes the VM's devices for its OS id. osinfo-db releases up to 20251212 don't define
`ubuntu26.04` (Launchpad #2150521). When `virt-install --osinfo list` lacks it, a real run installs
`host/linux/osinfo/ubuntu-26.04.xml` as `/etc/osinfo/os/ubuntu.com/ubuntu-26.04.xml`, and the
summary says so on an "OS id" line. That file is osinfo-db's definition (GPL-2.0-or-later, see
`host/linux/osinfo/LICENSE`), without the `ubuntu-lts-latest` and `ubuntu-stable-latest` aliases,
which the host's older osinfo-db gives to earlier releases. Without a definition, setup.sh uses a
generic Linux id such as `linux2024`, and the "OS id" line says that too. If
`virt-install --osinfo list` fails on a folder under `/etc/osinfo`, `sudo chmod -R a+rX /etc/osinfo`
fixes it.
