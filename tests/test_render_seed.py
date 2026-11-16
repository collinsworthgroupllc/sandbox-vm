#!/usr/bin/env python3
"""Tests host/common/render-seed.py's key check: only public keys go into the VM, so a private key saved as
.pub by mistake never gets there, and neither does it show up in an error message."""

import importlib.util, os, re, sys, tempfile, unittest

sys.dont_write_bytecode = True
PATH = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host", "common", "render-seed.py")
SPEC = importlib.util.spec_from_file_location("render_seed", PATH)
render_seed = importlib.util.module_from_spec(SPEC)
SPEC.loader.exec_module(render_seed)

ED25519 = "ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIMadeUpForThisTestOnly"
RSA = "ssh-rsa AAAAB3NzaC1yc2EAAAADAQABMadeUpForThisTestOnly"
SECRET = "b3BlbnNzaC1rZXktdjEAAAAAMadeUp"
PRIVATE = "-----BEGIN OPENSSH PRIVATE KEY-----\n%s\n-----END OPENSSH PRIVATE KEY-----\n" % SECRET


class KeyCheckTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dir = temp.name
        self.count = 0

    def key_file(self, text):
        self.count += 1
        path = os.path.join(self.dir, "key%d.pub" % self.count)
        with open(path, "w") as f:
            f.write(text)
        return path

    def refused(self, *texts):
        with self.assertRaises(render_seed.SeedError) as caught:
            render_seed.authorized_keys([self.key_file(text) for text in texts])
        return str(caught.exception)

    def test_public_keys_are_taken(self):
        keys, count = render_seed.authorized_keys([self.key_file(ED25519 + " me@host\n")])
        self.assertEqual((keys, count), (ED25519 + "\n", 1))

    def test_every_key_type_is_taken(self):
        for kind in ("ssh-ed25519", "ssh-rsa", "ecdsa-sha2-nistp256", "ecdsa-sha2-nistp384",
                     "ecdsa-sha2-nistp521", "sk-ssh-ed25519@openssh.com",
                     "sk-ecdsa-sha2-nistp256@openssh.com"):
            with self.subTest(kind):
                self.assertEqual(render_seed.authorized_keys([self.key_file(kind + " AAAA\n")])[1], 1)
                self.assertEqual(render_seed.check_key(self.key_file(kind + " AAAA\n")), 0)

    def test_a_dsa_key_is_skipped(self):
        # OpenSSH 10.0 removed DSA, so the VM's sshd can't use it, and a host with only id_dsa.pub
        # must get the sandbox key
        self.assertEqual(render_seed.check_key(self.key_file("ssh-dss AAAA me@host\n")), 8)
        # With another key, the file can go in, without its DSA line
        self.assertEqual(render_seed.check_key(self.key_file(ED25519 + "\nssh-dss AAAA\n")), 9)
        keys, count = render_seed.authorized_keys([self.key_file(ED25519 + "\nssh-dss AAAA me@host\n")])
        self.assertEqual((keys, count), (" ".join(ED25519.split()[:2]) + "\n", 1))
        self.assertEqual(render_seed.check_key(self.key_file("ssh-dss AAAA\nnot a key\n")), 4)
        self.refused("ssh-dss AAAA\n")

    def test_a_private_key_is_refused(self):
        self.assertIn("isn't an OpenSSH public key", self.refused(PRIVATE))

    def test_a_private_key_after_a_public_one_is_refused(self):
        self.refused(ED25519 + "\n" + PRIVATE)

    def test_a_private_key_in_a_second_file_is_refused(self):
        self.refused(ED25519 + "\n", PRIVATE)

    def test_the_error_never_shows_the_key(self):
        self.assertNotIn(SECRET, self.refused(PRIVATE))

    def test_other_text_is_refused(self):
        for text in ("not a key\n", "ssh-ed25519\n", "ssh-ed25519 not*base64\n", "ssh-unknown AAAA\n",
                     'command="/bin/evil" ' + ED25519 + "\n"):
            with self.subTest(text):
                self.refused(text)

    def test_a_file_with_no_key_is_refused(self):
        self.assertIn("no public key", self.refused(""))
        self.assertIn("no public key", self.refused("# only a comment\n\n"))

    def test_comments_and_blank_lines_are_skipped(self):
        keys, count = render_seed.authorized_keys([self.key_file("# mine\n\n  %s  \n" % ED25519)])
        self.assertEqual((keys, count), (ED25519 + "\n", 1))

    def test_a_key_is_taken_once_whatever_its_comment(self):
        paths = [self.key_file(ED25519 + " laptop\n"), self.key_file(ED25519 + " desktop\n" + RSA + "\n")]
        keys, count = render_seed.authorized_keys(paths)
        self.assertEqual(count, 2)
        self.assertEqual(keys, ED25519 + "\n" + RSA + "\n")

    def test_a_missing_file_is_a_clear_error(self):
        with self.assertRaises(render_seed.SeedError) as caught:
            render_seed.authorized_keys([os.path.join(self.dir, "none.pub")])
        self.assertIn("can't read", str(caught.exception))

    def test_a_file_that_isnt_text_is_a_clear_error(self):
        path = os.path.join(self.dir, "binary.pub")
        with open(path, "wb") as f:
            f.write(b"\xff\xfe\x00")
        with self.assertRaises(render_seed.SeedError) as caught:
            render_seed.authorized_keys([path])
        self.assertIn("isn't UTF-8", str(caught.exception))


class DnsCheckTest(unittest.TestCase):
    # setup.sh's set_dns runs --check-dns, so a bad --dns stops it before you confirm
    def test_addresses_are_taken(self):
        for server in ("1.1.1.1", "192.168.64.1:5300", "2606:4700:4700::1111", "[fd00::5]:53",
                       "[::1]:65535"):
            with self.subTest(server):
                self.assertEqual(render_seed.main(["--check-dns", server]), 0)

    def test_other_text_is_refused(self):
        for server in ("1.1.1", "999.1.1.1", "1.1.1.1:0", "1.1.1.1:65536", "[::1]:0", "[1.1.1.1]:53",
                       "::1]:53", "fe80::1%eth0", "one.one.one.one", "", "-h"):
            with self.subTest(server):
                self.assertEqual(render_seed.main(["--check-dns", server]), 4)


class SettingsTest(unittest.TestCase):
    """The tool sets are the ones the settings file's TOOL_SETS names (host/common.sh's list)."""

    BASE = {"VM_NAME": "test", "HOSTNAME": "test", "INSTANCE_ID": "test-1", "GUEST_ARCH": "x86_64",
            "HOST_PLATFORM": "linux", "UBUNTU_RELEASE": "26.04", "SOURCE_ID": "xubuntu-desktop",
            "SWITCH_TO_XUBUNTU": "false", "TIMEZONE": "Etc/UTC", "CPUS": "2", "MEMORY_MIB": "4096",
            "DISK_GIB": "80", "NETWORK_MODE": "nat", "CLIPBOARD": "true", "SOUND": "true",
            "GPU_ACCEL": "true", "DNS": ""}

    def setUp(self):
        self.tmp = tempfile.TemporaryDirectory()
        self.addCleanup(self.tmp.cleanup)

    def read(self, *lines):
        path = os.path.join(self.tmp.name, "settings")
        with open(path, "w") as f:
            f.write("".join("%s=%s\n" % item for item in self.BASE.items()))
            f.write("".join(line + "\n" for line in lines))
        return render_seed.read_settings(path)

    def refused(self, text, *lines):
        with self.assertRaises(render_seed.SeedError) as caught:
            self.read(*lines)
        self.assertIn(text, str(caught.exception))

    def test_the_names_come_from_the_settings_file(self):
        single, _ = self.read("TOOL_SETS=ONE TWO", "ONE=true", "TWO=false")
        self.assertEqual(render_seed.tool_sets(single), ["ONE", "TWO"])
        self.assertEqual((single["ONE"], single["TWO"]), ("true", "false"))

    def test_no_tool_sets(self):
        single, _ = self.read("TOOL_SETS=")
        self.assertEqual(render_seed.tool_sets(single), [])

    def test_a_tool_set_it_doesnt_name_is_unknown(self):
        self.refused("unknown setting 'TWO'", "TOOL_SETS=ONE", "ONE=true", "TWO=false")

    def test_each_tool_set_it_names_needs_a_value(self):
        self.refused("is missing TWO", "TOOL_SETS=ONE TWO", "ONE=true")
        self.refused("isn't a valid value", "TOOL_SETS=ONE", "ONE=yes")

    def test_the_names_must_be_settings_of_their_own(self):
        self.refused("is missing TOOL_SETS")
        self.refused("unknown setting 'ONE'", "ONE=true")
        self.refused("names ONE twice", "TOOL_SETS=ONE ONE", "ONE=true")
        self.refused("names DNS, which is another setting", "TOOL_SETS=DNS")
        self.refused("names TOOL_SETS, which is another setting", "TOOL_SETS=TOOL_SETS")
        self.refused("TOOL_SETS is set twice", "TOOL_SETS=ONE", "TOOL_SETS=ONE", "ONE=true")
        self.refused("isn't a valid value", "TOOL_SETS=one")

    def test_the_vms_template_gets_each_one(self):
        vm_dir = self.tmp.name
        with open(os.path.join(vm_dir, "dev-tools.conf"), "w") as f:
            f.write("# a comment\nONE=false\nTWO=false\n")
        single, _ = self.read("TOOL_SETS=ONE TWO", "ONE=true", "TWO=false")
        self.assertEqual(render_seed.dev_tools_conf(vm_dir, single), "# a comment\nONE=true\nTWO=false\n")
        single, _ = self.read("TOOL_SETS=ONE THREE", "ONE=true", "THREE=false")
        with self.assertRaises(render_seed.SeedError) as caught:
            render_seed.dev_tools_conf(vm_dir, single)
        self.assertIn("has no THREE= line", str(caught.exception))


class MetaDataTest(unittest.TestCase):
    """A VM named like a number or a yes/no stays a name in meta-data, which cloud-init reads as YAML."""

    def test_the_values_are_quoted(self):
        text = render_seed.meta_data({"INSTANCE_ID": "i-1", "HOSTNAME": "2026"})
        self.assertEqual(text, 'instance-id: "i-1"\nlocal-hostname: "2026"\n')

    def test_yaml_reads_them_as_text(self):
        try:
            import yaml
        except ImportError:
            self.skipTest("PyYAML isn't installed")
        for name in ("2026", "yes", "on", "true", "007", "null"):
            data = yaml.safe_load(render_seed.meta_data({"INSTANCE_ID": "i-1", "HOSTNAME": name}))
            self.assertEqual(data["local-hostname"], name)


class VmConfTest(unittest.TestCase):
    def test_verify_vm_reads_the_names_written(self):
        # A size written under one name and read under another would silently switch its check off
        keys = ("CPUS", "MEMORY_MIB", "DISK_GIB", "GUEST_ARCH", "HOST_PLATFORM", "NETWORK_MODE", "CLIPBOARD",
                "SOUND", "GPU_ACCEL", "DNS", "VM_NAME", "UBUNTU_RELEASE")
        written = render_seed.vm_conf({key: "1" for key in keys})
        names = [line.split("=")[0] for line in written.splitlines() if "=" in line and not line.startswith("#")]
        verify = os.path.join(os.path.dirname(PATH), "..", "..", "vm", "verify-vm.sh")
        with open(verify) as f:
            text = f.read()
        reads = re.search(r'read_conf "\$VM_CONF"(.*?); then', text, re.S).group(1).replace("\\\n", " ").split()
        self.assertEqual(sorted(reads), sorted(n for n in names if n != "DNS"))


if __name__ == "__main__":
    unittest.main()
