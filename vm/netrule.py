#!/usr/bin/env python3
"""Address and rule parsing for sb-agent's firewall (agent-net), shared by the VM and the host.

agent-net (in the VM) and setup.sh (on the host, to build the VM's first rules) both run this as
`python3 -I netrule.py COMMAND ...`. It must run on Python 3.9 (macOS's Xcode python3) as well as
the VM's python3, with the standard library only.

Usage: netrule.py COMMAND ARGS...
  rule allow|block RULE   print RULE as a line of /etc/sb-agent-net.conf. RULE is
                            a network (10.20.0.0/16, fd00::/8) or one address (10.20.1.5, fd00::5):
                              -> allow-network NETWORK / block-network NETWORK (every port and protocol)
                            ADDRESS:PORT[/tcp|/udp], NETWORK:PORT[/tcp|/udp] (10.20.1.5:8443/udp)
                              -> allow ADDRESS PORT PROTOCOL / block ADDRESS PORT PROTOCOL (tcp if left out)
                            [IPV6ADDRESS]:PORT[/tcp|/udp], [IPV6NETWORK]:PORT (IPv6 with a port needs
                            the brackets: [fd00::5]:8443; fd00::5:8443 is refused, as it could be either)
  canonical ADDRESS       print an address or network the way the rules store it: host bits cleared,
                          a single address without its /32 or /128 (192.168.1.23/24 -> 192.168.1.0/24)
  covered ADDRESS NET...  yes if ADDRESS (an address or network) lies within one of the NETs
  overlaps ADDRESS NET... yes if ADDRESS (an address or network) shares any address with one of the NETs
  inside NET ADDRESS...   print each ADDRESS (an address or network) that lies within NET, as given;
                          yes if there's any
  opens ALLOW BLOCKED...  what an allow of ALLOW (an address or network) opens of the BLOCKED networks,
                          each once, as given: "inside BLOCKED" for one that lies within ALLOW, and
                          "part BLOCKED" for one that ALLOW, wider than one address, overlaps without
                          holding it. An IPv4 one counts in its NAT64 form (64:ff9b::/96) too, as
                          agent-net blocks that as well, unless that form is one of the BLOCKED
  is-global ADDRESS       yes if ADDRESS (optionally with /LEN) is a public, globally routable address
  any-global ADDRESS...   yes if any of the ADDRESSes is public, as is-global says
  network-of ADDR/LEN     the network an interface address is on (192.168.1.23/24 -> 192.168.1.0/24)
  v6-48 ADDR[/LEN]        the /48 a global IPv6 address is in (2a01:4f8:1:2::5/64 -> 2a01:4f8:1::/48);
                          no if the address isn't global
  private                 every private network, as NETWORK<TAB>label lines
  conf FILE               check a rules file (/etc/sb-agent-net.conf syntax) and print each rule as
                          KIND<TAB>ADDRESS<TAB>PORT<TAB>PROTOCOL<TAB>LABEL (PORT and PROTOCOL are "-"
                          for networks); used by agent-net
Exit status: 0 = done, or yes; 1 = no; 2 = invalid input or usage (with a message on stderr).
network-of, v6-48, is-global and any-global ignore an IPv6 %zone (fe80::1%en0), as ifconfig shows
them; the others refuse one, as the firewall can't use it.
"""

import ipaddress
import re
import sys

# NAT64's well-known prefix: agent-net blocks each IPv4 network in this form too (nat64_form)
NAT64 = ipaddress.ip_network("64:ff9b::/96")

# Every private, link-local and carrier-grade NAT (e.g. Tailscale) network, IPv4 and IPv6, with the
# label the rules file shows for it. Labels must not contain "#", which starts a comment there.
# 64:ff9b::/96 (NAT64) carries IPv4 addresses inside IPv6, so on an IPv6-only network a gateway could
# pass 64:ff9b::192.168.1.1 to your LAN. Only the private ranges in it are listed: the rest of it
# carries all of the internet's IPv4 traffic there, which sb-agent needs. Python calls these global.
# agent-net's FAILSAFE_NETWORKS, verify-vm's PRIVATE_NETWORKS and sb-llm-proxy.service's
# IPAddressDeny copy this list (tests/test_netrule.py keeps them the same).
PRIVATE = [
    ("10.0.0.0/8", "private network"),
    ("172.16.0.0/12", "private network"),
    ("192.168.0.0/16", "private network (most home and office routers)"),
    ("169.254.0.0/16", "link-local (devices without a DHCP address)"),
    ("100.64.0.0/10", "carrier-grade NAT and VPNs such as Tailscale"),
    ("192.0.0.0/24", "reserved for special uses"),
    ("198.18.0.0/15", "benchmarking, and some corporate networks"),
    ("fc00::/7", "private IPv6 networks"),
    ("fe80::/10", "IPv6 link-local (the host and other VMs on this network)"),
    ("fec0::/10", "old IPv6 site-local networks"),
    ("64:ff9b:1::/48", "local NAT64"),
    ("64:ff9b::a00:0/104", "10.0.0.0/8 through NAT64"),
    ("64:ff9b::ac10:0/108", "172.16.0.0/12 through NAT64"),
    ("64:ff9b::c0a8:0/112", "192.168.0.0/16 through NAT64"),
    ("64:ff9b::a9fe:0/112", "169.254.0.0/16 through NAT64"),
    ("64:ff9b::6440:0/106", "100.64.0.0/10 through NAT64"),
    ("64:ff9b::c000:0/120", "192.0.0.0/24 through NAT64"),
    ("64:ff9b::c612:0/111", "198.18.0.0/15 through NAT64"),
]

NETWORK_KINDS = ("block-network", "allow-network")
PORT_KINDS = ("allow", "block")

# What an address or network may look like before ipaddress parses it: IPv4/IPv6 characters, then
# an optional decimal prefix length. Rejects netmask forms (/255.0.0.0) and anything that could add
# options to an iptables command line. \Z, not $: $ also matches before a final newline.
ADDRESS_RE = re.compile(r"^[0-9A-Fa-f.:]+(/[0-9]{1,3})?\Z")

EXAMPLES = "a network (10.20.0.0/16, 10.20.1.5) or ADDRESS:PORT (10.20.1.5:8443, [fd00::5]:8443/udp)"


class BadInput(Exception):
    """Invalid input; the message says what's wrong and what to do, in plain English."""


def parse_network(text):
    """Parse an IPv4/IPv6 address or network (host bits allowed) into an ip_network.

    Raises BadInput with a helpful message if it isn't one.
    """
    if "%" in text:
        address = text.split("%", 1)[0]
        raise BadInput("'%s' has an IPv6 %%zone, which the firewall can't use: leave it out (%s)"
                       % (text, address))
    if text.isdigit():
        raise BadInput("'%s' looks like a port on its own: write ADDRESS:PORT, e.g. 10.20.1.5:%s"
                       % (text, text))
    if text.lower() in ("tcp", "udp"):
        raise BadInput("'%s' looks like a protocol on its own: add it to the port, e.g. 10.20.1.5:53/%s"
                       % (text, text.lower()))
    if re.search(r"[g-zG-Z]", text):
        raise BadInput("'%s' isn't an IP address: host names aren't supported, use the address "
                       "(e.g. from: getent ahosts NAME)" % text)
    if not ADDRESS_RE.match(text):
        raise BadInput("'%s' isn't an IPv4 or IPv6 address or network" % text)
    try:
        net = ipaddress.ip_network(text, strict=False)
    except ValueError:
        if "/" in text:
            raise BadInput("'%s' isn't an IPv4 or IPv6 network (the number after / must be 0-32 for "
                           "IPv4, 0-128 for IPv6)" % text)
        raise BadInput("'%s' isn't an IPv4 or IPv6 address or network" % text)
    return net


def canonical_text(net):
    """The rules' form of a network: host bits cleared, a single address without /32 or /128."""
    if net.prefixlen == net.max_prefixlen:
        return str(net.network_address)
    return str(net)


def canonical(text):
    return canonical_text(parse_network(text.strip()))


def parse_port(text, rule):
    # \Z, not $, so "80\n" isn't a port (the newline would end up in the rules line)
    if not re.match(r"^[1-9][0-9]{0,4}\Z", text) or int(text) > 65535:
        if not text:
            raise BadInput("'%s' has no port after the ':'" % rule)
        hint = " (port ranges aren't supported: add each port)" if "-" in text else ""
        raise BadInput("the port must be a number from 1 to 65535, got '%s' in '%s'%s"
                       % (text, rule, hint))
    return text


def parse_protocol(text, rule):
    proto = text.lower()
    if proto not in ("tcp", "udp"):
        raise BadInput("the protocol must be tcp or udp, got '%s' in '%s' (a network on its own, "
                       "without a port, covers every protocol)" % (text, rule))
    return proto


def protocol_without_port(rule):
    """The error for ADDRESS/udp, where the port is missing."""
    proto = rule.rsplit("/", 1)[1].lower()
    return BadInput("'%s' has a protocol but no port: write ADDRESS:PORT/%s, e.g. 10.20.1.5:53/%s "
                    "or [fd00::5]:53/%s (an address or network on its own covers every port and "
                    "protocol)" % (rule, proto, proto, proto))


def is_network(text):
    """True if TEXT is an address or network parse_network accepts."""
    try:
        parse_network(text)
    except BadInput:
        return False
    return True


def parse_rule(text):
    """Parse RULE into (address, port, protocol); port and protocol are None for a network."""
    rule = text.strip()
    if not rule:
        raise BadInput("the rule is empty: give " + EXAMPLES)
    port_part = None
    if rule.startswith("["):
        # [ADDRESS]:PORT, [NETWORK]:PORT, or just [ADDRESS]
        close = rule.find("]")
        if close < 0:
            raise BadInput("'%s' has no closing ']': write [IPV6ADDRESS]:PORT, e.g. [fd00::5]:8443"
                           % rule)
        address, rest = rule[1:close], rule[close + 1:]
        if rest:
            if not rest.startswith(":"):
                raise BadInput("'%s': expected :PORT after the ']', e.g. [fd00::5]:8443" % rule)
            port_part = rest[1:]
    elif rule.count(":") >= 2:
        # Unbracketed IPv6: the whole thing is the address. fd00::5:8443 is a valid address too,
        # so a port can only be told apart with brackets.
        after_slash = rule.split("/", 1)[1] if "/" in rule else ""
        has_protocol = re.search(r"/(tcp|udp)\Z", rule, re.IGNORECASE)
        if has_protocol or ":" in after_slash:
            head, _, tail = rule.rpartition(":")
            if has_protocol and not is_network(head):
                # fd00::5/udp: the part before the last ':' isn't an address, so there's no port
                raise protocol_without_port(rule)
            raise BadInput("IPv6 with a port needs brackets around the address: [%s]:%s" % (head, tail))
        head, _, tail = rule.rpartition(":")
        if ("/" not in rule and re.match(r"^[1-9][0-9]{0,4}\Z", tail) and int(tail) <= 65535
                and is_network(head)):
            # fd00::5:8443: port 8443 on fd00::5, or the address fd00::5:8443 (every port)? Taking
            # it as the address would open the wrong one and leave the port blocked (or, for block
            # and remove, leave the port open), so it's refused. fd00::5 and 2001:db8::1 aren't
            # ambiguous: what's before their last ':' isn't an address.
            raise BadInput("'%s' could mean port %s on %s or the single address %s: write [%s]:%s for "
                           "the port, or [%s] (or %s/128) for the address, every port and protocol"
                           % (rule, tail, head, rule, head, tail, rule, rule))
        address = rule
    elif ":" in rule:
        # IPv4 (address or network) with a port
        address, port_part = rule.split(":", 1)
    else:
        if re.search(r"/(tcp|udp)\Z", rule, re.IGNORECASE):
            raise protocol_without_port(rule)
        address = rule
    if port_part is None:
        return canonical_text(parse_network(address)), None, None
    port, proto = port_part, "tcp"
    if "/" in port_part:
        port, proto = port_part.split("/", 1)
        proto = parse_protocol(proto, rule)
    port = parse_port(port, rule)
    return canonical_text(parse_network(address)), port, proto


def check_allow(kind, address):
    """An allow can't cover every address: it would open every blocked network to sb-agent."""
    network = parse_network(address)
    if kind.startswith("allow") and network.prefixlen == 0:
        raise BadInput("an allow of %s would let sb-agent reach every address over IPv%d, every "
                       "blocked network included: allow only the networks it needs"
                       % (address, network.version))


def conf_line(action, text):
    """The rules-file line for `rule allow|block RULE`."""
    address, port, proto = parse_rule(text)
    check_allow(action, address)
    if port is None:
        return "%s-network %s" % (action, address)
    return "%s %s %s %s" % (action, address, port, proto)


def parse_interface(text):
    """Parse an interface address (ADDR or ADDR/LEN), ignoring any IPv6 %zone."""
    text = text.strip()
    if "%" in text:
        # fe80::1%en0/64 -> fe80::1/64
        address, _, rest = text.partition("%")
        text = address + ("/" + rest.split("/", 1)[1] if "/" in rest else "")
    if not ADDRESS_RE.match(text):
        raise BadInput("'%s' isn't an IPv4 or IPv6 address" % text)
    try:
        return ipaddress.ip_interface(text)
    except ValueError:
        raise BadInput("'%s' isn't an IPv4 or IPv6 address (with an optional /LEN)" % text)


def is_global(address):
    """True for a public, globally routable unicast address.

    ipaddress's is_global alone also says yes to multicast (and its rules changed between Python
    versions), so the special ranges are checked too.
    """
    return (address.is_global
            and not address.is_private
            and not address.is_multicast
            and not address.is_unspecified
            and not address.is_reserved
            and not address.is_loopback
            and not address.is_link_local
            and not (address.version == 6 and address.ipv4_mapped is not None))


def clean_label(words):
    """A label as the rules file keeps it: words joined by single spaces, printable only."""
    label = " ".join(words)
    return "".join(ch for ch in label if ch.isprintable())


def parse_conf(path):
    """Check a rules file. Returns the rules as (kind, address, port, proto, label) tuples, port
    and proto "-" for networks; raises BadInput listing every line it can't understand."""
    try:
        with open(path, encoding="utf-8", errors="replace") as conf:
            # Lines end at \n, \r\n or \r only, as editors see them: splitlines() would also end
            # one at characters a label may hold, such as U+2028, turning the rest of the label
            # into a rule
            lines = conf.read().replace("\r\n", "\n").replace("\r", "\n").split("\n")
    except OSError as error:
        raise BadInput("can't read %s: %s" % (path, error.strerror or error))
    rules, problems = [], []
    for number, line in enumerate(lines, 1):
        # A comment may also end a line
        fields = line.split("#", 1)[0].split()
        if not fields:
            continue
        kind = fields[0]
        where = "%s line %d" % (path, number)
        try:
            if kind in NETWORK_KINDS:
                if len(fields) < 2:
                    raise BadInput("expected '%s NETWORK [label]'" % kind)
                address = canonical(fields[1])
                check_allow(kind, address)
                rules.append((kind, address, "-", "-", clean_label(fields[2:])))
            elif kind in PORT_KINDS:
                if len(fields) < 4:
                    raise BadInput("expected '%s ADDRESS PORT tcp|udp [label]'" % kind)
                address = canonical(fields[1])
                check_allow(kind, address)
                port = parse_port(fields[2], " ".join(fields[1:4]))
                proto = parse_protocol(fields[3], " ".join(fields[1:4]))
                rules.append((kind, address, port, proto, clean_label(fields[4:])))
            else:
                raise BadInput("unknown rule '%s' (expected block-network, allow-network, allow or "
                               "block)" % kind)
        except BadInput as error:
            problems.append("%s: %s" % (where, error))
    if problems:
        raise BadInput("\n".join(problems))
    return rules


def usage():
    # The module docstring, from "Usage:" on
    text = __doc__ or ""
    return text[text.index("Usage:"):].rstrip()


class UsageError(Exception):
    """The command line itself is wrong (unknown command, wrong number of arguments)."""


def need(args, count, form):
    if len(args) != count:
        raise UsageError("usage: netrule.py " + form)


def main(argv):
    if not argv:
        print(usage(), file=sys.stderr)
        return 2
    if argv[0] in ("-h", "--help", "help"):
        print(usage())
        return 0
    command, args = argv[0], argv[1:]
    if command == "rule":
        need(args, 2, "rule allow|block RULE")
        if args[0] not in ("allow", "block"):
            raise UsageError("usage: netrule.py rule allow|block RULE (got '%s')" % args[0])
        print(conf_line(args[0], args[1]))
    elif command == "canonical":
        need(args, 1, "canonical ADDRESS")
        print(canonical(args[0]))
    elif command in ("covered", "overlaps"):
        if len(args) < 1:
            raise UsageError("usage: netrule.py %s ADDRESS NETWORK..." % command)
        address = parse_network(args[0].strip())
        networks = [parse_network(n.strip()) for n in args[1:]]
        if command == "covered":
            found = any(address.version == n.version and address.subnet_of(n) for n in networks)
        else:
            found = any(address.version == n.version and address.overlaps(n) for n in networks)
        return 0 if found else 1
    elif command == "inside":
        if len(args) < 1:
            raise UsageError("usage: netrule.py inside NETWORK ADDRESS...")
        network = parse_network(args[0].strip())
        found = False
        for text in args[1:]:
            address = parse_network(text.strip())
            if address.version == network.version and address.subnet_of(network):
                print(text.strip())
                found = True
        return 0 if found else 1
    elif command == "opens":
        if len(args) < 1:
            raise UsageError("usage: netrule.py opens ALLOW BLOCKED...")
        allow = parse_network(args[0].strip())
        texts = list(dict.fromkeys(t.strip() for t in args[1:]))
        listed = {parse_network(t) for t in texts}
        for text in texts:
            blocked = parse_network(text)
            forms = [blocked]
            nat64 = None
            if blocked.version == 4:
                nat64 = ipaddress.ip_network((int(NAT64.network_address) | int(blocked.network_address),
                                              96 + blocked.prefixlen))
            # Its NAT64 form counts, unless that's a BLOCKED network of its own, named for itself
            if nat64 is not None and nat64 not in listed:
                forms.append(nat64)
            forms = [f for f in forms if f.version == allow.version]
            if any(f.subnet_of(allow) for f in forms):
                print("inside", text)
            elif allow.num_addresses > 1 and any(f.overlaps(allow) for f in forms):
                print("part", text)
        return 0
    elif command == "is-global":
        need(args, 1, "is-global ADDRESS")
        return 0 if is_global(parse_interface(args[0]).ip) else 1
    elif command == "any-global":
        if not args:
            raise UsageError("usage: netrule.py any-global ADDRESS...")
        addresses = [parse_interface(a).ip for a in args]
        return 0 if any(is_global(a) for a in addresses) else 1
    elif command == "network-of":
        need(args, 1, "network-of ADDRESS/LEN")
        print(canonical_text(parse_interface(args[0]).network))
    elif command == "v6-48":
        need(args, 1, "v6-48 ADDRESS[/LEN]")
        address = parse_interface(args[0]).ip
        if address.version != 6:
            raise BadInput("'%s' isn't an IPv6 address" % args[0])
        if not is_global(address):
            return 1
        print(ipaddress.ip_network("%s/48" % address, strict=False))
    elif command == "private":
        need(args, 0, "private")
        for network, label in PRIVATE:
            print("%s\t%s" % (network, label))
    elif command == "conf":
        need(args, 1, "conf FILE")
        for rule in parse_conf(args[0]):
            print("\t".join(rule))
    else:
        raise UsageError("unknown command '%s'\n%s" % (command, usage()))
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main(sys.argv[1:]))
    except (BadInput, UsageError) as problem:
        print("Error: %s" % problem, file=sys.stderr)
        sys.exit(2)
