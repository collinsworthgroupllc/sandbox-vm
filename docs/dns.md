# DNS: questions and debugging

How to tell when the VM's DNS is the problem, where its DNS comes from, and how to fix it, with NAT
and with bridged. [Why the install fails this way](#why-the-install-fails-this-way) is at the end.

## Signs of a DNS problem

- **The install fails at `apt-get update --error-on=any`.** The installer's "Installation failed"
  dialog names the command, and the journal ([how to read it](mac-host.md#if-the-install-fails))
  shows `Temporary failure resolving 'ports.ubuntu.com'` (`archive.ubuntu.com` on x86_64)
  ([why](#why-the-install-fails-this-way)).
- **In the installer or a running VM**, `ping -c 3 1.1.1.1` answers but `getent hosts ubuntu.com`
  prints nothing, and `apt update` says `Temporary failure resolving`.
- **Only company names fail** (`host.corp.example`), while public ones work.

## Where the VM's DNS comes from

The VM asks for DNS servers by DHCP, in the installer and once installed, unless you give
[`--dns`](options.md) or set them by hand ([Change DNS in a VM](#change-dns-in-a-vm)).

| | NAT on a Mac | NAT on Linux | Bridged |
|---|---|---|---|
| The DNS server DHCP gives the VM | the Mac (the gateway, usually `192.168.64.1`): macOS's DNS service for UTM's Shared Network | the host (the gateway, usually `192.168.122.1`): libvirt's dnsmasq | whatever the LAN's DHCP server gives, usually your router |
| How it looks names up | like the Mac, with every resolver `scutil --dns` lists, the VPN's company domains included | like the host (`/etc/resolv.conf` there) | like the LAN: none of the host's DNS settings apply |
| What a VPN on the host can do to it | stop it answering the VM | the same, less often | nothing: the VM's traffic doesn't use the host's VPN |

So with NAT, `ping 1.1.1.1` can work when names don't resolve: the host still forwards the VM's
traffic out, but DNS is a separate service on the host, at the gateway address, and a VPN client can
stop it answering the VM (or drop what the VM sends it).

## Diagnose it step by step (NAT)

Run these in a terminal in the VM: in the installer, before you click **Install** (Ctrl+Alt+T); in an
installed VM, as **sb-admin**. sb-agent's firewall blocks private addresses, the gateway among them,
so step 5 always fails as sb-agent even when DNS is fine.

1. **Does the VM have an address and a gateway?**
   ```sh
   ip -4 addr show       # an inet address, e.g. 192.168.64.5/24
   ip route              # "default via 192.168.64.1": the gateway, the host
   ```
   No address: it's the network, not DNS. Check the VM's network setting in UTM or virt-manager.
2. **Does traffic get out?**
   ```sh
   ping -c 3 1.1.1.1
   ```
   No answer: it's the network, not DNS (a VPN may be blocking the VM's traffic altogether).
3. **Which DNS servers does the VM use?**
   ```sh
   resolvectl status
   ```
   Under **Global**, the servers from `--dns` if you gave it. Under the network link (`enp0s1`, say),
   the one DHCP gave, normally the gateway.
4. **Does the VM's own lookup work?**
   ```sh
   resolvectl query ubuntu.com
   getent hosts ubuntu.com
   ```
   If these work, so does DNS; a name that still fails isn't known to the server (try it on the host).
5. **Does the host's DNS answer?** Put in the gateway from step 1.
   ```sh
   dig +time=2 +tries=1 @192.168.64.1 ubuntu.com
   ```
   `communications error` or `no servers could be reached`: the host isn't answering the VM.
6. **Does a public DNS server answer?**
   ```sh
   dig +time=2 +tries=1 @1.1.1.1 ubuntu.com
   ```
7. **Do company names resolve?** Use a name only your company's DNS knows.
   ```sh
   dig +time=2 +tries=1 @192.168.64.1 host.corp.example
   ```
8. **On the Mac**, see how it resolves names, and check that it has the gateway address:
   ```sh
   scutil --dns | less                   # resolver #1 is the default; the others are per domain
   dig host.corp.example                 # works for the Mac itself?
   ifconfig | grep 'inet 192.168.64.1 '  # there while a VM on the Shared Network runs
   ```
9. **Is the VPN the cause?** Disconnect it and repeat step 5. If the Mac now answers, the VPN client
   is what stops it.

What the results mean:

| Step 2 (ping) | Step 5 (host) | Step 6 (public) | Cause | Fix |
|---|---|---|---|---|
| fails | | | no network at all | not DNS: the VM's network setting, or the VPN blocking the VM |
| answers | answers | | DNS works | if one name fails, the host can't resolve it either (step 8) |
| answers | times out | answers | the host's DNS doesn't answer the VM (usually a VPN) | [the forwarder](#use-the-macs-dns-through-a-forwarder), or [public DNS](#choose-a-fix) |
| answers | times out | times out | the network blocks DNS to outside servers too | [the forwarder](#use-the-macs-dns-through-a-forwarder): its lookups come from the Mac |
| answers | answers, but not company names (step 7) | | the host's DNS service doesn't use the VPN's resolvers | [the forwarder](#use-the-macs-dns-through-a-forwarder) |

If `dig` answers but `getent hosts` doesn't, systemd-resolved is the problem: run
`sudo systemctl restart systemd-resolved` and look at `journalctl -u systemd-resolved`.

## Choose a fix

| Fix | Resolves | Needs | Use when |
|---|---|---|---|
| Public DNS: `--dns 1.1.1.1,1.0.0.1` | public names only | DNS to outside servers allowed (step 6 answers) | you don't need company or LAN names in the VM |
| [The forwarder](#use-the-macs-dns-through-a-forwarder): `--dns 192.168.64.1:5300` | everything the Mac resolves: company (VPN), LAN (`nas.lan`) and public names | host/mac/dns-forwarder.sh running on the Mac whenever the VM needs DNS | you need company names, or step 6 fails too |
| The VPN fixed | everything the Mac resolves | whoever runs the VPN (a setting like "allow local LAN access") | you can get it changed; then no `--dns` is needed |

## Change DNS in a VM

`--dns` (`DNS=` in a config file) sets the servers when you create the VM: setup.sh writes
`/etc/systemd/resolved.conf.d/sb-dns.conf` in the installer, from the start, and in the installed
VM, and records `DNS=` in `/etc/sb-vm.conf` (editing sb-dns.conf by hand later doesn't change that
record). The network setup (DHCP, NAT or bridged) stays the same. Use it when you already know you
need it. If a Linux install stopped at `apt-get update`, remove the VM (`./setup.sh --remove NAME`)
and create it again with `--dns`.

To change DNS in the installer or in a VM you have, write the same file by hand, with your servers
(`1.1.1.1 1.0.0.1`, or `192.168.64.1:5300` for the forwarder). Each can be an IP address,
`IPV4:PORT` or `[IPV6]:PORT`. `Domains=~.` makes systemd-resolved send every name to them, never to
the one DHCP gave.

**In the installer, before you click Install** (Ctrl+Alt+T), and only if
`getent hosts ports.ubuntu.com` prints nothing. The install copies the file into the installed VM,
so the VM keeps these servers.

```sh
sudo mkdir -p /etc/systemd/resolved.conf.d
printf '[Resolve]\nDNS=1.1.1.1 1.0.0.1\nDomains=~.\n' | sudo tee /etc/systemd/resolved.conf.d/sb-dns.conf
sudo systemctl restart systemd-resolved
resolvectl query ubuntu.com
```

**In an installed VM**, as sb-admin: the same four commands. Then check:

```sh
resolvectl status | head -8   # Global: your servers
getent hosts ubuntu.com
verify-vm                     # includes "DNS resolves ubuntu.com"
```

**Short company names** (`wiki` for `wiki.corp.example`): add the search domains the Mac uses
(`scutil --dns`, resolver #1's `search domain` lines) before `~.`, e.g.
`Domains=corp.example ~.`.

**Undo** (back to the server DHCP gives):

```sh
sudo rm /etc/systemd/resolved.conf.d/sb-dns.conf
sudo systemctl restart systemd-resolved
```

## Use the Mac's DNS through a forwarder

[host/mac/dns-forwarder.sh](../host/mac/dns-forwarder.sh) runs dnsmasq on the Mac, listening on the
VMs' gateway address on port 5300. It copies every resolver from `scutil --dns`, with its port: each
domain a VPN adds goes to that VPN's DNS servers (`server=/corp.example/10.10.0.53`), and every other
name to the Mac's default servers (resolver #1, usually your router). Its lookups come from the Mac
itself, so they take the same VPN routes as the Mac's own.

1. Install dnsmasq: `brew install dnsmasq`.
2. Start a VM on the Shared Network: UTM adds the gateway address (`192.168.64.1`) to the Mac only
   while one runs. For a new VM, create it with `./setup.sh --dns 192.168.64.1:5300` and your other
   options. Then do steps 3 and 4 before you click **Install**.
3. Start the forwarder in a terminal on the Mac, and leave it running:
   ```sh
   host/mac/dns-forwarder.sh          # dnsmasq runs as you; only a --port below 1024 needs sudo
   host/mac/dns-forwarder.sh --print  # or just show the configuration it would use
   ```
   It says how many domains and default servers it found, and writes its configuration to
   `.build/dns-forwarder.conf`. Compare that with `scutil --dns` the first time. If the macOS
   firewall asks whether dnsmasq may accept incoming connections, allow it.
4. Test it from a terminal in the VM: in the installer (Ctrl+Alt+T), or as sb-admin in an installed
   VM:
   ```sh
   dig @192.168.64.1 -p 5300 ubuntu.com
   dig @192.168.64.1 -p 5300 host.corp.example
   ```
   Add `--log` to the forwarder to see each query arrive. No answer at all: the VPN client blocks
   everything the VM sends to the Mac, and only [public DNS](#choose-a-fix) or the VPN's owner can
   help.
5. A VM created with `--dns 192.168.64.1:5300` uses the forwarder already. To point another VM at
   it, [change DNS](#change-dns-in-a-vm): in the installer before you click **Install**, or in a VM
   you have.

Keep in mind:

- **Run it again when the VPN connects, disconnects or reconnects** (after the Mac sleeps, say). The
  VPN's domains come and go with it, and the forwarder copies them only when it starts. Ctrl+C stops
  it.
- **Without it, the VM has no DNS.** `Domains=~.` sends every name to it. To fall back to a public
  server, give both: `--dns 192.168.64.1:5300,1.1.1.1`. systemd-resolved then moves to `1.1.1.1`
  when the forwarder doesn't answer, and stays there (company names fail) until it restarts or
  `1.1.1.1` fails; `sudo systemctl restart systemd-resolved` in the VM moves it back.
- **Another address:** if the VM's gateway (`ip route`) isn't `192.168.64.1`, use
  `--address GATEWAY`, and that address in the VM.
- **It listens only on the gateway address**, so it isn't offered on your LAN. A machine on your
  LAN normally has no route to that address. One that sends `192.168.64.0/24` through the Mac (a
  route someone added, or the Mac as its router) can still reach it, as macOS accepts a packet for
  any of its addresses on any interface. That machine could then look up your company's names.
  Stop the forwarder when you don't need it.
- **Port 5300**, not 53, so it doesn't clash with the Mac's own DNS service on that address. Change it
  with `--port`.

## sb-agent's firewall and DNS

sb-agent's firewall ([firewall.md](firewall.md)) filters only what sb-agent's own programs send
([sb-admin is never filtered](firewall.md#sb-admin-is-never-filtered)). It blocks private addresses
([what and why](firewall.md#what-it-blocks-by-default-and-why)): your LAN, the gateway, and the
company hosts on private addresses that the Mac reaches over its VPN.

**DNS needs nothing allowed.** sb-agent's programs send their lookups to systemd-resolved at
`127.0.0.53`, inside the VM, and that's allowed. systemd-resolved, a system service the firewall
doesn't filter, then asks the DNS servers: the gateway, the forwarder (`192.168.64.1:5300`), the
company's servers. So sb-agent gets the same answers as sb-admin, company and LAN names included.

**Connecting to what the names point at is blocked.** A company dev environment or a machine on your
LAN resolves, but sb-agent can't connect to it until you allow its address. For example, for
`dev.corp.example`, a web app on port 443:

1. As sb-agent, find its address and confirm it's blocked:
   ```sh
   getent hosts dev.corp.example        # e.g. 10.20.1.5
   curl -m 5 -sI https://dev.corp.example || echo blocked
   ```
2. As sb-admin, allow that address and port, no more:
   ```sh
   sudo agent-net allow 10.20.1.5:443 --label 'dev env'
   ```
3. As sb-agent, try again: `curl -m 5 -sI https://dev.corp.example`.

To allow it when you create the VM, use `./setup.sh --allow 10.20.1.5:443` (`ALLOW=` in a config
file). More forms (UDP ports, IPv6, whole networks) are in [Write a rule](firewall.md#write-a-rule)
and [Let sb-agent reach something](firewall.md#let-sb-agent-reach-something). Rules take addresses,
not names, so update the rule if the name's address changes
([the firewall's limits](risks.md#what-protects-you-by-threat)).

**When the DNS port does need allowing:** only for a program that sends DNS straight to a server
instead of through systemd-resolved, such as `dig @192.168.64.1` or a tool or container set up
with its own DNS server. Usually, point it at the system resolver instead. If sb-agent really needs
it, allow just that server and port, for both UDP and TCP (DNS uses TCP for large answers):

```sh
sudo agent-net allow 192.168.64.1:5300/udp 192.168.64.1:5300 --label 'DNS forwarder'
```

## Bridged: what it can and can't do

A bridged VM (`--network bridged`) is a machine on your LAN and uses the LAN's DNS
([above](#where-the-vms-dns-comes-from)), so a VPN on the host can't break it and the steps above
aren't needed. Your router's DNS resolves public names and the LAN's own
(`nas.lan`). `--dns` with public servers works too, if the LAN's DHCP gives a DNS server that doesn't
work or you'd rather not use it (and the LAN lets DNS out).

What isn't possible in bridged mode:

- **Company names, or the company's hosts.** Both are reached only through the host's VPN, which a
  bridged VM's traffic doesn't use. Use NAT for that ([network.md](network.md#choose-nat-or-bridged)).
- **The Mac's DNS or the forwarder.** There's no Shared Network gateway (`192.168.64.1`) for a
  bridged VM, so `--dns 192.168.64.1:5300` gets no answer. The forwarder could listen on the Mac's
  LAN address instead, but then any machine on the LAN could look up the company's names through
  your Mac, and the VM still couldn't reach the hosts. That isn't supported.
- **The host's DNS settings.** Nothing from `scutil --dns`, `/etc/resolver/` files, DNS filtering
  apps or the VPN's DNS policy applies to the VM.

Bridged has its own requirements ([network.md](network.md#choose-the-interface-for-bridged-mac)); on
Wi-Fi or an office network the VM may get no address at all.

## Questions

**Can I just turn the VPN off for the install?** The install then works, but the VM still uses the
host as its DNS server, so its DNS stops again once the VPN is back on. Use `--dns` (or the
forwarder) instead, or [change DNS in the VM](#change-dns-in-a-vm) afterwards.

**Does sb-agent's firewall stop the VM using the Mac's or the company's DNS?** No: see
[sb-agent's firewall and DNS](#sb-agents-firewall-and-dns).

**Can't the VM just use the VPN's DNS servers?** Only if the VPN carries the VM's traffic as well as
the Mac's, which many don't (test with `dig @10.10.0.53 host.corp.example`, a server from
`scutil --dns`). And systemd-resolved has one global list of servers, so it can't send each of many
company domains to its own servers. The forwarder does both.

**Is there a forwarder for a Linux host?** No. libvirt's dnsmasq already uses the host's DNS setup.
If it doesn't answer the VM, follow the same steps, and use `--dns` with servers that work from the
VM.

## Why the install fails this way

Every install needs the VM's name lookups to work: the seed updates its package lists from the
archive. Apple silicon (ARM) also downloads Xubuntu's packages late in the install
([why](mac-host.md#apple-silicon-arm-and-intel)). On a Linux host, libvirt's network answers the
VM's lookups, so this normally just works. A VPN on a Mac can stop the Mac answering the VM's
lookups, while the VM's other traffic still reaches the internet. So `ping 1.1.1.1` answers, and
`getent hosts` doesn't.

Three things decide where it stops:

- The installer's own mirror check fails too, but it falls back to installing offline
  (`apt: fallback: offline-install` in [vm/user-data](../vm/user-data)), so it carries on.
- `curtin in-target` copies the live session's `/etc/resolv.conf` into the new system, so the
  install's commands resolve names only if the live session does.
- apt 3.2's `apt-get update` only warns and exits 0 when it can't fetch. The seed adds
  `--error-on=any`, so a DNS failure stops the install at that step with the cause in the journal,
  rather than later at a package it can't find.
