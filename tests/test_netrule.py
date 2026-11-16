"""Tests for vm/netrule.py, through its command line (as agent-net and setup.sh run it).

Run: tests/check.sh, or python3 -I -B -m unittest discover -s tests
"""

import ipaddress, os, re, subprocess, sys, tempfile, unittest

REPO = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..")
NETRULE = os.path.join(REPO, "vm", "netrule.py")
YES, NO, INVALID = 0, 1, 2


def netrule(*args):
    run = subprocess.run([sys.executable, "-I", NETRULE] + list(args),
                         stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)
    return run.returncode, run.stdout.rstrip("\n")


class NetruleTest(unittest.TestCase):
    def check(self, cases):
        for args, status, out in cases:
            with self.subTest(args=args):
                self.assertEqual(netrule(*args), (status, out))

    def test_rule(self):
        self.check([
            (("rule", "allow", "10.20.0.0/16"), YES, "allow-network 10.20.0.0/16"),
            (("rule", "allow", "10.20.1.5"), YES, "allow-network 10.20.1.5"),
            (("rule", "allow", "10.20.1.5:8443"), YES, "allow 10.20.1.5 8443 tcp"),
            (("rule", "block", "10.20.1.5:53/udp"), YES, "block 10.20.1.5 53 udp"),
            (("rule", "allow", "[fd00::5]:8443"), YES, "allow fd00::5 8443 tcp"),
            (("rule", "allow", "fd00::5:8443"), INVALID, ""),   # port, or part of the address?
            (("rule", "allow", "10.20.1.5:99999"), INVALID, ""),
            (("rule", "allow", "not-an-address"), INVALID, ""),
            # An allow of everything would open every blocked network; blocking everything is fine
            (("rule", "allow", "0.0.0.0/0"), INVALID, ""),
            (("rule", "allow", "::/0"), INVALID, ""),
            (("rule", "allow", "0.0.0.0/0:443"), INVALID, ""),
            (("rule", "allow", "[::/0]:443"), INVALID, ""),
            (("rule", "allow", "0.0.0.0/1"), YES, "allow-network 0.0.0.0/1"),
            (("rule", "block", "0.0.0.0/0"), YES, "block-network 0.0.0.0/0"),
        ])

    def test_addresses(self):
        self.check([
            (("canonical", "192.168.1.23/24"), YES, "192.168.1.0/24"),
            (("canonical", "10.0.0.5/32"), YES, "10.0.0.5"),
            (("canonical", "fe80::1%en0"), INVALID, ""),
            (("network-of", "192.168.1.23/24"), YES, "192.168.1.0/24"),
            (("network-of", "fe80::1%en0/64"), YES, "fe80::/64"),
            (("v6-48", "2a01:4f8:1:2::5/64"), YES, "2a01:4f8:1::/48"),
            (("v6-48", "fd00::1"), NO, ""),
        ])

    def test_membership(self):
        self.check([
            (("covered", "10.0.0.5", "10.0.0.0/8"), YES, ""),
            (("covered", "11.0.0.5", "10.0.0.0/8"), NO, ""),
            (("overlaps", "10.0.0.0/7", "11.0.0.0/8"), YES, ""),
            (("inside", "10.0.0.0/8", "10.1.2.3", "192.168.0.1"), YES, "10.1.2.3"),
            (("is-global", "8.8.8.8"), YES, ""),
            (("is-global", "192.168.1.1"), NO, ""),
            (("any-global", "10.0.0.1", "1.1.1.1"), YES, ""),
        ])

    def test_opens(self):
        # What an allow opens: blocked networks inside it, each once, and part of one it overlaps
        self.check([
            (("opens", "192.168.0.0/16", "192.168.0.0/16", "10.0.0.0/8", "192.168.1.1", "192.168.1.1"), YES,
             "inside 192.168.0.0/16\ninside 192.168.1.1"),
            (("opens", "192.168.1.0/24", "192.168.0.0/16"), YES, "part 192.168.0.0/16"),
            (("opens", "10.0.0.0/7", "11.0.0.0/8", "10.0.0.0/8", "10.1.0.0/16"), YES,
             "inside 11.0.0.0/8\ninside 10.0.0.0/8\ninside 10.1.0.0/16"),
            # One address names one device, so it opens part of nothing
            (("opens", "192.168.1.1", "192.168.0.0/16"), YES, ""),
            # An IPv4 block counts in its NAT64 form too, as agent-net blocks that
            (("opens", "64:ff9b::/96", "192.168.0.0/16", "fc00::/7"), YES, "inside 192.168.0.0/16"),
            (("opens", "64:ff9b::cb00:7107", "203.0.113.7"), YES, "inside 203.0.113.7"),
            (("opens", "64:ff9b::c0a8:100/120", "192.168.0.0/16"), YES, "part 192.168.0.0/16"),
            # A NAT64 form that's blocked on its own line is named for itself, not twice
            (("opens", "64:ff9b::/96", "10.0.0.0/8", "64:ff9b::a00:0/104", "203.0.113.7"), YES,
             "inside 64:ff9b::a00:0/104\ninside 203.0.113.7"),
        ])

    def test_private_networks_cover_the_lan_ranges(self):
        status, out = netrule("private")
        self.assertEqual(status, YES)
        networks = [line.split("\t")[0] for line in out.split("\n")]
        for net in ("10.0.0.0/8", "172.16.0.0/12", "192.168.0.0/16"):
            self.assertIn(net, networks)

    def private_networks(self):
        return [line.split("\t")[0] for line in netrule("private")[1].split("\n")]

    def test_private_networks_cover_the_special_ranges(self):
        networks = self.private_networks()
        for net in ("192.0.0.0/24", "198.18.0.0/15", "fec0::/10", "64:ff9b:1::/48"):
            self.assertIn(net, networks)

    def private_ipv4(self):
        return [ipaddress.ip_network(net) for net in self.private_networks() if ":" not in net]

    def nat64(self, ipv4):
        return str(ipaddress.ip_address("64:ff9b::") + int(ipv4))

    def test_private_ipv4_is_blocked_through_nat64(self):
        # Worked out from the list, so a network added to it can't miss its NAT64 entry
        networks = self.private_networks()
        for v4 in self.private_ipv4():
            for address in (self.nat64(v4.network_address), self.nat64(v4.broadcast_address)):
                with self.subTest(address=address):
                    self.assertEqual(netrule("covered", address, *networks)[0], YES)

    def test_public_ipv4_stays_open_through_nat64(self):
        # On an IPv6-only network, this range carries all of the internet's IPv4 traffic
        networks = self.private_networks()
        # The addresses either side of each private network too: an entry mustn't reach past it
        beside = [self.nat64(address) for v4 in self.private_ipv4()
                  for address in (v4.network_address - 1, v4.broadcast_address + 1)]
        for address in ["64:ff9b::808:808", "64:ff9b::101:101", "64:ff9b::9:0"] + beside:
            with self.subTest(address=address):
                self.assertEqual(netrule("covered", address, *networks)[0], NO)

    def test_every_copy_of_the_private_networks_matches(self):
        # agent-net's fallback list and verify-vm's can't ask netrule.py: one is for when it fails
        for name, file in (("FAILSAFE_NETWORKS", "agent-net"), ("PRIVATE_NETWORKS", "verify-vm.sh")):
            with self.subTest(file=file):
                with open(os.path.join(REPO, "vm", file)) as f:
                    found = re.search(r"^%s=\((.*?)\)" % name, f.read(), re.M | re.S)
                self.assertIsNotNone(found)
                self.assertEqual(sorted(found.group(1).split()), sorted(self.private_networks()))
        # The LLM proxy's service blocks them for the proxy's own connections, then multicast and
        # broadcast
        with open(os.path.join(REPO, "vm", "sb-llm-proxy.service")) as f:
            denied = " ".join(re.findall(r"^IPAddressDeny=(.*)$", f.read(), re.M)).split()
        self.assertEqual(denied[-2:], ["multicast", "255.255.255.255"])
        self.assertEqual(sorted(denied[:-2]), sorted(self.private_networks()))

    def test_conf(self):
        with tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as f:
            f.write("# comment\nblock-network 10.0.0.0/8 private\nallow 10.1.2.3 8443 tcp\n")
        try:
            status, out = netrule("conf", f.name)
            self.assertEqual(status, YES)
            self.assertEqual(out.split("\n")[1].split("\t")[:4], ["allow", "10.1.2.3", "8443", "tcp"])
            with open(f.name, "a") as g:
                g.write("allow nonsense\n")
            self.assertEqual(netrule("conf", f.name)[0], INVALID)
        finally:
            os.unlink(f.name)

    def test_a_rules_file_cant_allow_everything(self):
        for line in ("allow-network 0.0.0.0/0", "allow-network ::/0", "allow 0.0.0.0/0 443 tcp"):
            with self.subTest(line), tempfile.NamedTemporaryFile("w", suffix=".conf", delete=False) as f:
                f.write("block-network 10.0.0.0/8 private\n%s\n" % line)
            try:
                status, out = netrule("conf", f.name)
                self.assertEqual(status, INVALID)
            finally:
                os.unlink(f.name)

    def test_unknown_command(self):
        self.assertEqual(netrule("bogus")[0], INVALID)


if __name__ == "__main__":
    unittest.main()
