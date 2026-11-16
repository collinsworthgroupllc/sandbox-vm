# sb-agent's firewall (agent-net)

`agent-net` manages iptables rules that keep `sb-agent` away from your networks, but not from the
internet ([its limits](risks.md#what-protects-you-by-threat)). They're on from the VM's first
boot. For the quickstart and the rules for using the VM, see the [README](../README.md).

## sb-admin is never filtered

The rules match only sb-agent's user ID and the subordinate user IDs in `/etc/subuid` that its
rootless containers run as, so they cover the containers, emulators and user namespaces sb-agent
runs. sb-admin, root, system services and any other account aren't filtered. Neither is anything
sb-admin runs with sudo, such as `sudo podman`. So with NAT and the host's VPN up, the VM as a
whole is on the corporate network.

Never run AI agents or AI apps as sb-admin. It has sudo, so an agent running as sb-admin could take
over the VM and reach your network.

## What it blocks by default, and why

| Blocked | Label in `agent-net status` | Why |
|---|---|---|
| `10.0.0.0/8`, `172.16.0.0/12` | private network | Your LAN, the host, other VMs, corporate networks you reach over a VPN. |
| `192.168.0.0/16` | private network (most home and office routers) | The same. Most home routers, and usually the VM's NAT network, are here. |
| `169.254.0.0/16` | link-local (devices without a DHCP address) | Devices on your LAN that didn't get an address. |
| `100.64.0.0/10` | carrier-grade NAT and VPNs such as Tailscale | Your Tailscale network and your provider's NAT. |
| `192.0.0.0/24` | reserved for special uses | Addresses a network can use for its own services. |
| `198.18.0.0/15` | benchmarking, and some corporate networks | Meant for lab tests, but some networks use it inside. |
| `fc00::/7` | private IPv6 networks | Private IPv6 addresses on your LAN. |
| `fe80::/10` | IPv6 link-local (the host and other VMs on this network) | Reaches the host and other VMs on the VM's network over IPv6. |
| `fec0::/10` | old IPv6 site-local networks | Retired, but still on some equipment. |
| `64:ff9b:1::/48` | local NAT64 | Set aside for NAT64 inside one network (RFC 8215). It carries IPv4 addresses inside IPv6. |
| The private ranges inside `64:ff9b::/96`, such as `64:ff9b::c0a8:0/112` | 192.168.0.0/16 through NAT64 | On an IPv6-only network, a NAT64 gateway could otherwise pass these to your LAN. The rest of `64:ff9b::/96` stays open: there, it carries all of the internet's IPv4 traffic. Every other IPv4 block, yours and the detected ones, is blocked there too, as its NAT64 form (`203.0.113.0/24` as `64:ff9b::cb00:7100/120`). |
| The host's LAN, if it's not in the ranges above | host LAN (detected at setup) | A LAN on public addresses. |
| The `/48` of each public IPv6 address on the host's LAN interfaces | your IPv6 network (detected at setup) | A `/48` is the most a site usually gets, so it covers all your router's LAN networks. The router's own public IPv6 address may be outside it ([the router's IPv6 address](#the-routers-ipv6-address)). |
| This network's public IPv4 address | public IPv4 of this network (detected at setup) | Connecting to your own public address leads back into your router: its admin page and the ports it forwards to your LAN. |
| Broadcast and multicast | dropped while any network is blocked | They reach everything on the VM's network, whatever its address. |

IPv4 and IPv6 are separate. Blocking `192.168.1.0/24` doesn't block the same devices' IPv6
addresses, so the IPv6 ranges are blocked too.

IPv4 blocks are also blocked through NAT64's well-known prefix, `64:ff9b::/96`. A network can
instead run NAT64 under a prefix taken from its own IPv6 addresses. That prefix isn't covered, so on
such an IPv6-only network sb-agent could reach a blocked IPv4 address through it. Most networks use
the well-known one.

To find the host's LAN, setup.sh reads the host's addresses:

- **Linux:** physical interfaces and the interface that carries the default route. It skips
  libvirt's, containers' and VMs' interfaces.
- **Mac:** Ethernet and Wi-Fi interfaces (`en*`) and the default-route interface, unless that is a
  tunnel, bridge or other virtual interface.

It skips an IPv4 network bigger than `/8` with a warning, as that comes from a wrong netmask.

### The public addresses are looked up again at boot and hourly

setup.sh looks up this network's public IPv4 address from the host. In the VM,
`sb-agent-net-detect.timer` runs `agent-net detect` a minute after boot, once the network is up,
and hourly. A run missed while the VM was off is caught up at the next boot.

`detect` asks `https://api.ipify.org`, then `https://ifconfig.me/ip`, then `https://icanhazip.com`,
and takes the first answer that is a public address. It asks again over IPv6
(`https://api6.ipify.org` first), and blocks the `/48` of the answer. On a Mac's NAT, which
probably gives the VM a private IPv6 address ([see below](#the-routers-ipv6-address)),
that's your network's. It also blocks the VM's own public networks: its IPv4 network if it has a
public address (for example bridged on a LAN with public addresses), and the `/48` of each public
IPv6 address it has. It keeps the last 32 networks of each family (IPv4 and IPv6) it found, newest
first, so the networks this VM used recently stay blocked. It records how its last lookup went, in
`/var/lib/sb-agent-net/last-lookup`. verify-vm passes this check only when that lookup found the
address within the last 2 days. An older or failed lookup is a warning: the host may have moved.

After moving the host to another network, don't wait for the timer:

```sh
sudo agent-net detect
```

If no lookup service answers, `detect` keeps the networks it found before, and `agent-net status`
says the public address may not be blocked.

One network it can't find: a LAN on public IPv4 addresses (some universities and offices) when the
VM uses NAT. setup.sh blocks the host's LAN when you create the VM, but in the VM, detect sees only
the NAT's private network and your one public address. After moving the host to such a LAN,
[block](#block-more) its network yourself: `sudo agent-net block A.B.C.D/LENGTH`, with the address
and prefix length the host shows (`ip -brief addr` on Linux, `ifconfig` on a Mac, where the netmask
`0xffffff00` is `/24`). agent-net takes the address as shown and blocks its whole network.

To stop the VM's lookups, as sb-admin:

```sh
sudo systemctl disable --now sb-agent-net-detect.timer
```

It stays off until you turn it back on: `allow`, `block`, `remove` and `apply` leave it alone.
`install` turns it back on.

The cost: the VM stops noticing a new network. What it has found stays blocked, but after a move
you'd have to [block](#block-more) the new network's public address yourself. setup.sh still looks
it up when you create a VM. `agent-net status` shows whether the timer is on, and verify-vm warns
while it's off. To turn it back on, at once: `sudo agent-net install`, or
`sudo systemctl enable --now sb-agent-net-detect.timer`.

## The VPN caveat

> [!WARNING]
> **With NAT and a VPN that carries all of the host's traffic, your router's real public address
> isn't blocked.** Agents in the VM can then reach your router's admin page when the VPN is off.
> Block the address yourself ([how](#block-your-routers-real-public-address)).

Connecting to your own public address from inside your LAN loops back into your router (NAT
loopback). That reaches the router's admin page and the ports it forwards to your LAN, so
sb-agent's firewall blocks the address. It finds it by asking a lookup service
([how](#the-public-addresses-are-looked-up-again-at-boot-and-hourly)). When a VPN carries that
lookup, the service sees the VPN's exit address instead. This holds on a Mac and on Linux:

| Setup | Router's real public IP blocked? |
|---|---|
| NAT, no VPN | Yes, found automatically |
| NAT, split-tunnel VPN | Yes, the lookup goes out directly |
| NAT, full-tunnel VPN | **No.** The lookup sees the VPN's exit address |
| Bridged, any VPN | Yes, the VM's traffic skips the host's VPN |

That's the router's IPv4 address. For its IPv6 address, see
[the router's IPv6 address](#the-routers-ipv6-address).

A full-tunnel VPN carries all the host's traffic. A split-tunnel VPN carries only the company's
networks.

**The risk.** While the VPN is up, a connection to your router's public address goes out through
the VPN. It reaches the router from the internet, like a stranger's, and gets only what the router
exposes there. When the VPN is off, or drops, the connection goes out directly and loops back into
the router. Agents in the VM can then reach its admin page and the ports it forwards to your LAN.
That lasts until the VM's next lookup, within the hour, finds the real address and blocks it. After
that it stays blocked until 32 newer IPv4 networks push it off detect's list (see below). So a VM
that ran with the VPN off recently has blocked the real address already. The risk is a VM that has
only ever seen the VPN, or not for a long time.
[Blocking it yourself](#block-your-routers-real-public-address) keeps it blocked for good.

**The warning.** With NAT, setup.sh checks which interface the host sends internet traffic through.
When that is a VPN's, such as `utun3` on a Mac or `tun0` or `wg0` on Linux, it warns before you
confirm, and again after the VM is made. On Linux, a tun, WireGuard, OpenVPN offload (`ovpn`) or
route-based IPsec (XFRM or VTI) interface counts whatever its name. Other Linux VPNs aren't recognized, such as IPsec through
strongSwan or libreswan set up the default way, which adds no interface of its own. On a Mac, a VPN whose interface isn't named `utun`, `ipsec` or `ppp`
isn't recognized. With either, block your router's address yourself (below). An internet
provider's PPPoE link also uses a `ppp` interface. So for a `ppp` interface, the warning
adds that if it's PPPoE, your address is blocked already.

### Block your router's real public address

Find the address on your router's status page, or on the host with the VPN off:

```sh
curl -4 https://api.ipify.org          # on the host, VPN off
```

The VM can't find it while a full-tunnel VPN is up. A router can report it over UPnP or NAT-PMP,
but many corporate VPNs block access to the LAN, so this repo doesn't rely on that.

Block it when you create the VM ([more](#set-rules-when-you-create-the-vm)):

```sh
./setup.sh --block A.B.C.D
```

Or in a VM already made, as sb-admin:

```sh
sudo agent-net block A.B.C.D
```

Either way, the rule goes in `/etc/sb-agent-net.conf`, so `detect` never drops it.

**If the address changes.** A home internet provider may change your public address now and then. A
block you added then goes stale: it still blocks the old address, and the new one isn't blocked
until `detect` finds it. `detect` finds it only when a lookup goes out directly, with the VPN off.
`detect` also keeps only the last 32 IPv4 networks it found, so a VPN that changes its exit address often
can push your router's address off that list, after a day or more. Check your router's address now
and then, and block the new one.

**A static address is safer.** Some internet providers give you a static public IP address, which
never changes. Once it's blocked, it stays blocked. A dynamic address can change, and until the new
one is blocked, agents can reach your router's admin page through it. With no VPN, that lasts until
the next hourly `detect`. With a full-tunnel VPN, it lasts until you block the new address by hand,
or until `detect` runs with the VPN off. With a static address, block it once, with `--block` or
`sudo agent-net block A.B.C.D`, and that gap never opens.

## The router's IPv6 address

> [!WARNING]
> **On a LAN with IPv6, with bridged networking or on a Mac, your router's own public IPv6 address
> may not be blocked.** Agents in the VM may then reach the router's admin page through it. Block it
> yourself.

sb-agent's firewall blocks the `/48` of your IPv6 addresses, which holds your router's LAN networks.
Many internet providers also give the router's internet side an IPv6 address of its own, outside
that `/48`. A connection to it from your LAN reaches the router itself, and many routers show their
admin page there. Nothing in the VM can look that address up, so it isn't blocked.

This matters only when the VM has IPv6. With NAT on a Linux host, it has none: libvirt's default
network has no IPv6. With bridged networking, the VM gets IPv6 from your LAN. On a Mac, NAT is UTM's
shared network, which uses Apple's vmnet. vmnet gives the VM IPv6 through NAT66 by default, so its
connections leave from the Mac's IPv6 address. Either way, detect blocks your IPv6 network again
after a move or a new prefix from your provider
([how](#the-public-addresses-are-looked-up-again-at-boot-and-hourly)), but not the router's own
address outside it. On a Mac's NAT, with a full-tunnel VPN that carries IPv6 too, the lookup sees
the VPN's address instead, as in [the VPN caveat](#the-vpn-caveat) (a bridged VM's traffic skips
the host's VPN): block your IPv6 network yourself then
(`sudo agent-net block 2001:db8:1::/48`, with your own prefix). To see
whether a VM has IPv6, run `ip -6 route show default` in it. No output means no IPv6 route, and
verify-vm then says it skipped the IPv6 probes.

**The warning.** setup.sh warns before you confirm, and again after the VM is made. With bridged
networking it always does, since the VM takes IPv6 from your LAN even when the host has it turned
off. On a Mac with NAT, it warns when the Mac has a public IPv6 address.

**Block it.** Find the router's internet (WAN) IPv6 address on its status page. Then block it when
you create the VM, with your other options:

```sh
./setup.sh --block 2001:db8:1:2::1
```

Or in a VM already made, as sb-admin:

```sh
sudo agent-net block 2001:db8:1:2::1
```

If your provider changes the address, block the new one too.

## Change the rules

Run changes in the VM as sb-admin, with sudo. Anyone can run `agent-net status`.
`agent-net --help` lists the commands. `allow` and `block` take `--label TEXT`, a note shown next to
the rule. A label is one line and can't contain `#`.

### See what's blocked

`sudo agent-net status` prints, for example:

```
sb-agent's firewall is ON: sb-agent, and the containers and emulators it runs, can't reach the
networks below. sb-admin, root and system services aren't filtered: sb-agent's DNS lookups still go
out through systemd-resolved, and printing, mDNS and PackageKit, which would reach your LAN for
it, are off.

Blocked for sb-agent, every port and protocol:
  10.0.0.0/8            private network
  172.16.0.0/12         private network
  192.168.0.0/16        private network (most home and office routers)
  169.254.0.0/16        link-local (devices without a DHCP address)
  100.64.0.0/10         carrier-grade NAT and VPNs such as Tailscale
  192.0.0.0/24          reserved for special uses
  198.18.0.0/15         benchmarking, and some corporate networks
  fc00::/7              private IPv6 networks
  fe80::/10             IPv6 link-local (the host and other VMs on this network)
  fec0::/10             old IPv6 site-local networks
  64:ff9b:1::/48        local NAT64
  64:ff9b::a00:0/104    10.0.0.0/8 through NAT64
  64:ff9b::ac10:0/108   172.16.0.0/12 through NAT64
  64:ff9b::c0a8:0/112   192.168.0.0/16 through NAT64
  64:ff9b::a9fe:0/112   169.254.0.0/16 through NAT64
  64:ff9b::6440:0/106   100.64.0.0/10 through NAT64
  64:ff9b::c000:0/120   192.0.0.0/24 through NAT64
  64:ff9b::c612:0/111   198.18.0.0/15 through NAT64
  203.0.113.7           public IPv4 of this network (detected at setup)
  broadcast, multicast  dropped while any network is blocked
Allowed exceptions:
  10.20.0.0/16          every port and protocol (setup --allow)
  10.30.1.5:8443        TCP (setup --allow)
```

Blocked ports, if there are any, are listed before the allowed exceptions. After the rules come the
commands to change them, the VPN caveat, and whether `sb-agent-net.service` and
`sb-agent-net-detect.timer` are on. With `sudo`, status also shows the rules loaded in iptables and
ip6tables with packet counts, any network connections sb-agent set up for itself, and the 10 latest
blocked attempts.

Status adds a note when something is open that you probably meant to block: the VM's own network
or `fe80::/10` (which reach the host and other VMs), IPv6 when no IPv6 network is blocked, or this
network's public IPv4 address when it hasn't been detected.

Besides the [default labels](#what-it-blocks-by-default-and-why), `detect` adds
"public IPv4 of this network (detected DATE)", "public IPv6 network of this network (detected
DATE)", "this VM's network (detected DATE)" and "this VM's IPv6 network (detected DATE)".

### Let sb-agent reach something

Open as little as you can. Prefer one address and port to a whole network
([every form of RULE](#write-a-rule)).

```sh
sudo agent-net allow 10.20.1.5:8443                      # one address and TCP port
sudo agent-net allow 10.20.0.0/16 --label 'dev network'  # a whole network
sudo agent-net allow 192.168.1.20:8080 192.168.1.20:8443 # several rules at once
```

With NAT, corporate resources the host reaches over its VPN are usually on private addresses, so
sb-agent can't reach them until you allow each one. One on a public address is reachable: [block
it](#block-more) if sb-agent shouldn't reach it. Don't allow an Android phone or watch: install apps
on it from the host instead ([android.md](android.md#real-phones-and-watches-install-from-the-host)).

agent-net prints the rules as they are now, with a note or warning when the address isn't in a
blocked network (so sb-agent could already reach it), when the allow covers blocked networks (with
a port, it opens that port on every device in them, your router included), or when it overlaps a
blocked port. An allow of part of a blocked network, such as the /24 your router is in, gets a
note: sb-agent can reach every device in that part, your router too if it's there. A blocked IPv4
network counts in its NAT64 form too, as agent-net blocks that as well.

There is no `allow --private`: allowing every private network would open your LAN to sb-agent.
For the same reason, an allow of every address, `0.0.0.0/0` or `::/0`, is refused, with or without
a port. verify-vm warns about any allowed network, or allowed port, that covers a whole blocked
network, one agent-net detect found included. With bridged networking, it also warns about any
allow that holds the VM's gateway, which is then your router.

### Keep API keys on the host

The VM's [LLM proxy](llm-proxy.md) keeps API keys from sb-agent, but they're still in the VM. A
proxy on the host keeps them out of the VM altogether
([how, and what it costs](llm-proxy.md#run-it-on-the-host-instead)). That makes this a host service
worth opening:

```sh
sudo agent-net allow 192.168.122.1:4141    # with NAT on Linux; use the port your proxy listens on
```

- **Bind the proxy to the VM's network only,** not every interface, or your whole LAN can reach it.
  With NAT, that's the host's address on that network: usually `192.168.122.1` on Linux and
  `192.168.64.1` on a Mac, which exists only while a VM is running, so start the proxy after the VM.
- **Give the VM its own key, with a spending limit.** Set the limit at the provider.
- **Keep the proxy updated, and run it as an account of its own or in a container.** It holds your
  real keys on the host, and a bug in it is a way out of the VM.
- **Know what it doesn't solve.** An agent can still spend up to the limit, and can still send out
  anything in the VM.

### Block more

```sh
sudo agent-net block 198.51.100.7          # an address
sudo agent-net block 198.51.100.0/24       # a network, e.g. your office's public addresses
sudo agent-net block 192.168.1.1:443       # one port
sudo agent-net block --private             # every private network again, with their labels
```

A blocked network is blocked for the [LLM proxy](llm-proxy.md#what-the-proxy-can-reach) too, except
a block of every address. A blocked port isn't.

To keep sb-agent off a service inside the VM, such as a database sb-admin runs, block its port on
every address that reaches it: loopback, IPv6 link-local and the VM's own network (for example
`192.168.122.0/24`; see `ip -brief addr`):

```sh
sudo agent-net block 127.0.0.0/8:5432 [::1]:5432 [fe80::/10]:5432 192.168.122.0/24:5432
```

If `ip -brief addr` also shows IPv6 addresses of the VM's own (with bridged networking, or on a
Mac), the service listens there too, and they can change. Then block the port on every address
instead. That also blocks it on servers outside the VM:

```sh
sudo agent-net block 0.0.0.0/0:5432 [::/0]:5432
```

If a rules file has a line agent-net can't read at boot, these blocks still hold
([what's left then](#if-the-rules-cant-load-at-boot)).

### Undo a rule

Write the rule as status lists it. A UDP rule needs its `/udp`.

```sh
sudo agent-net remove 10.20.1.5:8443
sudo agent-net remove 10.20.1.5:53/udp
sudo agent-net remove --private            # the private networks' rules
```

`remove` deletes the rule for that address (and port), whether it allows or blocks it.

You can't remove a network `detect` found: it would add it again. To let sb-agent reach it, allow it
instead (`sudo agent-net allow NETWORK`).

### Write a rule

A RULE is either a network or one address and port:

| RULE | Means |
|---|---|
| `10.20.0.0/16` | Everything in that network: every address, port and protocol. |
| `10.20.1.5` | One address, every port and protocol. |
| `10.20.1.5:8443` | One address and TCP port. |
| `10.20.1.5:53/udp` | One address and UDP port. |
| `10.20.0.0/16:443` | One TCP port on every address in a network. |
| `[fd00::5]:8443` | IPv6 with a port: the address goes in brackets. |
| `[fd00::5]:53/udp` | An IPv6 UDP port. |

agent-net refuses:

- host names: look the address up with `getent ahosts NAME`;
- port ranges such as `10.20.1.5:8000-8010`: add each port;
- IPv6 with a port but without brackets, such as `fd00::5:8443`: that could mean port 8443 on
  `fd00::5` or the address `fd00::5:8443`. Write `[fd00::5]:8443` for the port, or `[fd00::5:8443]`
  (or `fd00::5:8443/128`) for the address;
- a protocol without a port, such as `10.20.1.5/udp`.

agent-net stores a network with its host bits cleared (`10.20.1.7/24` becomes `10.20.1.0/24`) and a
single address without `/32` or `/128`. Status lists rules that way.

### Edit the rules file by hand

The rules live in `/etc/sb-agent-net.conf`, one per line:

```
block-network NETWORK [label]        sb-agent can't reach anything in NETWORK (or one address)
allow-network NETWORK [label]        except anything in this network: every port and protocol
allow ADDRESS PORT tcp|udp [label]   except this address (or network) and port
block ADDRESS PORT tcp|udp [label]   sb-agent can't reach this
```

A label is the rest of the line, and `#` starts a comment. agent-net rewrites the file on every
change and doesn't keep comments. After editing it, load it:

```sh
sudoedit /etc/sb-agent-net.conf
sudo agent-net apply
```

If a line is wrong, `apply` says which one, changes nothing, and the rules loaded now stay in force.

### If the rules can't load at boot

`sb-agent-net.service` loads the rules at every boot, before the network comes up. If it can't, the
service shows as failed and blocks as much as iptables will let it. The network comes up either way.

| What went wrong | What's left | `sudo agent-net status` says |
|---|---|---|
| `/etc/sb-agent-net.conf` is missing, or either rules file has a line it can't read | Every private network, and each `block-network` and `block` line it can read, are blocked, over IPv4 and IPv6. So a port you blocked to keep sb-agent off a service in the VM stays blocked. A line with an address it can't read (a typo such as `203.0.113.700`) is left out, as iptables would refuse it and every other block with it. Nothing is allowed. | FAILED to load its rules |
| iptables or ip6tables can't load even those | For the family that refused them, it tries again with only the private networks, without the blocked ports, and status says so. The other family keeps its blocks. If even those can't load, only the family that loaded is blocked. sb-agent can reach everything over the other, or over both if neither loaded. | FAILED to load its rules, or OFF |
| iptables isn't installed | Nothing is blocked | OFF |

A missing `detected.conf` isn't an error: the rules load without the networks `agent-net detect`
found, and verify-vm warns.

Only the first case keeps sb-agent off your networks. The other two need iptables itself to be
broken, and sb-agent can then reach what should be blocked until that's fixed. verify-vm fails in
all three. Without sudo, status can't look at what's loaded, and says so. See why with
`sudo journalctl -b -u sb-agent-net.service`, fix the problem and run `sudo agent-net apply`.

If loading the rules hangs instead of failing, the service keeps waiting. It has no time limit,
because a timeout would kill it before it could fall back, and the network would come up with no
rules. So the VM stops at boot, with no network and no way to log in: safe, but inconvenient. The
boot messages show `A start job is running for Firewall rules for sb-agent` (press Esc if a boot
splash hides them). If that happens, [recreate the VM](../README.md#recreate-the-vm).

None of this can run if `agent-net` itself is missing or can't be executed: then nothing is loaded,
and the network comes up anyway. `agent-net install` warns about that, and verify-vm fails.

### The login notice

When sb-admin logs in to the desktop, a window titled "sb-agent's firewall" shows whether the
firewall is on, what's blocked and allowed, the commands to change it, the VPN caveat, and a
reminder never to run AI agents as sb-admin. No other account sees it.

**OK** closes it. **Don't show at login** hides it from then on, by creating
`~/.config/sb-agent-net/popup-off`. To show it at login again:
`rm ~/.config/sb-agent-net/popup-off`. To see it now: `agent-net popup --print` in any terminal.
`agent-net popup` opens the window, as sb-admin in the desktop, unless you hid it.
`agent-net status` shows all of it and more.

### Set it up again

`agent-net install` writes its files ([Files and logs](#files-and-logs)), turns the detect timer on
and starts it, and turns off the system services that would reach your LAN for sb-agent
([which and why](#what-it-turns-off-and-why)). The VM's install runs it
([how-it-works.md](how-it-works.md)). If it can't turn those off, it does the rest and then exits
with an error, which stops the VM's build. If one of the files it writes is a symlink, agent-net
leaves it alone and warns. `apply` and every change put those files back if they're missing or
changed. They turn the boot service on if it's off, but leave the timer as it is, so turning it off
lasts ([how](#the-public-addresses-are-looked-up-again-at-boot-and-hourly)).

## Set rules when you create the VM

`--allow RULE` builds an exception into the VM's first rules. It takes the same
[RULE](#write-a-rule) as `agent-net allow`, and you can repeat it:

```sh
./setup.sh --claude --allow 10.20.0.0/16 --allow 10.30.1.5:8443
```

In a `--config` file, use one `ALLOW=` line per rule. `--allow` options add to them.

```
ALLOW=10.20.0.0/16
ALLOW=10.30.1.5:8443
```

`--block RULE` adds a block the same way, like `agent-net block`, for example your router's real
public address ([the VPN caveat](#the-vpn-caveat)). In a config file, use `BLOCK=` lines. setup.sh
refuses a `--block` of the same rule as an `--allow`. A blocked network inside an allowed one does
nothing, as the allowed network wins, and the summary warns about it. A blocked port wins over
every allow. In the VM these rules have the label "setup --block".

setup.sh checks every rule before it changes anything, and stops with the reason if one is wrong.
The summary lists what's blocked and, under "allowed through it:", each `--allow`. It warns when an
`--allow` covers blocked networks (with a port, it opens that port on every device in them), or takes the place of the rule blocking the same network (for
example `--allow 192.168.0.0/16`). An `--allow` of part of a blocked network gets a note beside it in
that list. Use `--dry-run` to see the rules without creating the VM. In the
VM these rules have the label "setup --allow". Every other setup.sh option is in
[options.md](options.md).

## The order rules apply in

The first rule in the VM's OUTPUT chain sends sb-agent's packets through agent-net's rules, in this
order. The first match decides.

1. **Blocked ports** (`block ADDRESS:PORT`): logged and refused. They win over everything below,
   even traffic within the VM.
2. **Traffic within the VM** (loopback, including the VM's own addresses): passes.
3. **Replies on connections made to sb-agent's own servers**: pass. SSH from the host,
   [`sandbox-git`](git-sync.md), dev servers and `podman -p` ports keep working.
4. **Allowed networks** (`allow NETWORK`): pass.
5. **Allowed ports** (`allow ADDRESS:PORT`): pass.
6. **Broadcast and multicast**: dropped without logging, while any network is blocked.
7. **Blocked networks**, from the rules file and from `detect`: logged and refused.
8. **Everything else**, such as the internet: passes.

"Passes" means agent-net lets the packet go on to the rest of the VM's firewall (ufw, if you turn it
on). agent-net only ever blocks.

Don't turn on `nftables.service` in the VM. Its `/etc/nftables.conf` starts with `flush ruleset`,
which removes sb-agent's rules too, as iptables in the VM uses nftables. They stay off until
`sudo agent-net apply` or the next boot, where agent-net's service starts after it. The same goes
for `netfilter-persistent.service` (the iptables-persistent package), which empties the tables
before it loads its own.

What this means in practice:

- An allowed network wins over a blocked network, however small the blocked one is. You can't block
  part of an allowed network, except one port at a time. agent-net warns when this happens.
- An address (and port) is either allowed or blocked. `allow` replaces a `block` of the same thing,
  and the other way round, with a note saying so. Removing the new rule later doesn't bring the old
  one back.
- sb-agent's own connections are checked packet by packet, so a new block also cuts connections
  that are already open.
- A refused connection fails within about a second instead of hanging: "No route to host" over
  IPv4, "Permission denied" over IPv6.

## What it turns off, and why

The rules match only what sb-agent's own programs send. Some things in the VM would send for it,
past the rules, so agent-net turns them off.

- **Services acting for sb-agent.** Services running as other users aren't filtered, and sb-agent can
  ask some of them to connect for it. Its DNS lookups go through systemd-resolved to the VM's DNS
  server, so LAN host names may still resolve; connecting to them is still blocked
  ([dns.md](dns.md#sb-agents-firewall-and-dns)). Printing, mDNS and PackageKit would reach your LAN
  for it: PackageKit lets its desktop session set a proxy at any address, and apt then connects to
  it. So `agent-net install`, and only that, masks `avahi-daemon.socket avahi-daemon.service
  cups-browsed.service cups.path cups.socket cups.service packagekit.service`. Then the desktop's
  Software & Updates can't refresh the package lists (use `sudo apt` as sb-admin). install also
  moves PackageKit's apt hook aside (a dpkg diversion), as it would print an error after every apt
  run. If you turn them back on (`sudo systemctl unmask` and the unit names, then
  `sudo dpkg-divert --rename --remove /etc/apt/apt.conf.d/20packagekit`), or install a proxy or a
  root container daemon,
  sb-agent can reach your LAN through it. The [LLM proxy](llm-proxy.md) isn't one of these: it only
  reaches its providers' APIs. Status warns about them, and verify-vm fails on them, for
  both accounts.
- **Kernel protocols that send for sb-agent.** Two protocols send through sockets of their own,
  which the rules can't match, and any user can load them: rxrpc (for the AFS file system) and smc
  (IBM's Shared Memory Communications). Nothing in the VM uses them, so `agent-net install` and
  `apply` keep their modules from loading, and verify-vm checks that neither can be opened.
- **Network settings.** The polkit rule lets only the sudo group change the VM's network
  settings. So sb-agent and its containers can't add a VPN whose traffic would get around the
  rules. With sudo, status lists any connections it set up for itself. A connection to an internet
  host is still allowed, even when that host leads back into your network: an SSH jump host, a
  Tailscale or other mesh VPN node, a tunnel service. Each needs credentials, so keep them out of
  the VM.

## What it doesn't cover

The table in risks.md lists the firewall's limits, and those of every other protection:
[what protects you, by threat](risks.md#what-protects-you-by-threat).

## Files and logs

| Path in the VM | What it is |
|---|---|
| `/usr/local/bin/agent-net` | The command. |
| `/usr/local/lib/sandbox-vm/netrule.py` | Its address and rule parser. setup.sh uses the same file from the repo's `vm/`. |
| `/etc/sb-agent-net.conf` | The rules. setup.sh writes the first ones; agent-net rewrites it on every change. |
| `/var/lib/sb-agent-net/detected.conf` | The networks `detect` found (at first, the public IPv4 address setup.sh found). |
| `/var/lib/sb-agent-net/last-lookup` | How `detect`'s last public IPv4 lookup went: `found DATE` or `failed DATE`. |
| `/var/lib/sb-agent-net/last-lookup6` | The same for its IPv6 lookup: `found DATE`, `failed DATE` (no answer, though the VM has IPv6; status notes it and verify-vm warns) or `none DATE` (no IPv6). |

`agent-net install` writes the rest, and `apply` and every change put each one back if it's missing
or changed:

| Path in the VM | What it is |
|---|---|
| `/etc/systemd/system/sb-agent-net.service` | Loads the rules at boot (`agent-net apply --boot`). |
| `/etc/systemd/system/sb-agent-net-detect.service`, `.timer` | Runs `agent-net detect` at boot and hourly. |
| `/etc/polkit-1/rules.d/10-sb-agent-network.rules` | Lets only the sudo group change NetworkManager settings, so sb-agent and its containers can't. |
| `/etc/modprobe.d/sb-agent-net.conf` | Stops the rxrpc and smc kernel modules loading ([why](#what-it-turns-off-and-why)). |
| `/etc/systemd/system/sb-llm-proxy.service.d/sb-agent-net.conf` | The blocked networks, for the LLM proxy's service too ([which](llm-proxy.md#what-the-proxy-can-reach)). agent-net writes it each time it loads the rules. |
| `/etc/xdg/autostart/sb-agent-net-popup.desktop` | Shows the login notice to sb-admin. |

The iptables chains are `sb-agent-out` (the first rule in OUTPUT jumps to it), `sb-agent-rules`
and `sb-agent-reject`.

Logs and checks, as sb-admin:

```sh
sudo journalctl -k -g 'sb-agent blocked'        # blocked attempts (rate-limited, about 10 a minute)
journalctl -b -u sb-agent-net.service           # loading the rules at boot
journalctl -u sb-agent-net-detect.service       # detect's runs
systemctl list-timers sb-agent-net-detect.timer # when detect runs next
sudo iptables -n -v -L sb-agent-rules           # the IPv4 rules, with packet counts
sudo ip6tables -n -v -L sb-agent-rules          # the IPv6 rules
```

## Check that it works

To check that the rules are in force, run `sudo -v && verify-vm` as sb-admin. It looks at what's
loaded, for IPv4 and IPv6: that `OUTPUT` sends every packet to agent-net's chain, that the chain
sends each of sb-agent's UIDs to the rules, and that the rules refuse. An emptied chain fails. Then it makes one connection as sb-agent (through sudo, so it needs no
sb-agent password), and one from a rootless container's UID. Both are TCP over IPv4, to port 9 at
one address: the first address in the first blocked IPv4 network that no exception allows, usually
10.0.0.1. Each connection must be refused, and the firewall's own counter of refused packets must go
up. That's what proves the firewall did the refusing: a router with no route to an address answers
the same way. The proof covers only that address. sb-agent's run, below, covers IPv6, UDP and the
other networks, but can't read the counter. If podman can't run, the container's proof is skipped.
`sudo agent-net loaded` is the same check by hand: it prints the counter, or fails.

To test what's blocked, run `verify-vm` as sb-agent. It connects to an address in each blocked network
over IPv4 and IPv6, except `fe80::/10`, and checks that the firewall refuses it quickly. It sends UDP
into one network of each family and to multicast addresses. It also tries a connection as a rootless
container's UID, which must be refused quickly too. sb-agent's own connections fail the check if
the refusal takes 2 seconds or more. For the container's UID, a slow refusal is only a warning,
since a missing host gives the same error there. sb-admin's run settles it with the counter. On a
VM with no IPv6 route, nothing can leave over IPv6, so it skips those.
