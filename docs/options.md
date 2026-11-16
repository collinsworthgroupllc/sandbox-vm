# setup.sh options

Every `./setup.sh` option, the `--config` file and `UBUNTU_RELEASE`, and how setup.sh sizes, names,
removes and recreates a VM. For a first run, start with the
[README's quickstart](../README.md#quickstart). `./setup.sh --help` prints the same options, then
this host's defaults and limits.

## Options at a glance

| Option | What it does | More |
|---|---|---|
| `-n`, `--name NAME` | The VM's name. Default: the first unused `xubuntu<YY>-sb<N>`, e.g. `xubuntu26-sb2`. | [Name the VM](#name-the-vm) |
| `-c`, `--cpus N` | Virtual CPUs. | [Size the VM](#size-the-vm) |
| `-m`, `--memory SIZE` | Memory, e.g. `16G` or `8192M`. | [Size the VM](#size-the-vm) |
| `-d`, `--disk SIZE` | Disk, e.g. `80G` or `1T`. | [Size the VM](#size-the-vm) |
| `--network nat\|bridged` | How the VM reaches the network. Default `nat`. | [docs/network.md](network.md#choose-nat-or-bridged) |
| `--bridge NAME` | Only with `--network bridged`. Linux: the host bridge (default: the only usable one). Mac: the interface, e.g. `en0` (default: the default route's interface). | [docs/network.md](network.md) |
| `--no-clipboard` | Turns off clipboard sharing between the host and the VM. | [docs/network.md](network.md#clipboard-sharing) |
| `--no-sound` | Leaves out the VM's sound card: no sound, and no use of the host's microphone. | [docs/network.md](network.md#sound-and-the-microphone) |
| `--no-3d` | Turns off 3D acceleration on a Linux host. A Mac VM has none either way. | [docs/linux-host.md](linux-host.md#3d-acceleration) |
| `--no-signature-check` | Doesn't check Ubuntu's signature on the ISO's checksums, which then rest on HTTPS alone. Not recommended. | [Pick the Ubuntu release](#pick-the-ubuntu-release) |
| `--dns ADDR[,ADDR]` | DNS servers for the installer and the VM, used for every name instead of the network's: IP addresses, `IPV4:PORT` or `[IPV6]:PORT`. For a VPN that stops the VM's DNS answering. | [dns.md](dns.md) |
| `--allow RULE` | Lets sb-agent reach RULE through its firewall. | [Open the firewall](#open-the-firewall-with---allow) |
| `--block RULE` | Keeps sb-agent off RULE too, such as your router's real public address on a VPN. | [Block more](#block-more-with---block) |
| `--claude` `--codex` `--grok` `--vscode` `--cursor` `--jetbrains` `--android` | Optional tool sets for sb-agent, off unless given. | [docs/tools.md](tools.md) |
| `--config FILE` | Reads settings from FILE. Options on the command line override it. | [Use a config file](#use-a-config-file) |
| `--storage DIR` | Linux only: the folder for the VM's disk, seed and log. | [Linux storage folders](#choose-where-a-linux-vms-files-go) |
| `-y`, `--yes` | Creates the VM without asking `Create this VM? [y/N]`. | [How options are read](#how-options-are-read) |
| `--dry-run` | Checks everything and shows what would be done: no sudo, no ISO download, no changes. It makes small online lookups (cdimage.ubuntu.com and public IP services). | [Check first](#check-first-with---dry-run) |
| `--remove NAME` | Deletes a VM setup.sh made, after you type its name. | [Remove a VM](#remove-a-vm) |
| `--verify NAME` | Checks a running VM from the host, as both accounts. | [Check a VM from the host](#check-a-vm-from-the-host) |
| `--emulators` | With `--verify`: sb-agent's run also boots each Android emulator. | [Check a VM from the host](#check-a-vm-from-the-host) |
| `-h`, `--help` | The options, then this host's defaults and limits. | [See this host's limits](#see-this-hosts-limits) |

### How options are read

- Long options take `--opt VALUE` or `--opt=VALUE`. Short ones take `-n VALUE` only, and can't be
  combined (`-y -n dev`, not `-yn dev`).
- A repeated option, or a key repeated in a config file, keeps its last value, except `--allow`,
  `--block`, `ALLOW` and `BLOCK`, which add a rule each time.
- An unknown option, or a word that isn't an option, stops setup.sh:
  `Unexpected argument 'dev': options start with - (to name the VM: -n dev) — see ./setup.sh --help.`
- `-y` is for scripts. Without it, setup.sh needs a terminal to ask; with no terminal it stops with
  "There's no terminal to ask whether to create the VM. Re-run with -y to create it without asking
  (or --dry-run to only check)." On Linux, sudo still asks for your password, and setup.sh then waits
  for the install, which may need someone to double-click the install icon in the VM's window.

Environment variables:

| Variable | Effect |
|---|---|
| `UBUNTU_RELEASE` | `latest` (default) or an LTS version such as `26.04.1`. See [Pick the Ubuntu release](#pick-the-ubuntu-release). |
| `NO_COLOR` | Any non-empty value turns off colored output. Colors are also off when the output isn't a terminal. |

## Check first with `--dry-run`

`--dry-run` makes the checks a real run makes before it changes anything: that this host is ready,
and that what setup.sh will install is there and signed by Ubuntu. It prints the same summary and
stops before `Create this VM? [y/N]`. If the host isn't ready, it lists each problem with its fix
instead, as a real run would. It can't show that the install itself will work: only installing
shows that.

```sh
./setup.sh --claude --vscode --dry-run
```

It then renders the VM's seed in a temporary folder, checks it, prints what a real run would do, and
removes the folder. It doesn't run sudo, download the ISO, or create or change anything else. It
does go online for small lookups: the release index and `SHA256SUMS` on cdimage.ubuntu.com, and
this network's public IPv4 address for
[sb-agent's firewall](firewall.md#the-public-addresses-are-looked-up-again-at-boot-and-hourly)
from api.ipify.org, ifconfig.me or icanhazip.com.

- Linux: it also builds the seed disc with `xorriso`, and prints the exact `sudo virt-install`
  command without running it: virt-install creates a libvirt storage pool for the VM's folder even
  in its own dry-run mode.
- Mac: it also renders the VM's `config.plist` (checked with `plutil -lint`) and builds the disk
  image and seed ISO. Nothing is added to UTM, but asking UTM for its VMs starts it in the
  background, and the first time macOS may ask whether your terminal may control UTM
  ([docs/mac-host.md](mac-host.md#allow-your-terminal-to-control-utm)).

It ends with `[✓] Dry run finished: nothing was changed. Run without --dry-run to create the VM.`

## Use a config file

Put settings you use often in a file, for example one per kind of VM, and pass it with `--config`:

```sh
cp vm.conf.example android.conf      # then edit it
./setup.sh --config android.conf --dry-run
```

`vm.conf.example` lists the settings with their defaults. A small file is fine too:

```sh
# android.conf
MEMORY=24G
DISK=120G
ANDROID=true
VSCODE=true
ALLOW=10.20.1.5:8443
```

The format:

- One `KEY=VALUE` per line. Spaces around the key and the value are ignored, and one pair of `"` or
  `'` quotes around a value is removed.
- `#` starts a comment, also after a value, so a value can't contain `#`.
- The file is read, never run. Keys are uppercase; `true`, `false`, `nat` and `bridged` work in any
  case. A line without `=` stops setup.sh, and so does an unknown key, even with an empty value, so
  a misspelled setting is never ignored:
  `my.conf line 3: unknown setting 'MEMROY'. The settings are listed in /home/me/sandbox-vm/vm.conf.example.`
- An empty value, or a missing line, means the default.

| Setting | Same as | Value |
|---|---|---|
| `NAME` | `-n` | a VM name |
| `CPUS` | `-c` | a whole number |
| `MEMORY` | `-m` | a SIZE |
| `DISK` | `-d` | a SIZE |
| `NETWORK` | `--network` | `nat` or `bridged` |
| `BRIDGE` | `--bridge` | a host bridge (Linux) or interface (Mac) |
| `CLIPBOARD` | `--no-clipboard` when `false` | `true` or `false` |
| `SOUND` | `--no-sound` when `false` | `true` or `false` |
| `GPU_ACCEL` | `--no-3d` when `false` | `true` or `false` |
| `DNS` | `--dns` | IP addresses, `IPV4:PORT` or `[IPV6]:PORT`, separated by commas or spaces |
| `ALLOW` | `--allow` | one rule per line |
| `BLOCK` | `--block` | one rule per line |
| `STORAGE` | `--storage` | a full path (a leading `~/` is expanded). Linux only |
| `CLAUDE` `CODEX` `GROK` `VSCODE` `CURSOR` `JETBRAINS` `ANDROID` | the tool set options | `true` or `false` |

The command line wins, wherever `--config` appears in it. `--allow` adds to the file's `ALLOW`
rules, and `--block` to its `BLOCK` rules. There's no option to turn a tool set off, or the
clipboard, sound or 3D back on, so change those in the file. Messages say where a value came from:

```
[✗] CPUS=64 (in my.conf line 2) is more than this host can give: it has 32 CPUs and one always stays for the host, so the most is 31 (default 10).
```

## Size the VM

### Defaults and minimums

| | Default (Linux and Mac) | Minimum |
|---|---|---|
| CPUs | 3/4 of the host's CPUs, rounded down | 2 |
| Memory | half the host's memory, in whole GiB | 4 GiB (what the Ubuntu installer needs) |
| Disk | 80 GiB | 25 GiB (Ubuntu Desktop's minimum) |

SIZE is a whole number with an optional `M`, `G` or `T`; `B` or `iB` may follow, in any case
(`16G`, `16GB`, `16GiB`). These are binary units: `G` means GiB. A bare number means `G`, so `-m 16`
is 16 GiB. The disk must be a whole number of GiB: `-d 1T` works, `-d 1500M` doesn't.

The size is set only when the VM is created, and editing its `/etc/sb-vm.conf` changes nothing
([docs/how-it-works.md](how-it-works.md#8-update-the-scripts-in-an-existing-vm)). For another size,
[recreate the VM](#recreate-a-vm) with new `-c`, `-m` or `-d`.

### What lowers a default, and what stops setup.sh

A default is lowered to fit this host, and the summary says why. A value you set, by option or in
the config file, is never changed: setup.sh stops or warns instead, before it downloads or changes
anything.

| Case | Default | Value you set |
|---|---|---|
| Over the maximum | lowered to the maximum | stops, with the reason and the maximum |
| Below the minimum | - | stops |
| CPUs: more than running VMs leave free | lowered to what's free; if that's under 2, it's 2, shared with them (a warning says so) | warning only: it works, but the VMs slow each other down |
| Mac memory: more than fits in what's available now | lowered to what fits now, at least 4 GiB | warning only: macOS compresses and swaps, so both may be slow |
| The host can't fit even the minimum | stops with `This host can't fit the VM:` and each reason | same |

`--android` warns below 16 GiB of memory or 60 GiB of disk
([docs/android.md](android.md)).

### See this host's limits

`./setup.sh --help` ends with this host's numbers. On a Linux host with one VM running:

```
This host: Ubuntu 26.04.1 LTS (x86_64, KVM/libvirt): 32 CPUs (12 in use by 1 running VM), 61.6 GiB memory.
  Release: Xubuntu 26.04.1 for x86_64, from xubuntu-26.04.1-desktop-amd64.iso
  Default name: xubuntu26-sb2
  Memory: 17.9 GiB is available now; the running VM xubuntu26-sb1 (32 GiB) already holds all of its memory.
  Disk: 112.6 GiB is free where the VM's folder /mnt/xubuntu26-sb2 goes, less 6.6 GiB that other VMs' disks there can still grow into (xubuntu26-sb1: 6.6 GiB).
             default   allowed
  --cpus     19        2–31
  --memory   13G       4G–14252M (13.9 GiB)
  --disk     80G       25G–91G
  CPUs: default lowered from 24 to 19: running VMs use 12 of this host's 32 CPUs, and one stays for the host.
  Memory: default lowered from 30 GiB to 13 GiB: the most that fits in the memory available now (above), less 4 GiB for the host.
```

- On Linux, add `-n NAME` or `--storage DIR` to `--help` to see the limits for that VM's folder,
  and whether a real run would refuse that name or folder.
- If the host isn't ready, `--help` lists the problems under `A run would stop here:` instead.
- On a Mac, `--help` leaves these numbers out while UTM isn't running, because asking UTM for them
  would start it. Open UTM first, or use `--dry-run`, which starts it.
- `--dry-run` shows the same numbers in its summary, next to the VM's own.

A value that's too big stops setup.sh like this:

```
[✗] -d 500G (500 GiB) won't fit: 112.7 GiB is free where the VM's folder /mnt/xubuntu26-sb2 goes, less 6.6 GiB that other VMs' disks there can still grow into (xubuntu26-sb1: 6.6 GiB); 10 GiB stays free for the host, and 5 GiB is for the installer ISO, so the most is 91G. The disk file grows as the VM writes, and if the host's disk fills up first, the VM's writes fail. Default here: 80G.
```

### How the limits are worked out

setup.sh measures the host on every run: its totals, and what running VMs use or can still take.

**CPUs.** The most is the host's CPU count minus one, which always stays for the host. CPUs given to
running VMs count as in use, so they lower the default but not the maximum.

**Memory.** 4 GiB always stays for the host.

- Linux: the most is the memory available now, less 4 GiB. "Available now" is `MemAvailable` from
  `/proc/meminfo`, less what running VMs can still take: each VM's memory size minus what its QEMU
  process already holds (in RAM or swapped out).
- Mac: the most is the Mac's memory, less 4 GiB. What's available now (from `vm_stat`: free, file
  cache and purgeable pages, less what running UTM VMs can still take), less 4 GiB, only lowers the
  default. A bigger VM only warns, since `vm_stat` already leaves out what macOS and its apps use,
  and macOS compresses and swaps rather than fail. setup.sh also warns when macOS reports memory
  pressure.

**Disk.** The disk is a qcow2 file that starts small and grows as the VM writes, up to its full
size. If the host's disk fills up first, the VM's writes fail. So all of it must fit:

> most = free space − what other VMs' disks there can still grow into − 10 GiB kept free for the
> host − 5 GiB for the installer ISO when it isn't cached there yet (and at most 4096 GiB)

- Linux: "there" is the filesystem of the VM's folder. The other VMs are every VM libvirt knows,
  shut-off ones too, with a disk file on that filesystem: each counts its capacity minus what's
  allocated. The ISO counts when its cache, `/var/cache/sandbox-vm`, is on the same filesystem.
  On another filesystem it needs 5 GiB free there, or setup.sh stops. If your disk doesn't fit, put
  the VM on a bigger disk with [`--storage DIR`](#choose-where-a-linux-vms-files-go).
- Mac: "there" is the volume of UTM's VM folder. The other VMs are the `.qcow2` files in its
  bundles: each counts its virtual size minus its allocated blocks. The ISO counts unless it's cached
  already in `~/.cache/sandbox-vm` on that volume: the bundle then gets a hard link to it. If
  `~/.cache` is on another volume, the bundle gets a copy, and while the ISO isn't cached yet
  that volume needs 5 GiB free too, or setup.sh stops.

## Name the VM

### The default name

Without `-n`, the VM gets the first free name `xubuntu<YY>-sb<N>`. `<YY>` is the release's year
(26 for 26.04.1), and `<N>` counts up from 1 (to 999). It skips a
[taken name](#when-a-name-is-taken); when no VM has that name, the summary (and `--help`, under
"Default name") says why: a folder an earlier run left, for example.

### Your own name

`-n NAME` takes 1 to 63 letters (A-Z, a-z), digits, `.`, `_` or `-`, starting with a letter or digit,
with no spaces. On Linux it also can't be only digits or shaped like a UUID: before it looks for
names, `virsh` reads a number as a running VM's Id and a UUID-shaped name as a UUID, so
`virsh shutdown 123` could stop another VM.

The name is the VM's name in libvirt or UTM, and its folder's: `/mnt/<NAME>` on Linux (without
`--storage`), a bundle `<NAME>.utm` on a Mac. It's what you give `virsh`, `utmctl`,
`sandbox-git --vm` and `--remove`.

### The hostname

The VM's hostname is its name in lowercase, with `.` and `_` turned into `-` and a trailing `-`
dropped: `-n My.Box_1` gives the hostname `my-box-1`. The summary shows it when it differs from the
name: `My.Box_1 (hostname my-box-1)`. Two VMs with the same hostname are easy to mix up, and the
network's DNS gives the name to only one of them.

### When a name is taken

A name is taken when a VM has it, or:

- another VM would get the same hostname (`a.b` and `a-b`, `Dev` and `dev`). On a Mac, a name you
  give with `-n` only gets a warning for this.
- Linux (without `--storage`): its folder `/mnt/<NAME>` isn't empty, is a symbolic link, or is a
  drive's mount point (mounted now, or listed in `/etc/fstab`). An empty one, left by a run that
  stopped early, is used again. A real run checks the name again before and after the ISO download.
- Mac: UTM's folder has a bundle of that name, even one UTM doesn't list, or a VM or bundle whose
  name differs only in upper and lower case (macOS folder names ignore case).

setup.sh never replaces, changes or stops a VM. A taken name given with `-n` (or `NAME=`) stops it
before it changes anything, with the reason and a way that keeps the old VM until the new one works.
The suggested name is the taken one with its last number counted up (`sb-agent-test2` →
`sb-agent-test3`), or with `-2` added. It comes in your command line (without `-y` and
`--dry-run`), on a line of its own, ready to paste:

```
[✗] VM 'sb-agent-test2' already exists, and setup.sh leaves it as it is. To replace it, create the new VM under another name first, then, once it works, delete the old one:
      ./setup.sh -n sb-agent-test3 --claude
      ./setup.sh --remove sb-agent-test2
    To keep the name (or if both VMs don't fit on this host at once), delete the old VM first, then run setup.sh again. The installer ISO is cached in /var/cache/sandbox-vm and --remove keeps it, so neither way downloads it again.
```

- A VM setup.sh made: as above, plus, if it's running, to shut it down before you remove it. The
  last sentence comes only when the ISO is cached.
- One setup.sh didn't make: `VM 'xubuntu26-sb1' already exists, and setup.sh won't replace or
  delete it: ...`, the command for a new VM under another name, and `Once it works, delete the old
  VM yourself if you no longer need it.`
- With `--storage DIR` that holds a VM's files, the command has `--storage NEWDIR` in its place, for
  a folder of its own.
- Linux, a folder in the way: the message says what's there and which VM keeps files in the folder.
  It says how to free the name only when the folder holds just what a run of setup.sh that didn't
  finish leaves (`disk.qcow2`, `seed.iso`, `serial.log`): `sudo rm -f` for those files, then
  `sudo rmdir`.

## Pick the Ubuntu release

setup.sh builds only LTS releases (the even-year `.04` ones and their point releases, such as
26.04.1): they get the longest support. Xubuntu supports its LTS releases for
[three years](https://www.xubuntu.org/news/releases/26.04/2026-04-23-xubuntu-26-04-released/)
(26.04 until April 2029), though packages in Ubuntu's `main` repository get security updates for
[five](https://ubuntu.com/about/packages). By default it builds the newest one.

| VM | Installer ISO | From |
|---|---|---|
| x86_64 (Linux, Intel Mac) | `xubuntu-VERSION-desktop-amd64.iso` | `https://cdimage.ubuntu.com/xubuntu/releases` |
| aarch64 (Apple silicon ARM Mac) | `ubuntu-VERSION-desktop-arm64.iso`, switched to Xubuntu during the install (Xubuntu has no arm64 ISO) | `https://cdimage.ubuntu.com/ubuntu/releases` |

`latest` is the highest LTS version cdimage lists whose `SHA256SUMS` includes the ISO for this
architecture. Finding it fetches only the release index and checksum files. If cdimage can't be
reached, setup.sh stops rather than build an older release.

Only a real run downloads the ISO, into a `.part` file that's checked against the release's
`SHA256SUMS` before it's kept. Before that, it checks that `SHA256SUMS` is signed by Ubuntu's CD
image key (fingerprint `8439 38DF 228D 22F7 B374 2BC0 D94A A3F0 EFE2 1092`, as on
[Ubuntu's verification page](https://ubuntu.com/tutorials/how-to-verify-ubuntu)), and stops if it
isn't. gpgv does that offline, with the copy of the key in `host/common/ubuntu-cdimage-key.gpg`.
Ubuntu includes gpgv; on a Mac it comes with GnuPG (`brew install gnupg`). Without gpgv, setup.sh
stops before it changes anything. `--no-signature-check` skips the check, with a warning: the
checksums then rest on HTTPS alone.

The ISO is cached outside every VM's folder, for every VM: on Linux in `/var/cache/sandbox-vm`
([docs/linux-host.md](linux-host.md#the-iso-cache)), on a Mac in `~/.cache/sandbox-vm`
([docs/mac-host.md](mac-host.md#where-setupsh-puts-things)). Neither is in the repo, so deleting or
replacing the repo keeps it. Every real run checks the cached ISO again and downloads it again if it
doesn't match. `--remove` keeps it. A new release gets a new file and the old one stays, so delete
old ISOs yourself.

To build a specific LTS release, set `UBUNTU_RELEASE` for that run:

```sh
UBUNTU_RELEASE=26.04.1 ./setup.sh --claude
```

- It must be an LTS version, or setup.sh stops:
  `UBUNTU_RELEASE '25.10' isn't an LTS release. Use latest, or an LTS version such as 26.04.1.`
- cdimage keeps the ISOs of only the latest point releases of each LTS. An older one, such as
  24.04.1, stops setup.sh:
  `xubuntu-24.04.1-desktop-amd64.iso isn't listed in https://cdimage.ubuntu.com/xubuntu/releases/24.04.1/release/SHA256SUMS: ...`.
  The newest point release, in full (e.g. `26.04.1`), is always there.
- A release that isn't out yet is refused.
- It's an environment variable only: the config file has no setting for it.

## Open the firewall with `--allow`

`--allow RULE` builds an exception into
[sb-agent's firewall](firewall.md#what-it-blocks-by-default-and-why) from the VM's first boot, for
example `--allow 10.20.0.0/16 --allow 10.30.1.5:8443`. RULE takes the same forms as
`agent-net allow` ([docs/firewall.md](firewall.md#write-a-rule)). How setup.sh checks the rules and
when its summary warns about them:
[docs/firewall.md](firewall.md#set-rules-when-you-create-the-vm).

## Block more with `--block`

`--block RULE` adds a block to sb-agent's firewall from the VM's first boot, in the same forms as
`--allow`. Use it for your router's real public address when the host is on a VPN that carries all
its traffic: setup.sh can't find that address then, and warns
([the VPN caveat](firewall.md#the-vpn-caveat)). Use it also for your router's own IPv6 address on a LAN
with IPv6, with bridged networking or on a Mac ([why](firewall.md#the-routers-ipv6-address)).

## Choose where a Linux VM's files go

Each Linux VM keeps `disk.qcow2`, `seed.iso` and `serial.log` in a folder of its own: `/mnt/NAME`
(e.g. `/mnt/xubuntu26-sb2`), or DIR with `--storage DIR` (or `STORAGE=DIR`). What setup.sh checks
there, including that QEMU can reach it (so keep VMs outside your home folder):
[docs/linux-host.md](linux-host.md#the-vms-folder).

`--storage DIR` must be:

- a full path made of letters, digits and `. _ + - /` only: virt-install can't take spaces, commas
  or quotes in paths. Symlinks are resolved first.
- a folder of its own: not a shared one such as `/`, `/mnt`, `/home`, `/var/lib/libvirt/images`,
  `/var/cache/sandbox-vm` or your home folder, and not inside another VM's folder. It may hold
  other files, but no VM's files.

Check a folder before you use it:

```sh
./setup.sh --storage /data/sandboxes/big -d 300G --dry-run
```

`--storage` is for Linux only. On a Mac, UTM keeps each VM in
`~/Library/Containers/com.utmapp.UTM/Data/Documents/<NAME>.utm`
([docs/mac-host.md](mac-host.md#where-setupsh-puts-things)).

## Check a VM from the host

```sh
./setup.sh --verify NAME
```

Run it once both accounts have changed their passwords and their setups have finished. It takes no
other options, except `--emulators`. It logs in to the VM with your SSH key and runs `verify-vm` as
sb-admin, then as sb-agent. Each account runs as itself, and neither login needs a password.

- **sudo asks for sb-admin's password once.** The checks that need root use it, and they show if
  sb-agent's firewall is in force. If sudo fails, or there's no terminal to type in, those checks
  print SKIP and the rest still run. The result then says the VM isn't fully checked.
- **The display checks need a desktop.** They run for an account that's logged in at the VM's desktop.
  Otherwise they print SKIP. The 3D check also needs that desktop on the VM's screen, so it runs for
  one account and prints SKIP for the other. Stay logged in as sb-agent while this runs.
- **Some checks print SKIP as sb-admin** because they run as sb-agent instead. So look at both results.
- **`--emulators` boots the Android emulators.** With `./setup.sh --verify NAME --emulators`,
  sb-agent's run also boots each emulator headless, a few minutes each. Without it, that test prints
  SKIP. It's only for a VM made with `--android` ([docs/android.md](android.md)).

It exits 0 if both runs finished, no check failed and the checks that need root ran. Other skipped
checks don't change that. Otherwise it exits 1. Either way, it lists any FAIL or WARN lines at the end.

The results come from inside the VM, so this checks the setup. It can't prove a VM is safe, because
compromised code in the VM could print anything. Code that runs as sb-agent, as the agents do, can
change what sb-agent's run reports: that account owns its `~/.bashrc`, which runs first, and its
`PATH`. After an agent has misbehaved, go by sb-admin's run, whose checks with root sb-agent can't
change, or recreate the VM. What the VM prints is cleaned, so it can't control
your terminal. sb-agent's run gets no terminal and no input. The same goes for the commands that
sb-admin's run starts as sb-agent. So nothing you type reaches that account.

## Remove a VM

```sh
./setup.sh --remove NAME --dry-run     # see what it would delete
./setup.sh --remove NAME               # delete it
```

`--remove NAME` works on its own or with `--dry-run`. An option for creating a VM next to it,
`--config` included, stops setup.sh. Before it deletes anything, setup.sh checks three things:

1. **The name matches exactly**, upper and lower case too. A name that differs only in case gets the
   right one suggested.
2. **setup.sh made the VM.** It tags every VM it creates. On Linux, the VM's description in libvirt
   starts with `Created by sandbox-vm setup.sh`. On a Mac, its notes in UTM contain
   `Created by sandbox-vm setup.sh.` and its bundle is in UTM's folder. Any other VM is refused:
   delete it in Virtual Machine Manager or UTM if you're sure. On a Mac it's also refused when two
   VMs share its name or its UUID (a copy made in Finder keeps it).
3. **The VM is shut down.** setup.sh never stops a VM. On Linux, anything but "shut off" counts as
   running, paused included; on a Mac, anything but "stopped". Shut it down in the VM (log out and
   choose Shut Down, or run `sudo poweroff` as sb-admin), or on Linux with
   `virsh -c qemu:///system shutdown NAME`. On a Mac, resume a paused VM first.

Then it lists what goes and asks you to type the VM's name:
`Type the VM's name to delete it and everything listed above:`. This needs a terminal, and `-y`
doesn't skip it. On Linux, sudo then asks for your password. A Linux listing looks like this:

```
[•] Removing VM 'xubuntu26-sb2' deletes:
    its definition in libvirt (Virtual Machine Manager)
    /mnt/xubuntu26-sb2/disk.qcow2 (disk vda: 80 GiB, 14.2 GiB in use)
    /mnt/xubuntu26-sb2/seed.iso
    /mnt/xubuntu26-sb2/serial.log
    the folder /mnt/xubuntu26-sb2 and its libvirt storage pool "xubuntu26-sb2", if nothing else is left in it
    Kept: the installer ISO in /var/cache/sandbox-vm (for the next VM).
```

setup.sh checks the VM again right before it deletes ([on Linux](linux-host.md#remove-a-vm)). On a
Mac it deletes the VM with `utmctl delete`, and UTM
deletes its bundle with everything in it. Both keep the cached installer ISO. Removing a VM frees
its name for the next setup.sh run (on Linux, once nothing else is left in its folder). What each
host deletes and keeps, and how to delete a VM setup.sh didn't make:
[docs/linux-host.md](linux-host.md#remove-a-vm), [docs/mac-host.md](mac-host.md#remove-a-vm).

## Recreate a VM

The whole routine, from keeping the agent's work to reconnecting, is in the
[README](../README.md#recreate-the-vm). At the end of every run that creates a VM, setup.sh prints
the two commands for it:

```
    6. Recreate the VM now and then, so nothing an agent left behind stays:
         ~/sandbox-vm/setup.sh --remove xubuntu26-sb2
         ~/sandbox-vm/setup.sh -n xubuntu26-sb2 --claude --vscode
```

The second command is the one you ran, without `-y`, with setup.sh, `--config` and `--storage` as
full paths, so it works in any folder. When the VM got a default name, `-n NAME` is
added, so the new VM gets the same name, hostname and (on Linux) folder: `/mnt/<NAME>`, or DIR with
`--storage DIR`. Keep a copy of the command.

- Run it only after `--remove`: while a VM of that name exists, setup.sh
  [stops](#when-a-name-is-taken). To keep the old VM until the new one works, run the command under
  another name first ([README](../README.md#recreate-the-vm)).
- If you used `--config FILE`, the command has it too, so the file's current contents count.
- It doesn't include `UBUNTU_RELEASE`. Without it you get the newest LTS release, which may be newer
  than the old VM's; the name keeps its old `<YY>`.
- Everything is checked again: sizes against the host as it is now (so a size you didn't set may
  come out different), the LAN and public address for sb-agent's firewall, and your SSH keys.
