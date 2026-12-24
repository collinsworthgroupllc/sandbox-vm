# Network, SSH and the clipboard

For a first run, start with the [README's quickstart](../README.md#quickstart). sb-agent's firewall
inside the VM is in [firewall.md](firewall.md). Host-side rules for Linux with NAT, which apply to
the whole VM and not only to sb-agent, are in
[linux-host.md](linux-host.md#filter-the-vms-traffic-on-the-host).

## Choose NAT or bridged

NAT is the default on Linux and Mac. `--network bridged` puts the VM on your LAN instead. In a
[config file](options.md#use-a-config-file), use `NETWORK=` and `BRIDGE=`.

| | NAT (default) | Bridged |
|---|---|---|
| The VM's traffic | goes out through the host, including its VPN | goes straight onto the LAN, past the host's VPN |
| Corporate resources the host reaches over its VPN | reachable (for sb-agent, those on private addresses only if you allow them) | not reachable |
| Sites that corporate filtering blocks | blocked | reachable |
| Who can connect to the VM | only the host (and other VMs on the same network) | any machine on the LAN |
| The VM's address | from the host: libvirt's network (Linux), UTM's Shared Network (Mac) | from the LAN's DHCP server, usually your router |
| What the host needs | nothing more; works on Wi-Fi | Linux: a [host bridge](#set-up-a-host-bridge-linux) on a wired port. Mac: an [Ethernet or Wi-Fi interface](#choose-the-interface-for-bridged-mac). On Wi-Fi or an office network the VM may get no address. |

- **Use NAT** when the agent needs corporate dev environments that the host reaches over its VPN,
  or when corporate filtering should apply to the VM too. Those are usually on private addresses,
  which sb-agent's firewall blocks, so allow only the ones the agent needs:
  `--allow 10.20.0.0/16` at setup, or `sudo agent-net allow` later
  ([firewall.md](firewall.md#let-sb-agent-reach-something)).
  [sb-admin isn't filtered](firewall.md#sb-admin-is-never-filtered), so with the VPN up, the VM as
  a whole is on the corporate network.
- **Use bridged** when the agent needs sites that corporate filtering blocks. On a LAN with IPv6,
  also block your router's own IPv6 address ([why](firewall.md#the-routers-ipv6-address)). On a Mac,
  that applies to NAT too.

Either way, [sb-agent's firewall](firewall.md#what-it-blocks-by-default-and-why) applies.

> [!WARNING]
> **With NAT and a VPN that carries all the host's traffic, your router's real public address isn't
> blocked.** The public address that setup.sh and the VM
> [look up](firewall.md#the-public-addresses-are-looked-up-again-at-boot-and-hourly) is then the
> VPN's. When the VPN is off, agents in the VM can reach your router's admin page through its real
> address, until the VM's next lookup blocks it. setup.sh warns when it sees such a VPN. Block the
> address yourself with `--block` ([the VPN caveat](firewall.md#the-vpn-caveat)). Bridged isn't
> affected.

To switch modes, [recreate the VM](../README.md#recreate-the-vm) with the other `--network`.

## NAT on each platform

- **Linux:** libvirt's `default` network (the `virbr0` bridge), usually `192.168.122.0/24` (the
  summary shows it), with the host at `192.168.122.1`. The network must exist and be running.
  setup.sh checks this, and [linux-host.md](linux-host.md#fix-what-setupsh-reports) has the fixes.
- **Mac:** UTM's Shared Network (Apple's vmnet NAT), usually `192.168.64.0/24`, with the host at
  `192.168.64.1`.

The host is the VM's gateway and DNS server. Its address is in `192.168.0.0/16`, so sb-agent can't
connect to the host's services. sb-admin and the VM's system services can. If names stop resolving
in the VM while a VPN is up on the host, see [dns.md](dns.md).

## Find the VM's address

At the end, setup.sh prints the command to look the address up (on Linux, the address itself if the
VM already has one). Later, start the VM with `virsh -c qemu:///system start NAME` (Linux) or
`/Applications/UTM.app/Contents/MacOS/utmctl start NAME` (Mac), then:

| | NAT | Bridged |
|---|---|---|
| Linux | `virsh -c qemu:///system domifaddr NAME` | `virsh -c qemu:///system domifaddr NAME --source agent` |
| Mac | `/Applications/UTM.app/Contents/MacOS/utmctl ip-address NAME` | the same |

- **Linux:** with NAT, `domifaddr` reads libvirt's DHCP leases. For up to an hour after an install
  it can list two: the installer's lease is still there. The VM's address is then the one
  `--source agent` shows (setup.sh and sandbox-git check this for you). A bridged VM has no lease,
  so ask its guest agent (qemu-guest-agent, in every VM) once it has booted. That lists every
  interface in the VM, loopback included: the VM's address is the IPv4 one on the MAC address that
  `virsh -c qemu:///system domiflist NAME` shows. `--source arp` also works once the host has
  talked to the VM.
- **Mac:** utmctl asks the guest agent too, in both modes. IPv4 addresses come first; skip any
  `169.254.x.x`. macOS must let your terminal control UTM
  ([mac-host.md](mac-host.md#allow-your-terminal-to-control-utm)).
- **Anywhere:** run `ip -4 addr` in the VM. With bridged, your router's list of DHCP clients shows
  it too.

The address can change, so look it up again rather than keep it. `sandbox-git --vm NAME` does the
lookup itself ([git-sync.md](git-sync.md)).

## SSH into the VM

```sh
ssh sb-agent@ADDRESS        # or sb-admin@ADDRESS
```

A plain ssh offers only its default keys (`id_ed25519`, `id_rsa`, `id_ecdsa` and their `_sk`
forms) and what ssh-agent holds. If the key setup.sh put in the VM has another name, add
`-i ~/.ssh/NAME`, as the command in setup.sh's step 4 does.

The VM's SSH server takes keys only, refuses root logins, and forwards none of your SSH agent, X
display or Unix sockets, whatever your SSH client asks for. The install turns password logins off
(`allow-pw: false`), and `/etc/ssh/sshd_config.d/10-sandbox.conf` sets `PasswordAuthentication no`,
`KbdInteractiveAuthentication no`, `PermitRootLogin no`, `AllowAgentForwarding no`,
`X11Forwarding no` and `AllowStreamLocalForwarding no`. sshd keeps the first value it reads and
reads drop-ins in name order, so `10-` wins over later files and over `sshd_config`. A `Match`
block is the exception: in any file, it changes these settings for the logins it matches.
`verify-vm` checks these settings. As sb-admin after `sudo -v`, it asks `sshd -T` what sb-agent
gets when it logs in from the VM itself, with the Match blocks for that login. It doesn't check a
Match block for another account or address, such as `Match User sb-admin`. Without root it reads
the files, and says it didn't check Match blocks. A recreated VM has a new host key ([README](../README.md#recreate-the-vm)).

### Keys only

setup.sh installs these public keys from the host into both accounts' `~/.ssh/authorized_keys`. The
summary's SSH line lists them. Each key goes in without its comment, which is often
`user@hostname`.

- Every `~/.ssh/id_*.pub`, except certificates (`*-cert.pub`).
- `~/.ssh/sandbox-vm_ed25519.pub`, if it exists.

It skips, with a warning, a file it can't read, an empty one, or one that isn't an OpenSSH public
key. For an RFC 4716 key (PuTTYgen's), the warning gives the `ssh-keygen -i -f` command that
converts it. It skips a DSA key (`ssh-dss`) too: OpenSSH 10.0 removed DSA, so the VM can't use it. The other keys in the same file still go in. A private key saved as `.pub` stops setup.sh: it never copies a private key into a VM.

If no key is usable, setup.sh creates `~/.ssh/sandbox-vm_ed25519` after you confirm: an ed25519
key with no passphrase (so use it only for the sandbox VMs) and the comment `sandbox-vm`. Only
that key goes into the VM, so give it with `-i`:

```sh
ssh -i ~/.ssh/sandbox-vm_ed25519 sb-agent@ADDRESS
```

sandbox-git offers that key if it exists and your `~/.ssh/id_*` keys, and none of your ssh-agent's
other keys (`IdentitiesOnly=yes`).

To add a key after the install, once the password is changed, append it to the account's
`~/.ssh/authorized_keys` from a login that works:

```sh
ssh sb-agent@ADDRESS 'cat >> ~/.ssh/authorized_keys' < ~/.ssh/NEW_KEY.pub
```

### Change the password first

Both accounts start with the password `changeme`, already expired. The first SSH login to an
account still on it asks for the current password (`changeme`), then a new one twice, and
disconnects. Log in again. Until then, everything without a terminal fails with
`Password change required but no TTY available`: scp, `ssh sb-agent@ADDRESS COMMAND`, and
sandbox-git. Changing the password at the VM's login screen works too. Give sb-admin a strong
password and sb-agent a different one ([why](setup.md#5-log-in-as-sb-admin-then-as-sb-agent)).

### Never use `ssh -A`

Never use `ssh -A`, and don't set `ForwardAgent yes` for the VM in your `~/.ssh/config`. A forwarded
agent lets any process in the VM use your host's keys, for GitHub and every other server, while
you're connected. The VM's refusal is a setting in the VM, and anything that gets root there can
change it. sandbox-git turns all forwarding off on its side.

TCP port forwarding (`-L`, `-R`) still works; [android.md](android.md#intel-mac-no-emulators) uses it to
reach a Mac's Android emulator. Each forward is a way past the VM's walls. `-R` lets everything in
the VM, sb-agent included, reach that host port while you're connected. A page from the VM that you
open in a host browser through `-L` runs in that browser, on the host's network.

### Never use `ssh -X` or `-Y`

Never use `ssh -X` or `-Y`, and don't set `ForwardX11 yes` for the VM in your `~/.ssh/config`. They
open VM programs on your host's display, and on an X11 host that can let code in the VM
[read your screen and keys](how-it-works.md#the-vm-cant-see-your-hosts-screen). The VM refuses them,
but anything that gets root there can change that. Use the VM's own window instead.

## Clipboard sharing

Clipboard sharing is on by default, on Linux and Mac, for convenience: copy and paste work both ways
between the host and the VM's desktop. Whatever runs in the VM's desktop session (an agent, when
sb-agent is logged in there) can:

- read what you copy on the host: passwords from a password manager, tokens, keys;
- put text on your clipboard, such as a command that does more than it shows when you paste it into
  a host terminal.

If you'll copy anything sensitive on the host, do it in this order. A change to sharing takes
effect only when the VM starts again ([how](#turn-it-off-or-on)).

1. Shut the VM down, turn sharing off, and start the VM.
2. Copy the secret and use it.
3. Copy something harmless on the host, so the secret is off the clipboard.
4. Shut the VM down, turn sharing back on, and start the VM.

On a Linux host running Wayland, the VM's window can offer the host's clipboard to the VM again each
time it gets focus, so a secret copied earlier still reaches the VM. Check before you paste from the
VM into a host terminal.

Xubuntu's clipboard manager, Clipman, can keep a history of what's copied. It doesn't start by
default. For sb-agent, its history is also turned off at every login, so it saves nothing even if
it's started, and `verify-vm` checks that. sb-admin's setting is left alone, and sb-agent can't read
sb-admin's home. Turning history off doesn't protect the clipboard itself: while sharing is on, a
program in sb-agent's desktop session can still read what you copy.

### Turn it off or on

When you create the VM, `--no-clipboard` (`CLIPBOARD=false` in a config file) turns sharing off; the
summary then says `Clipboard  not shared.` On an existing VM, a change takes effect the next time
the VM starts:

- **Linux:** run `virsh -c qemu:///system edit NAME`. In the `<graphics type='spice'>` element, add
  `<clipboard copypaste='no'/>` to turn sharing off, or delete it to turn sharing on. Then shut the
  VM down and start it.
- **Mac:** with the VM shut down, in UTM: the VM's settings → Sharing → Enable Clipboard Sharing.

verify-vm's summary line keeps showing the setting the VM was created with.

| | Linux | Mac |
|---|---|---|
| How it's shared | the SPICE display: the viewer (Virtual Machine Manager or virt-viewer) and spice-vdagent in the VM | UTM's window for the VM, with spice-vdagent in the VM |
| What `--no-clipboard` sets | `clipboard.copypaste=no` in virt-install's `--graphics` | `ClipboardSharing` false under `Sharing` in the VM's `config.plist` |

spice-vdagent stays in the VM either way, because the desktop's auto-resize needs it. The switch is
on the host, where nothing in the VM can turn it back on.

## Sound and the microphone

Each VM has a sound card, so you can hear the VM and talk to AI apps in it. That also gives code in
the VM your microphone:

- While the VM's window is open, code in the VM can record from your host's microphone. Nothing in
  the VM asks you first, and it needs no special rights. Code running as sb-agent can do it.
- The viewer turns the microphone on when something in the VM starts to record. It turns it off
  again when the recording stops.
- Code in the VM controls the VM's own panel and sound settings. Trust what your host shows.

Mute the microphone on your host when you aren't talking to an AI app.

### See when it's on

- **Xfce (Linux):** while any program records, the panel's volume icon turns red. Click it to see
  which program: the VM shows as virt-manager or virt-viewer. To keep a microphone icon in the
  panel at all times, right-click the volume icon, choose **Properties**, and turn on **Always
  display the recording indicator**.
- **GNOME (Linux):** a microphone icon shows in the top bar while any program records.
- **A terminal (Linux):** while the VM records, `wpctl status` lists a virt-manager stream under the
  microphone's **Streams**. `pw-top` shows it too.
- **Mac:** macOS asks before UTM can use the microphone the first time. While UTM uses it, an orange
  dot shows in the menu bar.

### Turn sound off

When you create the VM, `--no-sound` (`SOUND=false` in a config file) leaves the sound card out.
The VM then has no sound and no microphone, and the summary says `Sound  off`. On an existing VM:

- **Linux:** run `virt-xml -c qemu:///system NAME --remove-device --sound all`. Then shut the VM
  down and start it.
- **Mac:** with the VM shut down, remove the sound device in the VM's settings in UTM. Or turn UTM
  off under System Settings → Privacy & Security → Microphone.

| | Linux | Mac |
|---|---|---|
| What the VM has | a sound card (`ich9`) that plays and records through the SPICE viewer | the template's sound card (`intel-hda`), through UTM |
| What `--no-sound` sets | `--sound none` in virt-install | no `Sound` entry in the VM's `config.plist` |

`verify-vm` checks that the VM matches the setting it was created with.

## USB redirection

On Linux, setup.sh leaves out SPICE's USB redirection, which virt-install adds by default. It lets
you pass a USB device from your host into the VM, and nothing in the sandbox uses it. To remove it
from a VM that has it: `virt-xml -c qemu:///system NAME --remove-device --redirdev all`, then shut
the VM down and start it.

## What this project contacts

This project has no telemetry and no server of its own. These are the outside services its scripts
call:

| Service | Called by | When | What it learns |
|---|---|---|---|
| `cdimage.ubuntu.com` | setup.sh, on the host | Every run except `--remove` and `--verify`, including `--help` and `--dry-run`, for the release index and checksums. A real run also downloads the ISO. | Your public IP address, and which release you want. |
| `api.ipify.org`, then `ifconfig.me`, then `icanhazip.com` if the ones before don't answer; in the VM also over IPv6, with `api6.ipify.org` first | setup.sh on the host, and `agent-net detect` in the VM | Every setup.sh run that gets as far as its summary, before it asks to create the VM: one you then decline or `--dry-run` too (not `--help`, `--remove` or `--verify`). In the VM, a minute after boot and hourly. [Why, and how to stop it](firewall.md#the-public-addresses-are-looked-up-again-at-boot-and-hourly). | Your public IP addresses, and when it asked. |
| `ubuntu.com`, then `github.com` if it doesn't answer, and `quay.io` | verify-vm, in the VM | Every verify-vm run, `setup.sh --verify` included: an HTTPS check, and a tiny test container image (`quay.io/podman/hello`) that it removes again. | Your public IP address. |
| Your AI providers (`api.anthropic.com`, `api.openai.com`, `api.x.ai`, `generativelanguage.googleapis.com`) | The LLM proxy and the AI tools, in the VM | When a tool calls its provider, and `llm-proxy test`. | Your requests, and the key the proxy adds. |
| Ubuntu's package mirrors and the Snap Store | apt and snap, on a Linux host (`prepare-host.sh`) and in the VM | When packages are installed or updated. | What Ubuntu's own tools send. |
| Each tool's vendor | The scripts in `vm/`, in the VM | When a tool is installed ([which tools](tools.md#where-the-tools-come-from)). | Your public IP address, and which tool. |
| `semgrep.dev` and `api.osv.dev` | The scanners, on the host | Every `sandbox-git fetch` and `vulnerability-scanning.sh` run. | semgrep downloads its rules. osv-scanner sends the names and versions of the repo's dependencies, so if those are private, know that they leave your machine ([the scanners](vulnerability-scanning.md)). |

Once they're running, the tools and apps in the VM contact whatever they contact, as they would
anywhere. Check each one's own privacy terms.

## Set up a host bridge (Linux)

setup.sh never changes the host's networking. With `--network bridged` it needs a bridge that
already exists and has a wired port: an Ethernet interface, a bond, a VLAN or a team. It uses the
only such bridge. If there are several, choose one with `--bridge NAME`. If there's none, it stops
and prints how to make one, with this host's wired interfaces.

These don't work:

- **Wi-Fi.** The access point accepts only the host's own MAC address, so Wi-Fi can't be a bridge
  port. On Wi-Fi, use NAT.
- **macvtap** ("direct" attachment), which needs no bridge. It reaches the LAN but not the host, so
  you couldn't SSH from the host into the VM, and sandbox-git needs that. setup.sh doesn't use it.
- **libvirt's and containers' bridges** (`virbr*`, `docker*`, `br-` plus 12 hex digits, `podman*`,
  `lxdbr*`, `incusbr*`, `cni*`, `mpqemubr*`). Each is a private network of its own.
- **A plain interface.** `--bridge eno0` stops with "'eno0' is a network interface, not a bridge:
  the VM needs a bridge that has it as a port."

### Create the bridge with NetworkManager

Ubuntu Desktop and Xubuntu manage the network with NetworkManager. Do this at the host's own screen,
not over SSH: the network drops for a moment. Replace `eno0` with your wired interface
(`nmcli device` lists it, with type `ethernet`):

```sh
sudo nmcli connection add type bridge ifname br0 con-name br0
sudo nmcli connection add type bridge-slave ifname eno0 master br0
sudo nmcli connection up br0
nmcli device
```

nmcli names the port profile `bridge-slave-eno0`. `nmcli device` should show `br0` connected, and
`eno0` connected to `bridge-slave-eno0`. If `eno0` is still on its old profile (often
`Wired connection 1`), NetworkManager left it there because that profile was active. Move it, and
stop the old profile taking it back at boot:

```sh
sudo nmcli connection up bridge-slave-eno0
sudo nmcli connection modify 'Wired connection 1' connection.autoconnect no
```

The host's own address is now on `br0`. Check with `./setup.sh --network bridged --dry-run`. The
summary's Network line names the bridge and its port:

```
  Network    bridged (on the host bridge br0, wired port eno0): joins the LAN directly, skipping
             this host's VPN and filtering: it reaches sites corporate blocks, but NOT corporate
             VPN resources.
```

To undo it:

```sh
sudo nmcli connection delete bridge-slave-eno0 br0
sudo nmcli connection modify 'Wired connection 1' connection.autoconnect yes
sudo nmcli connection up 'Wired connection 1'
```

On a host that uses netplan with systemd-networkd (Ubuntu Server), define the bridge in netplan
instead.

### Warnings about the bridge

setup.sh can warn about the bridge it found:

```
[!] The bridge br0 is down (no cable?): the VM won't get a network until it's up.
[!] br_netfilter is loaded (Docker does that), so the host's iptables FORWARD rules also filter the VM's bridged traffic; if their policy is DROP, the VM gets no network. Check with: sudo iptables -S FORWARD
```

Docker sets that policy to DROP when it turns on IP forwarding itself. Docker's documented way to
let other traffic through is a rule in its `DOCKER-USER` chain, such as
`sudo iptables -I DOCKER-USER -i br0 -o br0 -j ACCEPT` (gone at the next reboot unless you save it).
Or use NAT.

## Choose the interface for bridged (Mac)

On a Mac, bridged is UTM's Bridged mode: the VM gets its own address from your LAN through one of
the Mac's interfaces. setup.sh gives each VM a random, locally administered MAC address. For the
interface, it picks:

1. the interface you give with `--bridge NAME`. Ethernet and Wi-Fi are `en0`, `en1`, and so on. A
   name the Mac doesn't have stops setup.sh. A name that isn't `en*` gets a warning that UTM may not
   be able to bridge onto it.
2. otherwise, the interface of the default route (`route -n get default`), if it's an `en*` one.
3. otherwise, none: UTM picks the first interface macOS lists, usually `en0`. setup.sh warns, as
   this means the default route goes through a VPN or another interface that isn't `en*`, or
   there's no default route. Give `--bridge` to choose.

To see which `en` interface is Wi-Fi and which is Ethernet, run:

```sh
networksetup -listallhardwareports
```
