#!/usr/bin/env python3
"""Tests host/mac/render-plist.py, which writes a Mac VM's config.plist. It's plain Python, so it runs
on any host, and the one call to it, in host/mac/create.sh, is checked by reading it."""

import os, plistlib, re, subprocess, sys, tempfile, unittest

HOST = os.path.join(os.path.dirname(os.path.abspath(__file__)), "..", "host")
SCRIPT = os.path.join(HOST, "mac", "render-plist.py")
TEMPLATE = os.path.join(HOST, "mac", "template.plist")
CREATE = os.path.join(HOST, "mac", "create.sh")


def required_options():
    """The options the script insists on, from the list it loops over."""
    with open(SCRIPT) as f:
        names = re.search(r"for option in \((.*?)\):", f.read(), re.S).group(1)
    return set(re.findall(r'"([a-z][a-z-]*)"', names))


class RenderPlistTest(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.dest = os.path.join(temp.name, "config.plist")
        self.options = {"template": TEMPLATE, "dest": self.dest, "name": "vm1", "uuid": "UUID-VM",
                        "disk-id": "UUID-DISK", "iso-id": "UUID-ISO", "seed-id": "UUID-SEED", "ram-mib": "8192",
                        "cpus": "4", "arch": "aarch64", "target": "virt", "net-mode": "Shared", "bridge": "",
                        "clipboard": "true", "sound": "true", "notes": "Created by sandbox-vm setup.sh."}

    def run_script(self, **changes):
        options = dict(self.options, **changes)
        args = [sys.executable, "-I", SCRIPT]
        for name, value in options.items():
            if value is not None:
                args += ["--" + name, value]
        return subprocess.run(args, stdout=subprocess.PIPE, stderr=subprocess.PIPE, universal_newlines=True)

    def render(self, **changes):
        run = self.run_script(**changes)
        self.assertEqual(run.returncode, 0, run.stderr)
        with open(self.dest, "rb") as f:
            return plistlib.load(f)

    def test_each_value_lands_in_its_own_setting(self):
        cfg = self.render()
        self.assertEqual(cfg["Information"]["Name"], "vm1")
        self.assertEqual(cfg["Information"]["UUID"], "UUID-VM")
        self.assertEqual(cfg["Information"]["Notes"], "Created by sandbox-vm setup.sh.")
        self.assertEqual(cfg["System"]["MemorySize"], 8192)
        self.assertEqual(cfg["System"]["CPUCount"], 4)
        self.assertEqual(cfg["System"]["Architecture"], "aarch64")
        self.assertEqual(cfg["System"]["Target"], "virt")
        self.assertEqual([d["Identifier"] for d in cfg["Drive"]], ["UUID-DISK", "UUID-ISO", "UUID-SEED"])

    def test_the_clipboard_setting(self):
        self.assertIs(self.render(clipboard="true")["Sharing"]["ClipboardSharing"], True)
        self.assertIs(self.render(clipboard="false")["Sharing"]["ClipboardSharing"], False)

    def test_the_sound_setting(self):
        with open(TEMPLATE, "rb") as f:
            template = plistlib.load(f)["Sound"]
        self.assertTrue(template, "the template has no sound card to keep")
        self.assertEqual(self.render(sound="true")["Sound"], template)
        self.assertEqual(self.render(sound="false")["Sound"], [])
        self.assertIn("sound:      off", self.run_script(sound="false").stdout)

    def test_a_bridge_is_optional(self):
        self.assertEqual(self.render(bridge=None)["Network"][0]["Mode"], "Shared")
        cfg = self.render(**{"net-mode": "Bridged", "bridge": "en0"})
        self.assertEqual(cfg["Network"][0]["Mode"], "Bridged")
        self.assertEqual(cfg["Network"][0]["BridgeInterface"], "en0")

    def test_the_list_of_options_was_found(self):
        # The tests below loop over it, and an empty list would pass them all
        self.assertIn("template", required_options())
        self.assertEqual(len(required_options()), 15)

    def test_a_template_without_a_network_stops_it_cleanly(self):
        # Its own error, not a crash: the script once used sys without importing it
        with open(TEMPLATE, "rb") as f:
            cfg = plistlib.load(f)
        del cfg["Network"]
        template = os.path.join(os.path.dirname(self.dest), "no-network.plist")
        with open(template, "wb") as f:
            plistlib.dump(cfg, f)
        run = self.run_script(template=template)
        self.assertNotEqual(run.returncode, 0)
        self.assertIn("has no Network entry", run.stderr)
        self.assertNotIn("Traceback", run.stderr)

    def test_a_missing_option_stops_it(self):
        for name in required_options():
            with self.subTest(name):
                run = self.run_script(**{name: None})
                self.assertNotEqual(run.returncode, 0)
                self.assertIn("--" + name, run.stderr)

    def test_the_mac_backend_passes_every_option(self):
        with open(CREATE) as f:
            text = f.read()
        call = re.search(r'python3 -I "\$MAC_DIR/render-plist.py"(.*?)\|\| return 1', text, re.S).group(1)
        # Followed by a quoted value: the notes' text has --remove in it, which isn't an option here
        given = set(re.findall(r'--([a-z][a-z-]*) "', call))
        self.assertEqual(given, required_options() | {"bridge"})


if __name__ == "__main__":
    unittest.main()
