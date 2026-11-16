# How it works

This page follows a VM from `./setup.sh` on the host to the first logins in the VM: what each step
does, where the files go, and how the VM is locked down. The [README](../README.md) has the
quickstart.

In short:

1. **setup.sh** checks the host and your options, shows a summary and asks before it changes anything.
2. It **renders a seed**: the autoinstall config plus the VM's scripts and settings, from the repo's
   `vm/` folder.
3. The **backend** for this host (`host/linux.sh` or `host/mac.sh`) gets the installer ISO, turns the
   seed into a small disc labeled `cidata`, creates the VM and boots it from the ISO.
4. The **installer** (it may need a double-click on its icon on the live desktop to start) reads the
   autoinstall config from that disc, installs Xubuntu, and runs its `late-commands`: they create
   sb-agent, copy the sandbox's files in and run `system-setup.sh`.
5. At the **first desktop login** of each account, `sb-firstrun` finishes that account's setup in a
   terminal.

## 1. setup.sh on the host

`setup.sh` checks that it runs in bash, then sources `host/common.sh`, the code both hosts share
([where the code is](#9-where-the-code-is)), which picks the backend from `uname -s`:
`host/linux.sh` on Linux, `host/mac.sh` on macOS. Any other system stops there.

### The checks, in order

setup.sh checks what it can before it changes anything or downloads the ISO: that this host is
ready, and that what it will install is there and signed. Only small files, such as the release
index and `SHA256SUMS`, are fetched for that. A problem stops setup.sh with what's wrong and what to
do. Whether the install itself works only shows during the install.

| Step | What happens | More |
|---|---|---|
| Options | The command line and `--config FILE` (read, never run; options override it). Options that can't go together stop here, e.g. `--bridge` without `--network bridged`, or `--storage` on a Mac. | [options.md](options.md) |
| Host | The backend lists every problem it finds, each with its fix, under "This host isn't ready to create the VM; fix these, then run setup.sh again:". `--help` lists them under "A run would stop here:". | [linux-host.md](linux-host.md), [mac-host.md](mac-host.md) |
| Release | The newest LTS release on cdimage.ubuntu.com, or `UBUNTU_RELEASE`. Only the release index and `SHA256SUMS` are fetched; the ISO waits for a real run. | [options.md](options.md#pick-the-ubuntu-release) |
| Name | The first free `xubuntu<YY>-sb<N>`, or `-n NAME`. The hostname comes from it. | [options.md](options.md#name-the-vm) |
| Size | CPUs, memory and disk against this host's totals and what running VMs use. Defaults are lowered to fit; a value over this host's limits stops setup.sh. | [options.md](options.md#size-the-vm) |
| Tool sets | `--android` is refused on Apple silicon (no ARM64 Linux build). | [android.md](android.md) |
| Network | NAT or bridged; on Linux, bridged needs a host bridge. | [network.md](network.md#choose-nat-or-bridged) |
| Firewall | sb-agent's first rules: the private ranges, host LAN networks they don't cover, the /48 of the host's global IPv6 addresses, then your `--allow` and `--block` rules, all parsed by `vm/netrule.py`, the VM's own parser. This network's public IPv4 address is looked up too, and kept in a file of its own. With NAT, setup.sh warns when a VPN carries the host's internet traffic. | [firewall.md](firewall.md#set-rules-when-you-create-the-vm) |
| SSH keys | The host's SSH public keys, for both accounts. | [network.md](network.md#keys-only) |
| Time zone | The host's zone, by a name Ubuntu's tzdata has (else `Etc/UTC`). | |

### The summary

Its rows: Host, VM, System, Accounts, Size, Network (plus DNS with `--dns`), Clipboard, Sound, SSH,
Firewall, Tools (plus Android on an Intel Mac, and Licenses, with `--android`) and Time zone. The backend adds VM files, Install, Display and Nested KVM
on Linux (plus OS id when virt-install doesn't know the release), or UTM and Installer on a Mac (plus
Rosetta when the shell runs under Rosetta). Warnings follow.

Then setup.sh asks `Create this VM? [y/N]`. `-y` skips the question. Without a terminal and without
`-y`, setup.sh stops. `--dry-run` stops there instead, checks Ubuntu's signature on `SHA256SUMS`,
renders and checks the seed and prints what a real run would do, changing nothing
([options.md](options.md#check-first-with---dry-run)).

### Rendering the seed

After you confirm, setup.sh checks Ubuntu's signature on `SHA256SUMS`
([unless you turn it off](options.md#pick-the-ubuntu-release)), then creates the SSH key if it needs
one. Then `host/common/seed.sh` writes the VM's settings to a file in a temporary folder (`sandbox-vm.XXXXXX` in `$TMPDIR`, or `/tmp`;
deleted when setup.sh exits) and runs:

```sh
python3 -I host/common/render-seed.py vm SETTINGS_FILE OUT_DIR
```

`host/common/render-seed.py` checks everything before it writes anything:

- Each setting must have a valid value (name, hostname, sizes, `true`/`false`, ...).
- `vm/user-data` must start with `#cloud-config`. It gets `@HOSTNAME@`, `@TIMEZONE@` and
  `@SOURCE_ID@` filled in. The `# @SWITCH_TO_XUBUNTU_BEGIN@` ... `# @SWITCH_TO_XUBUNTU_END@` blocks
  are kept when `SWITCH_TO_XUBUNTU` is `true` (today, an aarch64 guest) and dropped otherwise. A
  placeholder left over is an error.
- The rendered `user-data` must load as YAML with an `autoinstall` section and a `late-commands`
  list. Each command must be a string of at most 131071 bytes, or a list of strings. PyYAML checks
  it when it's installed, otherwise `host/common/seed.sh` checks it with ruby (macOS has ruby but no
  PyYAML). With neither, setup.sh warns that the YAML wasn't checked.
- The firewall rules are loaded with `vm/netrule.py`, so a rule the VM couldn't load is caught now.
- Only OpenSSH public key lines go into `authorized_keys`, each key once.
- `vm/` and the manifest in `vm/install-into-target.sh` must match. Every file in `vm/` must be a
  file the manifest installs, `install-into-target.sh` itself, a seed file (`user-data`,
  `vendor-data`) or the template `dev-tools.conf`, and every file the manifest installs must exist.
  Editor and OS clutter (dot files, `__pycache__`, `*.pyc`, `*~`, `*.swp`, `*.log`) is
  skipped, and a symbolic link stops it.

### The backend

| | Linux (KVM/libvirt) | Mac (UTM) |
|---|---|---|
| Installer ISO, checked against the release's `SHA256SUMS` every run ([options.md](options.md#pick-the-ubuntu-release)) | Cached in `/var/cache/sandbox-vm` ([linux-host.md](linux-host.md#the-iso-cache)) | Cached in `~/.cache/sandbox-vm` ([mac-host.md](mac-host.md#where-setupsh-puts-things)) |
| Seed disc | `xorriso -as mkisofs -V cidata -J -r` | `hdiutil makehybrid -iso -joliet`, volume name `cidata` (ISO 9660 name `CIDATA`) |
| VM files | `/mnt/<NAME>/`, or `--storage DIR`: `disk.qcow2`, `seed.iso`, `serial.log` | A bundle staged in `~/.cache/sandbox-vm/staged-bundle/`, then moved to `~/Library/Containers/com.utmapp.UTM/Data/Documents/NAME.utm`: `config.plist`, `Data/disk.qcow2`, `Data/efi_vars.fd`, `Data/ubuntu.iso`, `Data/seed.iso` |
| Starting the installer | `sudo virt-install --location ISO,kernel=casper/vmlinuz,initrd=casper/initrd`, with `autoinstall ds=nocloud` on the kernel command line, and no window (`--noautoconsole`) | `open -a UTM` on the bundle, then `utmctl start`; UTM boots the ISO through UEFI like any VM |
| Install | Follow `serial.log`; only if it stalls, open the VM in Virtual Machine Manager and double-click the install icon ([linux-host.md](linux-host.md#watch-the-install)) | Click **Install** (Intel: double-click the install icon on the live desktop first). [Why](mac-host.md#click-install) |
| After the install | virt-install returns when the install ends (`--noreboot`); setup.sh ejects the seed disc and starts the VM. | The VM reboots into Xubuntu. Both CDs (the ISO and the seed) stay attached ([why that's fine](mac-host.md#click-install)). |
| Marks the VM as setup.sh's | libvirt description starting `Created by sandbox-vm setup.sh` | UTM notes starting `Created by sandbox-vm setup.sh.` |

`--remove` deletes only VMs with that mark. The Linux seed is a local disc on purpose: fetching
`user-data` over the network (`nocloud-net`) hangs cloud-init on 26.04, so the install never
starts.

Finally, setup.sh prints the next steps for this VM, with its `sandbox-git` and recreate commands.

### What a backend provides

The shared code in `host/common.sh` and `host/common/` calls these functions, and each backend
defines them. `tests/test-backend-interface.sh` checks that both do and that this list is complete,
so a function missing on a Mac is caught on any host. Functions named `linux_` or `mac_` are private
to their backend.

| Function | Its job |
|---|---|
| `backend_init` | Runs once, as the backend loads: sets what's fixed for this host. |
| `backend_preconditions` | Adds each thing stopping this host from making a VM to `PROBLEMS`. |
| `backend_help_ready` | Says whether `--help` can show this host's numbers without starting anything. |
| `backend_host_facts` | Reads the CPUs, memory, disk and running VMs that sizing needs. |
| `backend_name_taken NAME` | Succeeds if NAME can't be used for a new VM. |
| `backend_name_taken_why NAME [note]` | Why, and how to free it. With `note`, setup.sh is going on with another name, so it suggests nothing drastic. |
| `backend_vm_names` | Every VM's name, one per line, to catch two VMs with the same hostname. |
| `backend_storage_has_vm_files DIR` | Whether a `--storage` folder holds a VM's files. The only optional function: a Mac has no `--storage`. |
| `backend_network_check` | Checks the network options and describes the network. |
| `backend_lan_addresses` | This host's LAN addresses, for sb-agent's first firewall rules. |
| `backend_internet_interface` | The interface this host sends internet traffic through, so setup.sh can warn when it's a VPN's. |
| `backend_summary` | Adds this host's rows to the summary. |
| `backend_dry_run_report` | Says what a real run would do, changing nothing. |
| `backend_create_vm` | Creates the VM and starts it. |
| `backend_next_steps` | Adds this host's part to the next steps. |
| `backend_last_steps` | Adds what goes at the very end of the next steps (Mac: how to follow the install). |
| `backend_vm_exists NAME` | Succeeds if a VM has exactly that name. Stops if it can't tell. |
| `backend_similar_name NAME` | A VM whose name differs only in case. |
| `backend_vm_running NAME` | Succeeds unless the VM is shut off. |
| `backend_vm_paused NAME` | Succeeds if the VM is paused (or suspended), printing how to resume it, for `--verify`. |
| `backend_vm_address NAME` | Prints the VM's IPv4 address, or fails. Never starts or changes the VM. |
| `backend_shutdown_hint NAME` | How to shut that VM down. |
| `backend_removal_check NAME` | Stops unless `--remove` may delete this VM. |
| `backend_removal_refusal NAME` | The same answer, only looking: why it wouldn't delete the VM. |
| `backend_removal_list NAME` | Prints what `--remove` would delete. |
| `backend_remove_vm NAME` | Deletes the VM. |

Globals a backend sets, which the shared code reads:

| Set by the end of | Globals |
|---|---|
| `backend_init` | `HOST_KIND`, `GUEST_ARCH`, `ISO_CACHE_DIR`, `ISO_SUDO`, and if it needs them, `BACKEND_FILES`, `HOST_OS_DESC`, `RAM_FREE_SOFT` |
| `backend_host_facts` | `HOST_CPUS`, `HOST_RAM_MIB`, `VMS_RUNNING`, `VMS_VCPUS`, `RAM_FREE_MIB`, `RAM_FREE_DESC`, `DISK_FREE_GIB`, `DISK_FREE_DESC`, `ISO_SPACE_GIB` |
| `backend_network_check` | `NETWORK_DESC` |
| `backend_create_vm` | `VM_START_PROBLEM`, if the VM was made but didn't start |

## 2. The seed disc

| On the disc | What it is |
|---|---|
| `user-data` | The autoinstall config, rendered from `vm/user-data` |
| `meta-data` | `instance-id` (the hostname and a UTC timestamp, new for every VM) and `local-hostname` |
| `vendor-data` | An empty `#cloud-config`; NoCloud looks for it |
| `sb/install-into-target.sh` | Installs `sb/` into the new system |
| `sb/...` | Every file `install-into-target.sh` installs, copied from `vm/` (with `firstrun/`) |
| `sb/etc/sb-dev-tools.conf` | `vm/dev-tools.conf` with your tool sets set to `true` or `false` |
| `sb/etc/sb-vm.conf` | The VM's settings: CPUs, memory, disk, arch, host platform, network, clipboard, sound, 3D, DNS, name, release |
| `sb/etc/sb-agent-net.conf` | sb-agent's firewall rules |
| `sb/etc/sb-agent-net-detected.conf` | The public IPv4 address detected at setup |
| `sb/authorized_keys` | The host's SSH public keys, one per line |

`sh vm/install-into-target.sh --list` lists every file the script installs from `sb/`, the
rendered ones included.

Nothing on the disc is secret, and nothing should be: the scripts end up readable by every account
in the VM.

## 3. The install inside the VM

### The autoinstall config

`vm/user-data` sets up an install that asks no questions:

- **Identity:** the account `sb-admin` and the VM's hostname. Its password field holds a placeholder
  hash, which a late-command replaces.
- **Software:** the source `xubuntu-desktop` (x86_64), or `ubuntu-desktop-minimal` from the Ubuntu
  Desktop arm64 ISO (aarch64), which late-commands switch to Xubuntu's full desktop. No extra codecs
  or drivers; security updates.
- **Locale** `en_US.UTF-8`, US keyboard, the host's time zone.
- **Network:** every NIC named `en*`, DHCP for IPv4 and IPv6.
- **SSH:** `openssh-server`, with password logins off (`allow-pw: false`).
- **Disk:** the whole disk (`storage` layout `direct`).
- **Then** `shutdown: reboot`.

### The late-commands

Each runs as `sh -c` in the installer, as root, with the new system at `/target`. One that fails
stops the install. They install packages from Ubuntu's archive, so the VM needs internet access
during the install.

| # | What it does |
|---|---|
| 1 | Creates `sb-agent`: an ordinary account, no sudo or admin groups. |
| 2 | Adds sb-agent to the `kvm` group, if the new system has it (Android emulators, Claude's Cowork mode; [the risk](linux-host.md#what-it-opens-to-agents)). |
| 3–5 | Sets both passwords to `changeme` and expires them (`chage -d 0`), so each account must choose a new one at its first login. |
| 6 | Makes `/home/sb-admin` and `/home/sb-agent` mode 0750. |
| 7 | Copies the installer's DNS servers (`/etc/systemd/resolved.conf.d/sb-dns.conf`) into the new system, if any were set ([dns.md](dns.md)). |
| (`--dns`) | Writes that file from `setup.sh --dns`, in case early-commands didn't run. |
| 8 | `apt-get update`. |
| (aarch64) | Four commands: install `xubuntu-desktop` without Thunderbird and whoopsie and remove GNOME and GDM in one transaction, keep Firefox, and make LightDM the display manager. |
| 9 | Installs `openssh-server`, `qemu-guest-agent` (lets the host find the VM's address), `curl` and `git`. |
| 10 | Finds the seed disc by its label (`cidata`, or `CIDATA`), mounts it read-only at `/run/sb-seed`, runs `sh /run/sb-seed/sb/install-into-target.sh /target` and unmounts it. |
| 11 | Runs `system-setup.sh` in the new system (`curtin in-target`). |
| 12 | Sets the time zone (`/etc/localtime`) and locale (`update-locale LANG=en_US.UTF-8`). The installer leaves both to cloud-init's first boot, which the next command turns off. |
| 13 | Turns cloud-init off: `/etc/cloud/cloud-init.disabled`. |

The numbers are those of an x86_64 guest (13 commands). On aarch64 the four Xubuntu commands come
after 8, so there are 17; `--dns` adds one after 7.

### install-into-target.sh

It runs in the installer, outside the new system. If a file in its manifest isn't on the disc, or a
home folder doesn't exist, it installs nothing and stops the install. Otherwise it:

- installs each file in its `MANIFEST` with its mode;
- writes `/etc/ssh/sshd_config.d/10-sandbox.conf`;
- installs `authorized_keys` as `~/.ssh/authorized_keys` (0600, in a 0700 `~/.ssh`) for both
  accounts. If the file is empty, it warns that nobody can log in over SSH yet.

It refuses to install into `/`, so it can't overwrite a running VM's firewall rules and settings.

### system-setup.sh

It runs as root inside the new system, before the first boot, so it enables services but starts
none. Its output is also saved in `/var/log/sb-system-setup.log`. In order, it:

1. Installs `spice-vdagent x11-utils x11-xserver-utils bubblewrap socat git curl iptables zenity
   python3 nginx`.
2. Removes the apt packages `thunderbird`, `whoopsie`, `apport` and `apport-gtk`
   ([why](tools.md#what-every-vm-gets)).
3. Sets up AppArmor for bubblewrap.
4. Limits `su` and `su-rs` to root and the sudo group, and makes every other copy of su refuse
   everyone else.
5. Adds the polkit rule that keeps sb-agent and its containers from authenticating as an
   administrator, and from using udisks (mounting disk images).
6. Keeps the joystick driver (`joydev`) from loading, with `/etc/modprobe.d/sb-no-joystick.conf`.
   QEMU's tablet, which carries the viewer's pointer, also shows as a joystick that every account
   can read, so sb-agent could follow the pointer and clicks while sb-admin's desktop is in front.
7. Turns sleep off for the whole VM with `/etc/systemd/sleep.conf.d/10-sb-no-sleep.conf`
   (`AllowSuspend=no` and the other sleep modes). Nothing in a VM can wake it from suspend (s2idle),
   not the keyboard, the mouse or the network, so a suspended VM freezes in the viewer until it's
   forced off. `screensave.sh` turns off xfce4-power-manager's idle suspend (`inactivity-on-ac` 0:
   in 4.20 the old "never", 14, suspends after 14 minutes), but any account's session or the login
   screen could still ask; with sleep disallowed, logind refuses them all. This applies on every
   host (KVM and UTM, x86_64 and ARM). The login screen doesn't blank either:
   `/etc/lightdm/lightdm.conf.d/50-sb-no-blank.conf` starts LightDM's X server with `-s 0 -dpms`.
8. Enables `ssh.socket` (a failure only warns).
9. Runs `agent-net install`: sb-agent's firewall.
10. Runs `llm-proxy install`: the [LLM proxy](llm-proxy.md), which keeps API keys from sb-agent.
11. Writes the window theme `Greybird-4px-border`: Greybird with 4-pixel side and bottom borders,
    which are easier to grab. `screensave.sh` switches each account to it at login. Without
    Greybird, it only warns.
12. Runs `dev-tools-system.sh`: the apt developer tools, plus VS Code, Cursor, the ChatGPT app or the
    Claude app if you chose them ([tools.md](tools.md)). A failed app download only warns.

Steps 3 to 6 are explained in [section 6](#6-security-measures-in-the-vm).

## 4. What lands where in the VM

From the seed: `MANIFEST`, at the top of `vm/install-into-target.sh`, lists each file with its mode
and where it goes in the VM. The script also writes `/etc/ssh/sshd_config.d/10-sandbox.conf` (0644),
and installs `sb/authorized_keys` as `~/.ssh/authorized_keys` (0600) for both accounts.

Written during the install by `system-setup.sh` and the scripts it runs:

| In the VM | Written by | What it is |
|---|---|---|
| `/etc/apparmor.d/bwrap`, `/etc/apparmor.d/disable/bwrap-userns-restrict` (a link) | `system-setup.sh` | The bubblewrap profile, and Ubuntu's turned off |
| `/usr/bin/su` and `/usr/lib/cargo/bin/su` as `root:sudo 4750` (`dpkg-statoverride`) | `system-setup.sh` | Only root and the sudo group can run su or su-rs |
| A `pam_wheel.so use_uid group=sudo` line in `/etc/pam.d/su` | `system-setup.sh` | Other copies of su, such as the core24 snap's, refuse anyone outside the sudo group |
| `/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules` | `system-setup.sh` | Only the sudo group can authenticate as an administrator, or use udisks |
| `/etc/modprobe.d/sb-no-joystick.conf` | `system-setup.sh` | No joystick device, through which any account could follow the pointer ([system-setup.sh](#system-setupsh), step 6) |
| `/etc/lightdm/lightdm.conf.d/50-sb-no-blank.conf` | `system-setup.sh` | The login screen never blanks ([system-setup.sh](#system-setupsh), step 7) |
| `/etc/systemd/sleep.conf.d/10-sb-no-sleep.conf` | `system-setup.sh` | The VM never sleeps: nothing could wake it ([system-setup.sh](#system-setupsh), step 7) |
| `/usr/local/share/themes/Greybird-4px-border/` | `system-setup.sh` | The window theme with wider borders ([system-setup.sh](#system-setupsh), step 11) |
| The files in [firewall.md's list](firewall.md#files-and-logs) that `agent-net install` writes | `agent-net install` | What loads sb-agent's firewall at every boot and keeps it in force |
| The `sb-llm-proxy` account and `/etc/sb-llm-proxy/keys/` | `llm-proxy install` | The [LLM proxy](llm-proxy.md)'s keys, which only root and the proxy can read |
| `/etc/apt/apt.conf.d/80sb-llm-proxy` | `llm-proxy install` | After a package change, restarts the proxy if the change replaced nginx or a library it runs, such as OpenSSL (`llm-proxy after-update`) |
| `/etc/containers/nodocker` | `dev-tools-system.sh` | Stops podman-docker printing its notice on every `docker` command |
| The AI apps' install folders as `root:sb-agent 0750` (`dpkg-statoverride`), and hidden entries in `~sb-admin/.local/share/applications/` | `dev-tools-system.sh` | Only sb-agent can run VS Code, Cursor, the ChatGPT app and the Claude app ([tools.md](tools.md#how-ai-tools-are-kept-to-sb-agent)) |

Enabled: `ssh.socket`, `sb-agent-net.service`, `sb-agent-net-detect.timer`, `sb-llm-proxy.service`.
Masked: the units `agent-net install` turns off
([firewall.md](firewall.md#what-it-turns-off-and-why)), and `nginx.service`.

The five autostart entries run at every Xfce desktop login (`OnlyShowIn=XFCE;`), not over SSH:

| Entry | Runs | For |
|---|---|---|
| `sb-firstrun.desktop` | `/usr/local/bin/sb-firstrun` | every account: its first-login setup ([section 5](#5-the-first-logins)) |
| `sb-auto-resize.desktop` | `/usr/local/lib/sandbox-vm/auto-resize.sh` | every account; resizes the desktop to the viewer window |
| `sb-screensave.desktop` | `/usr/local/lib/sandbox-vm/screensave.sh` | every account; turns off the screensaver, lock screen, screen blanking and idle sleep ([why](#the-screen-doesnt-lock)), hides the desktop's Home and Trash icons, and widens the window borders |
| `sb-panel-launchers.desktop` | `/usr/local/lib/sandbox-vm/panel-launchers.sh` | every account; adds top panel icons for the apps it can start; for sb-agent, also turns off [Clipman's history](network.md#clipboard-sharing) |
| `sb-agent-net-popup.desktop` | `/usr/local/bin/agent-net popup` | shows only for sb-admin, until it clicks **Don't show at login** |

Logs:

| Log | What's in it |
|---|---|
| `serial.log` in the VM's folder (Linux host) | The VM's serial console: the installer's, then the installed system's kernel messages and login prompt. The host only reads it: nothing typed reaches the VM through it. |
| `/var/log/sb-system-setup.log` | `system-setup.sh` and `dev-tools-system.sh` at install |
| `~/sb-firstrun.log` | Each account's first-login setup |
| Kernel log, prefix `sb-agent blocked: ` | Connections sb-agent's firewall refused ([firewall.md](firewall.md#files-and-logs)) |

## 5. The first logins

`sb-firstrun` starts at every desktop login. It leaves an account alone that has no script
(`/usr/local/lib/sandbox-vm/firstrun/<account>.sh`) or no work left (`<account>.sh --pending`).
Otherwise it opens a terminal titled "Sandbox setup (<account>)", so you can watch and answer sudo.
There it lists what's to do, runs the script, appends everything to `~/sb-firstrun.log`, and ends
with "Sandbox setup complete at ..." or "Sandbox setup FAILED (exit N) at ... It will retry at your
next login." If a step prints nothing for a minute, it prints a "Still running" line, so a quiet step
doesn't look hung. A lock (`~/.config/sb-firstrun/running.lock`) keeps a second login from starting it
twice.

What finished is recorded as SHA-256 checksums in stamp files. A failed run writes no stamp, so it
runs again at the next login. A run counts as failed when a tool it installs doesn't then run (an
installer can end without an error and leave nothing), or when Podman's Docker socket couldn't be
turned on. A changed script no longer matches its stamp, so it runs again too.

| Account | Script | Does | Done when |
|---|---|---|---|
| sb-admin | `firstrun/sb-admin.sh` | Waits up to about a minute for the network, runs `sudo apt-get update`, installs Google Chrome, and removes the Thunderbird snap (snapd doesn't run during the install: [tools.md](tools.md#what-every-vm-gets)). It tries both, and fails if either failed. | `~/.config/sb-firstrun/sb-admin.sha256` matches `sb-admin.sh` itself |
| sb-agent | `firstrun/sb-agent.sh` | Runs each of these scripts whose stamp doesn't match it: `dev-tools-user.sh` (nvm + Node.js, Podman's Docker API socket), then one script per tool set that's `true` in `/etc/sb-dev-tools.conf`: `dev-tools-claude.sh`, `dev-tools-codex.sh`, `dev-tools-grok.sh`, `dev-tools-jetbrains.sh`, `dev-tools-android.sh`. It stops at the first failure; that script and the ones after it run at the next login. It refuses [any other account](tools.md#how-ai-tools-are-kept-to-sb-agent). | `~/.config/sb-dev-tools/<script>.sha256` (e.g. `dev-tools-claude.sh.sha256`) matches each script |

So sb-agent's setup also runs again when you turn a tool set on in `/etc/sb-dev-tools.conf`. A change
to `sb-agent.sh` itself doesn't make it run. VS Code, Cursor, the ChatGPT app and the Claude app
aren't in it: they came with the install, and `sb-agent.sh` ends with a note if VS Code or Cursor is
missing.

To run the setup again now, in a terminal on the VM's desktop:

```sh
sb-firstrun --in-terminal                                 # this account's script, in this terminal
rm ~/.config/sb-dev-tools/dev-tools-claude.sh.sha256      # sb-agent: make one script run again
bash /usr/local/lib/sandbox-vm/dev-tools-claude.sh        # or run it directly (safe to rerun)
```

`sb-firstrun --in-terminal` always runs sb-admin's whole script (it skips what's installed), but
only the sb-agent scripts whose stamp doesn't match.

## 6. Security measures in the VM

The table in risks.md lists each protection and its limits:
[what protects you, by threat](risks.md#what-protects-you-by-threat). This section explains the accounts,
cloud-init, AppArmor and the screen. The firewall is in [firewall.md](firewall.md), SSH in
[network.md](network.md#ssh-into-the-vm), the LLM proxy in [llm-proxy.md](llm-proxy.md), and the AI
tools in [tools.md](tools.md#how-ai-tools-are-kept-to-sb-agent).

### sb-agent can't become sb-admin or root

- **No sudo.** A late-command creates sb-agent with no admin groups. Its only other group is `kvm`,
  if the group exists ([its risk](linux-host.md#what-it-opens-to-agents)). So an agent can't use
  sudo to get root. It would need a way around that, such as [a kernel
  bug](#apparmor-and-bubblewrap).
- **Passwords change at first login.** Both accounts start with `changeme`, expired with
  `chage -d 0`, so each account must choose its own password at its first login. Expiry doesn't
  keep anyone from using `changeme`, and outside the VM nothing needs to: only someone on this host
  can reach the VM's login screen, and SSH takes only keys. Inside the VM, the next two items keep
  sb-agent from using it. Give sb-admin a strong password, different from sb-agent's
  ([setup steps](setup.md#5-log-in-as-sb-admin-then-as-sb-agent)).
- **`su` only for the sudo group.** Ubuntu has two su programs, `/usr/bin/su` and sudo-rs's
  `/usr/lib/cargo/bin/su` (`su-rs`), and each is setuid root for everyone. su lets whoever runs it
  set a new password for an account whose password has expired. If anyone could run su, anything
  running as sb-agent could take over sb-admin until sb-admin changes `changeme`, and could guess
  its password after that. So `system-setup.sh` runs
  `dpkg-statoverride --update --force-statoverride-add --add root sudo 4750` on both, and dpkg keeps
  the overrides through upgrades. There are other copies of su. The core24 snap carries its own,
  setuid root for everyone, and snapd mounts snaps so that setuid works. That su reads the VM's
  `/etc/pam.d/su`. So `system-setup.sh` adds `auth requisite pam_wheel.so use_uid group=sudo` there,
  right after `pam_rootok`. Then su refuses anyone outside the sudo group before it asks for a
  password, whichever copy runs. The file belongs to util-linux. If an update ever changes it, apt
  asks which version to keep, and unattended-upgrades holds util-linux back until you choose. Keep
  the line.
- **No admin prompts for sb-agent.** Desktop actions that need an administrator (pkexec, GUI
  package installs, ...) would otherwise ask for sb-admin's password.
  `/etc/polkit-1/rules.d/10-sb-agent-no-admin.rules` makes root the only administrator for anyone
  outside the sudo group. root has no password, so for sb-agent that prompt can't succeed. The rule
  is keyed on the sudo group, not on sb-agent's name. A rootless container's UIDs have no name, so
  a rule on the name would miss them. They have no groups either, so this rule covers them.
- **No udisks for sb-agent.** udisks lets the desktop session in front set up loop devices, mount
  and format disks with no prompt at all. Code in sb-agent's session could then have the root
  daemon mount a filesystem image it made, and the kernel parse it. The same rules file refuses
  every udisks action to anyone outside the sudo group.
- **Private homes.** `/home/sb-admin` and `/home/sb-agent` are mode 0750, so sb-agent can't read
  sb-admin's files.
- **No joystick device.** QEMU's tablet, which carries the pointer, also shows as a joystick,
  `/dev/input/js0`, that every account can read. sb-agent could then follow the pointer and clicks
  while sb-admin's desktop is in front. So its driver, `joydev`, isn't loaded. It never gets keys.

### cloud-init is off

The install sets everything up, then turns cloud-init off with `/etc/cloud/cloud-init.disabled`.
Otherwise cloud-init would act at boot, on the seed disc a Mac keeps attached and on the
installer's leftover config.

### AppArmor and bubblewrap

The agents' sandboxes (Claude Code's, Codex's, Grok's) run commands in bubblewrap, which needs user
namespaces. Ubuntu's AppArmor blocks unprivileged user namespaces except for programs whose profile
allows them. `system-setup.sh` writes this profile, `/etc/apparmor.d/bwrap`:

```
# Written by the sandbox VM's system-setup.sh (it turns off bwrap-userns-restrict: see there).
abi <abi/4.0>,
include <tunables/global>

profile bwrap /usr/bin/bwrap flags=(unconfined) {
  userns,
  include if exists <local/bwrap>
}
```

It runs bwrap unconfined, so bwrap and everything it runs can set up user namespaces, which the
agents' sandboxes need.

Ubuntu 26.04 ships its own profile for bwrap, `/etc/apparmor.d/bwrap-userns-restrict`. It takes every
capability away from what bwrap runs. That breaks Claude Code's sandbox, which nests a user namespace
inside bubblewrap's (anthropics/claude-code#87680). Both profiles are named `bwrap`, so with both
installed, which one gets loaded varies from boot to boot. So `system-setup.sh` turns the shipped
one off with a link in `/etc/apparmor.d/disable/`, which keeps working after an apparmor package
update. VS Code is covered by Ubuntu's own profile for it, `/etc/apparmor.d/code`.

**The trade-off:** any account can run bwrap, so anything sb-agent runs can get user namespaces
through it, and Ubuntu's restriction doesn't hold for sb-agent. sb-agent's firewall still covers
them, but they expose much more of the kernel to unprivileged code, so a kernel bug could give an
agent root in the VM, and root can remove that firewall. That's one reason to also block your
networks on the host, where nothing in the VM can change the rules
([Linux, with NAT](linux-host.md#filter-the-vms-traffic-on-the-host)). setup.sh doesn't add those
rules for you. On a Mac, this repo gives no host rules, so the VM's firewall is the only layer
([more](mac-host.md#firewall-on-the-mac)).

### The screen doesn't lock

`screensave.sh` runs at every desktop login, for both accounts, and turns off the screensaver, the
lock screen and screen blanking, so the VM's desktop stays as you left it in the viewer. The login
screen doesn't blank either: LightDM starts its X server with `-s 0 -dpms`
([system-setup.sh](#system-setupsh), step 7). Your host's own screen lock protects the VM's window
instead.

A screen lock stops people at the keyboard, not code, so it wouldn't slow down anything already
running in the VM. Reaching the VM's display takes the viewer on your host, and `sudo` still asks
for sb-admin's password. What's left: if you leave an sb-admin session open and step away from an
unlocked host, anyone there can use that session. So lock your host, and log out of sb-admin when
you're done with it.

To have a lock screen in an account, stop `screensave.sh` running there, or the next login resets
it. In that account:

1. Open **Settings**, then **Session and Startup**, and on the **Application Autostart** tab uncheck
   **Screensaver Off**.
2. Log out and back in.
3. Turn the lock on in the screensaver settings.

The script's other settings, such as the wider window borders and hidden desktop icons, stay as they
are. They just aren't applied again in that account.

### The VM can't see your host's screen

Code in the VM can't see your host's screen. It also can't see what you type in your host's other
windows. It only gets what you type while the VM's window has focus. The VM runs its own desktop,
and your host just shows it in a window. That's true whether your host uses X11, Wayland or macOS.

These can still cross over:

- **The clipboard**, which is shared by default ([how to turn it off](network.md#clipboard-sharing)).
- **Your microphone**, while the VM's window is open
  ([how to see it, and turn sound off](network.md#sound-and-the-microphone)).
- **`ssh -X` or `-Y`**, which you should [never use](network.md#never-use-ssh--x-or--y).
- **A bug that breaks out of the VM** ([more](risks.md#even-a-vm-isnt-absolute)).

Inside the VM, code running as sb-agent can see sb-agent's screen and keys, because the VM's desktop
uses X11. So don't type anything there that you wouldn't give an agent
([rules 3 and 4](../README.md#rules)). You never need sb-admin's password there.

At the login screen, keep the default session. **Xfce Session (Wayland)** is also listed, but this
project doesn't test it, and window resizing relies on X11.

## 7. Check a VM with verify-vm

The easy way runs it as both accounts from the host, with
[`./setup.sh --verify NAME`](options.md#check-a-vm-from-the-host). You can also run it in a new
terminal on the VM's desktop, without sudo, as each account. As sb-admin, `sudo -v` first lets it
also run the checks that need root:

```sh
sudo -v && verify-vm      # as sb-admin
verify-vm                 # as sb-agent, once its setup has finished
verify-vm --emulators     # also boot each Android emulator headless (a few minutes each)
```

It prints PASS, FAIL, WARN or SKIP for each check, then "N passed, N failed, N warnings", and exits
non-zero if anything failed. It changes nothing, apart from a tiny test container image that it
removes again. sb-agent's run reports what that account sees, so code running as sb-agent can change
it ([more](options.md#check-a-vm-from-the-host)).

| Section | Checks |
|---|---|
| Install | The sandbox's files are in place; cloud-init is off; qemu-guest-agent runs |
| Accounts and SSH | This account's password is no longer `changeme`; sb-admin has sudo; sb-agent has no group that leads to root (`sudo admin wheel adm systemd-journal shadow input lxd incus-admin docker libvirt disk empower`) and is in `kvm` (if that group exists); nobody else is in the `sb-agent` group, or has it as their own; `su` and `su-rs` are `root:sudo 4750`; `/etc/pam.d/su` has the pam_wheel line, and in sb-agent's run each snap's su refuses without a password prompt; the polkit rule (no admin prompts, no udisks); homes 0750; the six sshd settings; the SSH server listens; the host's keys are installed |
| Hardware, Display, Nested virtualization (KVM), Network | CPUs, memory and disk against `/etc/sb-vm.conf`; sound only if chosen; no joystick device; 3D acceleration (none after `--no-3d`), LightDM starts X with `-s 0 -dpms`, so the login screen doesn't blank; spice-vdagent and auto-resize; the VM can't sleep; `/dev/kvm`; DNS, HTTPS and the network tools |
| sb-agent firewall (agent-net) | The private networks are blocked, and no allowed network or allowed port covers a whole blocked one; the public IPv4 address was detected in the last 2 days; the service is on, and so is the timer (a warning if you turned it off), the popup entry is there. As sb-admin after `sudo -v`: the rules are in force, and a connection as sb-agent, and one from a rootless container's UID, each raise the firewall's own counter. As sb-agent: it can't change the network settings, a connection into each blocked network is refused, UDP and multicast are stopped, and so is a rootless container's UID |
| LLM proxy | The proxy runs, in its sandbox (its own account, `PrivateDevices`, `ProtectSystem=strict`, `ProtectHome`, `NoNewPrivileges`, `LimitCORE=0`, the private networks in `IPAddressDeny`, and each network agent-net blocks; an `IPAddressAllow` of a whole private network, of what detect found, of all of a network sb-agent's rules block, of the gateway with bridged networking, or of the gateway's NAT64 form fails; the gateway with NAT, an address inside a blocked network or a LAN-wide range warns), and listens only on `127.0.0.1:4141`; Ubuntu's own nginx service is masked; it refuses what isn't a provider's API (404), another host name (421) and a web page from outside the VM (403); sb-agent isn't in the `sb-llm-proxy` group. As sb-agent: it can't open the keys' folder. As sb-admin after `sudo -v`: only root and the proxy can read the keys. A crash's core dump doesn't go to apport |
| Containers (system), Agent sandboxes (bubblewrap) | Podman and friends; our bwrap profile, Ubuntu's turned off, the loaded profile (needs root: as sb-admin after `sudo -v`), and a user namespace inside a bubblewrap sandbox |
| First-run setup (sb-firstrun) | As sb-admin, that its setup finished; Chrome, LibreOffice and the Firefox snap are installed; Thunderbird and whoopsie are gone |
| AI desktop apps | Each chosen app is installed and only sb-agent can run it. As sb-admin, also that its menu hides them and that no AI agent CLIs are in its account |
| Developer tools, Containers (sb-agent), Android (sb-agent) | As sb-agent only: each tool set's stamp and commands, rootless Podman running a container, `DOCKER_HOST` in the desktop session (with the desktop running), the Android tools |
| Clipboard history | As sb-agent: Clipman's history is off, and no history is saved |

It reads `/etc/sb-vm.conf` to learn the host. A VM on a Mac has no 3D acceleration and no KVM, so
those checks are skipped there rather than failed.

## 8. Update the scripts in an existing VM

The seed is used only during the install, so to give an existing VM a changed script, copy it into
place yourself:

1. On the host, in the repo, copy the changed files into sb-admin's home. sb-admin's password must
   be [changed first](network.md#change-the-password-first); the
   [setup step 6](setup.md#6-connect-from-the-host) says how to find the address, and when to add
   `-i ~/.ssh/KEY`.

   ```sh
   scp vm/dev-tools-claude.sh sb-admin@ADDRESS:
   ```

2. In the VM, as sb-admin, install each one where `MANIFEST` in `vm/install-into-target.sh` says,
   with its mode:

   ```sh
   sudo install -m 755 ~/dev-tools-claude.sh /usr/local/lib/sandbox-vm/dev-tools-claude.sh
   ```

3. Then do what the table below says for that file.

| Changed | Then |
|---|---|
| `firstrun/sb-admin.sh`, `dev-tools-user.sh`, `dev-tools-<set>.sh` | It runs again at that account's next desktop login, since it no longer matches its stamp (or now: `sb-firstrun --in-terminal`). Until then, `verify-vm` warns that it "changed since its last run". |
| `firstrun/sb-agent.sh` | Nothing: the next login uses it. |
| `dev-tools-system.sh` | `sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh` |
| `tool-set-lib.sh` | Nothing runs again: each stamp holds only its own script's checksum. To run a tool set again with the new file, as sb-agent, delete its stamp (e.g. `rm ~/.config/sb-dev-tools/dev-tools-claude.sh.sha256`), then run `sb-firstrun --in-terminal`. |
| `llm-proxy`, `llm-proxy.conf`, `llm-proxy-forward.conf`, `sb-llm-proxy.service` | `sudo llm-proxy install`: it reloads systemd and restarts the proxy. It keeps the keys you set. |
| `agent-net`, `netrule.py` | `sudo agent-net apply`: it rewrites the files `agent-net install` writes ([firewall.md](firewall.md#files-and-logs)) if they changed, then loads the rules again. Only `sudo agent-net install` turns printing, mDNS and PackageKit off again. |
| `verify-vm.sh` (installed as `verify-vm`), `firstrun/sb-firstrun`, `auto-resize.sh`, `screensave.sh`, `panel-launchers.sh`, the `.desktop` files | Nothing: the new version is used the next time it runs (`auto-resize.sh` and the `.desktop` files: at the next desktop login). |
| `user-data`, `install-into-target.sh`, `system-setup.sh` | They run only during an install: [recreate the VM](../README.md#recreate-the-vm), or make the same change by hand with sudo. |

Don't copy `vm/dev-tools.conf` into the VM: it's only the template, and the `/etc/sb-*.conf` files
are made for each VM. To change the tool sets, edit `/etc/sb-dev-tools.conf`
([tools.md](tools.md#change-the-tool-sets-later)). To change the firewall, use `agent-net`
([firewall.md](firewall.md)). `/etc/sb-vm.conf` only records how the VM was made, for verify-vm;
editing it changes nothing. To change the VM's size or network mode,
[recreate the VM](../README.md#recreate-the-vm).

## 9. Where the code is

Each script is an entry file plus, for the big ones, its parts in a folder of the same name, one
job each. The entry file sources its parts in order; `tests/check.sh` checks them all.

| Path | What it does |
|---|---|
| `setup.sh` | Checks it runs in bash, then runs `host/common.sh`'s `main` |
| `host/names.sh` | What setup.sh and sandbox-git have to agree on: what a VM name may be, and setup.sh's SSH key. The SSH settings for every connection to a VM are here too. |
| `host/common.sh`, `host/common/` | setup.sh's code for every host: `options.sh`, `ubuntu-iso.sh` (with `ubuntu-cdimage-key.gpg`), `vm-name.sh`, `vm-size.sh`, `agent-firewall.sh`, `seed.sh` (with `timezone.py`), `summary.sh`, `create.sh`, `remove.sh`, `verify.sh`, `helpers.sh` |
| `host/linux.sh`, `host/linux/` | The Linux backend (libvirt): `checks.sh`, `storage.sh`, `domains.sh`, `host-facts.sh`, `network.sh`, `virt-install.sh`, `summary.sh`, `create.sh`, `vm-state.sh`, `vm-ipv4.sh` (sandbox-git uses it too), `remove.sh`, `helpers.sh`, and its Python programs. `prepare-host.sh` and `unprepare-host.sh` set the host up for it and undo that |
| `host/mac.sh`, `host/mac/` | The macOS backend (UTM): `checks.sh`, `utm.sh`, `host-facts.sh`, `network.sh`, `summary.sh`, `create.sh`, `vm-ipv4.sh`, `vm-state.sh`, `remove.sh`, `helpers.sh`, its Python programs, the plist template and the empty disk. `host/mac/dns-forwarder.sh` is the Mac's DNS forwarder ([dns.md](dns.md)) |
| `host/common/render-seed.py` | Renders the seed from `vm/` and setup.sh's settings |
| `sandbox-git`, `host/sandbox-git/` | Git sync with the VM: `commands.sh` (init, push, remove, diff), `fetch.sh`, `scan.sh`, `find-vm.sh`, `vm-ssh.sh`, `aliases.sh`, `helpers.sh`, `scanner-settings.sh` (semgrep's settings, which `vulnerability-scanning.sh` shares), `tree-size.py`, `export.py`, `renamed.py`, `scan-summary.py`, `clean.py`, `invisible.py` |
| `vulnerability-scanning.sh` | Runs the scanners on the repo you're in (sandbox-git's `scanRepo` command runs it; [vulnerability-scanning.md](vulnerability-scanning.md)) |
| `vm/` | What goes into the VM: the autoinstall config, the install and setup scripts, `agent-net` and `netrule.py` (the firewall), `verify-vm.sh`, the first-run scripts and the tool sets |
| `tests/` | `check.sh` (ShellCheck, Python syntax, the tests), `same-functions.sh` (after a refactor that only moves code), `test_netrule.py` |

`vm/agent-net` (the firewall) and `vm/verify-vm.sh` stay one file each: each is installed into the
VM as one program, and the firewall's boot service shouldn't depend on more files being in place.

