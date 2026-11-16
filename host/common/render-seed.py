#!/usr/bin/env python3
"""Renders the sandbox VM's seed (the files of its "cidata" disc) for setup.sh.

Usage: python3 -I host/common/render-seed.py VM_DIR SETTINGS_FILE OUT_DIR
       python3 -I host/common/render-seed.py --check-key FILE
       python3 -I host/common/render-seed.py --check-dns SERVER

--check-key tells setup.sh whether FILE (a ~/.ssh/*.pub) can go into the VM's authorized_keys:
exit 0 = OpenSSH public keys only, 3 = it holds a private key, 4 = it isn't an OpenSSH public key
file (or isn't UTF-8 text), 5 = it can't be read, 6 = it has no key in it (empty, or only blank
lines and # comments), 7 = it's an RFC 4716 public key ("---- BEGIN SSH2 PUBLIC KEY ----", what
PuTTYgen saves), which ssh-keygen -i converts, 8 = it holds only DSA keys (ssh-dss), which the
VM's OpenSSH can't use: OpenSSH 10.0 removed DSA, 9 = it holds other keys too, which go in without
the DSA ones.

--check-dns tells setup.sh whether SERVER (from --dns or DNS=) can be the VM's DNS server: exit 0 =
an IP address, IPV4:PORT or [IPV6]:PORT (port 1 to 65535), 4 = it isn't.

VM_DIR is the repo's vm/ folder. SETTINGS_FILE holds KEY=VALUE lines (the value is the rest of the
line, unquoted) that host/common/seed.sh writes: VM_NAME HOSTNAME INSTANCE_ID GUEST_ARCH
HOST_PLATFORM UBUNTU_RELEASE SOURCE_ID SWITCH_TO_XUBUNTU TIMEZONE CPUS MEMORY_MIB DISK_GIB
NETWORK_MODE CLIPBOARD SOUND GPU_ACCEL DNS (DNS servers separated by spaces, each IP, IPV4:PORT or
[IPV6]:PORT; or empty) and TOOL_SETS (the tool sets' names, separated by spaces), each once; each
tool set named there, true or false, once; SSH_PUBKEY (a .pub file), FW_RULE and FW_DETECTED (lines
of the firewall's rules files), any number of times.

OUT_DIR (new, or empty) gets:
  user-data    VM_DIR/user-data with @HOSTNAME@ @TIMEZONE@ @SOURCE_ID@ @DNS@ filled in, the
               "# @SWITCH_TO_XUBUNTU_BEGIN@ ... # @SWITCH_TO_XUBUNTU_END@" blocks kept (without the
               marker lines) when SWITCH_TO_XUBUNTU=true, dropped otherwise, and the
               "# @DNS_BEGIN@ ... # @DNS_END@" blocks kept when DNS is set. A placeholder left over
               is an error; with PyYAML importable it must also load as YAML with an autoinstall
               key that has a late-commands list.
  meta-data    instance-id and local-hostname
  vendor-data  copied from VM_DIR
  sb/          install-into-target.sh and every file of VM_DIR its MANIFEST installs (from
               "sh VM_DIR/install-into-target.sh --list"; firstrun/ included), plus what this
               VM's settings make (the manifest must install these too):
                 sb/etc/sb-dev-tools.conf          VM_DIR/dev-tools.conf with the tool sets set
                 sb/etc/sb-vm.conf                 sizes, platform and options (verify-vm reads it)
                 sb/etc/sb-agent-net.conf          sb-agent's firewall rules (the FW_RULE lines)
                 sb/etc/sb-agent-net-detected.conf the networks detected at setup (FW_DETECTED)
                 sb/authorized_keys                the SSH_PUBKEY files' keys, one per line

Runs on Python 3.9 (macOS's Xcode python3) and later, standard library only (PyYAML is used when
it's installed). Exit status: 0 = rendered; 1 = a problem, described on stderr.
"""

import importlib.util
import ipaddress
import os
import re
import shlex
import shutil
import subprocess
import sys
import tempfile

REPEATED_KEYS = ("SSH_PUBKEY", "FW_RULE", "FW_DETECTED")

BOOL = r"true|false"
# Each single setting and what its value must look like
SINGLE_KEYS = {
    "VM_NAME": r"[A-Za-z0-9][A-Za-z0-9._-]{0,62}",
    "HOSTNAME": r"[a-z0-9]([a-z0-9-]{0,61}[a-z0-9])?",
    "INSTANCE_ID": r"[A-Za-z0-9][A-Za-z0-9._-]{0,127}",
    "GUEST_ARCH": r"x86_64|aarch64",
    "HOST_PLATFORM": r"linux|mac",
    "UBUNTU_RELEASE": r"[0-9]{2}\.04(\.[0-9]+)?",
    "SOURCE_ID": r"[a-z0-9][a-z0-9-]*",
    "SWITCH_TO_XUBUNTU": BOOL,
    "TIMEZONE": r"[A-Za-z0-9_+-]+(/[A-Za-z0-9_+-]+)*",
    "CPUS": r"[1-9][0-9]{0,3}",
    "MEMORY_MIB": r"[1-9][0-9]{0,8}",
    "DISK_GIB": r"[1-9][0-9]{0,5}",
    "NETWORK_MODE": r"nat|bridged",
    "CLIPBOARD": BOOL,
    "SOUND": BOOL,
    "GPU_ACCEL": BOOL,
    # Checked as addresses in render_user_data
    "DNS": r"([0-9A-Fa-f.:\[\]]+( [0-9A-Fa-f.:\[\]]+)*)?",
    # The tool sets' names (TOOL_SETS in host/common.sh). Each one is then a setting of its own.
    "TOOL_SETS": r"([A-Z][A-Z0-9_]*( [A-Z][A-Z0-9_]*)*)?",
}

# Files in VM_DIR that are seed files themselves, not copied into sb/
SEED_FILES = ("user-data", "vendor-data")
# The script on the seed that installs sb/ into the new system, and lists what it installs
INSTALLER = "install-into-target.sh"
# Files in VM_DIR that only render-seed reads: the template of sb/etc/sb-dev-tools.conf
TEMPLATES = ("dev-tools.conf",)
# What render-seed writes into sb/ for this VM (relative to sb/)
GENERATED = ("etc/sb-dev-tools.conf", "etc/sb-vm.conf", "etc/sb-agent-net.conf",
             "etc/sb-agent-net-detected.conf", "authorized_keys")
# Never copied into sb/: editor and OS clutter, Python caches, logs
SKIP_RE = re.compile(r"^(\..*|__pycache__|.*\.pyc|.*~|.*\.swp|.*\.log)$")
# Names on the seed disc: what Joliet (64 characters) and every installer tool handle
SAFE_NAME_RE = re.compile(r"^[A-Za-z0-9][A-Za-z0-9._-]{0,63}$")

def block_re(name):
    """The "# @NAME_BEGIN@ ... # @NAME_END@" blocks of user-data; group 1 is what's between."""
    return re.compile(r"^[ \t]*# @%s_BEGIN@\n(.*?)^[ \t]*# @%s_END@\n" % (name, name), re.S | re.M)
PLACEHOLDER_RE = re.compile(r"@[A-Z][A-Z0-9_]*(?::[^@\s]*)?@")
# The installer runs each late-command as sh -c STRING; Linux limits one argument to 128 KiB - 1
MAX_LATE_COMMAND_BYTES = 131071

FIREWALL_KINDS = ("block-network", "allow-network", "allow", "block")
# An OpenSSH public key line: type, base64 key, optional comment. Not DSA (ssh-dss): OpenSSH 10.0
# removed it, so the VM can't use it.
PUBKEY_RE = re.compile(
    r"^(ssh-(ed25519|rsa)|ecdsa-sha2-nistp(256|384|521)|sk-ssh-ed25519@openssh\.com"
    r"|sk-ecdsa-sha2-nistp256@openssh\.com) [A-Za-z0-9+/]+={0,3}( .*)?$")
DSA_KEY_RE = re.compile(r"^ssh-dss [A-Za-z0-9+/]+={0,3}( .*)?$")

AGENT_NET_HEADER = """\
# sb-agent's firewall rules. Change them with agent-net, as sb-admin:
#   sudo agent-net allow 10.20.0.0/16    sudo agent-net allow 10.20.1.5:8443    sudo agent-net remove RULE
#   sudo agent-net block 203.0.113.7     sudo agent-net block 192.168.1.1:443   agent-net status
# After editing this file by hand, run: sudo agent-net apply
#   block-network NETWORK [label]        sb-agent can't reach anything in NETWORK (or one address)
#   allow-network NETWORK [label]        except anything in this network: every port and protocol
#   allow ADDRESS PORT tcp|udp [label]   except this address (or network) and port
#   block ADDRESS PORT tcp|udp [label]   sb-agent can't reach this; wins over every allow
# A label is the rest of the line. agent-net rewrites this file and doesn't keep comments.
# Networks found by agent-net detect are in /var/lib/sb-agent-net/detected.conf.
# First written by setup.sh on the host when this VM was created.
"""

DETECTED_HEADER = """\
# Networks sb-agent can't reach, found automatically: this one by setup.sh on the host when the VM
# was created. agent-net detect rewrites this file at boot and hourly, keeping the networks this VM
# used recently. To let sb-agent reach one: sudo agent-net allow NETWORK
"""

VM_CONF_HEADER = """\
# This VM's settings, written by setup.sh on the host when the VM was created (verify-vm checks the
# VM against them). Changing them here doesn't change the VM.
"""


class SeedError(Exception):
    """A problem with the inputs; the message says what's wrong and what to do."""


def read_text(path, what):
    try:
        with open(path, encoding="utf-8") as f:
            return f.read()
    except OSError as error:
        raise SeedError("can't read %s %s: %s" % (what, path, error.strerror or error))
    except UnicodeDecodeError:
        raise SeedError("%s %s isn't UTF-8 text" % (what, path))


def write_text(path, text, mode=0o644):
    os.makedirs(os.path.dirname(path), exist_ok=True)
    if os.path.exists(path):
        raise SeedError("%s would be written twice: VM_DIR has a file where the seed's generated "
                        "file goes" % path)
    with open(path, "w", encoding="utf-8", newline="\n") as f:
        f.write(text)
    os.chmod(path, mode)


def tool_sets(s):
    """The tool sets' names, from the TOOL_SETS setting."""
    return s["TOOL_SETS"].split()


def read_settings(path):
    """SETTINGS_FILE → (single settings dict, repeated settings dict of lists). Each tool set that
    TOOL_SETS names is a single setting too, true or false."""
    lines = []
    for number, line in enumerate(read_text(path, "settings file").splitlines(), 1):
        if not line.strip() or line.startswith("#"):
            continue
        key, sep, value = line.partition("=")
        where = "%s line %d" % (path, number)
        if not sep:
            raise SeedError("%s: expected KEY=VALUE, got %r" % (where, line))
        lines.append((where, key, value))
    keys = dict(SINGLE_KEYS)
    # The first TOOL_SETS line names the tool sets. A second one is refused below, as set twice.
    for where, key, value in lines:
        if key == "TOOL_SETS" and re.fullmatch(SINGLE_KEYS[key], value):
            names = value.split()
            for tool in names:
                if names.count(tool) > 1:
                    raise SeedError("%s: TOOL_SETS names %s twice" % (where, tool))
                if tool in keys or tool in REPEATED_KEYS:
                    raise SeedError("%s: TOOL_SETS names %s, which is another setting"
                                    % (where, tool))
                keys[tool] = BOOL
            break
    single = {}
    repeated = dict((key, []) for key in REPEATED_KEYS)
    for where, key, value in lines:
        if key in repeated:
            repeated[key].append(value)
        elif key in keys:
            if key in single:
                raise SeedError("%s: %s is set twice" % (where, key))
            if not re.fullmatch(keys[key], value):
                raise SeedError("%s: %s=%r isn't a valid value" % (where, key, value))
            single[key] = value
        else:
            raise SeedError("%s: unknown setting %r" % (where, key))
    missing = [key for key in keys if key not in single]
    if missing:
        raise SeedError("%s is missing %s" % (path, ", ".join(missing)))
    return single, repeated


# --- user-data ---

# A DNS server with a port, as resolved.conf's DNS= takes it: IPV4:PORT or [IPV6]:PORT
DNS_PORT_RE = re.compile(r"(?P<v4>[0-9.]+):(?P<p4>[0-9]+)|\[(?P<v6>[^\]]+)\]:(?P<p6>[0-9]+)")
# What an address may hold. Python 3.9 takes an IPv6 zone (fe80::1%eth0), but the host can't know
# the VM's interface names, so a zone is refused.
DNS_ADDRESS_RE = re.compile(r"[0-9A-Fa-f.:]+")

def check_dns_server(server):
    """Raise SeedError unless server is an IP address, IPV4:PORT or [IPV6]:PORT (port 1 to 65535)."""
    m = DNS_PORT_RE.fullmatch(server)
    address, port = (m["v4"] or m["v6"], int(m["p4"] or m["p6"])) if m else (server, None)
    try:
        version = ipaddress.ip_address(address).version if DNS_ADDRESS_RE.fullmatch(address) else None
    except ValueError:
        version = None
    if version is None or (m and version != (4 if m["v4"] else 6)) or port == 0 or (port or 0) > 65535:
        raise SeedError("DNS: %r isn't an IP address, IPV4:PORT or [IPV6]:PORT" % server)

def render_user_data(vm_dir, s):
    path = os.path.join(vm_dir, "user-data")
    text = read_text(path, "the autoinstall template")
    if not text.startswith("#cloud-config\n"):
        raise SeedError("%s must start with the line #cloud-config, or cloud-init ignores it" % path)
    for server in s["DNS"].split():
        check_dns_server(server)
    for name, keep in (("SWITCH_TO_XUBUNTU", s["SWITCH_TO_XUBUNTU"] == "true"),
                       ("DNS", bool(s["DNS"]))):
        text = block_re(name).sub(lambda m: m.group(1) if keep else "", text)
    for name in ("HOSTNAME", "TIMEZONE", "SOURCE_ID", "DNS"):
        text = text.replace("@%s@" % name, s[name])
    leftover = sorted(set(PLACEHOLDER_RE.findall(text)))
    if leftover:
        raise SeedError("%s: placeholders left after rendering: %s (render-seed.py fills in only "
                        "@HOSTNAME@, @TIMEZONE@, @SOURCE_ID@ and @DNS@, and needs each "
                        "@SWITCH_TO_XUBUNTU_BEGIN@ or @DNS_BEGIN@ line closed by its _END@ line)"
                        % (path, ", ".join(leftover)))
    return text


def check_yaml(text):
    """Checks the rendered user-data with PyYAML. Returns the number of late-commands, or None if
    PyYAML isn't installed (setup.sh then tries ruby)."""
    try:
        import yaml
    except ImportError:
        return None
    try:
        data = yaml.safe_load(text)
    except yaml.YAMLError as error:
        raise SeedError("the rendered user-data isn't valid YAML: %s" % error)
    auto = data.get("autoinstall") if isinstance(data, dict) else None
    if not isinstance(auto, dict):
        raise SeedError("the rendered user-data has no autoinstall section")
    late = auto.get("late-commands")
    if not isinstance(late, list) or not late:
        raise SeedError("the rendered user-data's autoinstall section has no late-commands list")
    for number, command in enumerate(late, 1):
        # The installer takes a string (run as sh -c STRING) or a list of strings (an argv)
        if isinstance(command, list) and all(isinstance(arg, str) for arg in command):
            continue
        if not isinstance(command, str):
            raise SeedError("late-command %d is a YAML %s, not a command: %r. Quote it, or write it "
                            "as a | block (in a plain YAML string, ': ' starts a mapping)"
                            % (number, type(command).__name__, command))
        size = len(command.encode("utf-8"))
        if size > MAX_LATE_COMMAND_BYTES:
            raise SeedError("late-command %d is %d bytes; the installer runs it as sh -c COMMAND, "
                            "which allows at most %d: split it, or move it into a script in vm/"
                            % (number, size, MAX_LATE_COMMAND_BYTES))
    return len(late)


# --- sb/ ---

def manifest_files(vm_dir):
    """The files install-into-target.sh installs from sb/ (its --list), relative to sb/."""
    installer = os.path.join(vm_dir, INSTALLER)
    if not os.path.isfile(installer):
        raise SeedError("%s is missing; it installs the seed's files into the VM" % installer)
    try:
        result = subprocess.run(["sh", installer, "--list"], stdout=subprocess.PIPE,
                                stderr=subprocess.PIPE, universal_newlines=True)
    except OSError as error:
        raise SeedError("can't run sh %s --list: %s" % (installer, error.strerror or error))
    listed = [line.strip() for line in result.stdout.splitlines() if line.strip()]
    if result.returncode != 0 or not listed:
        raise SeedError("sh %s --list failed (exit %d): %s" % (
            installer, result.returncode, result.stderr.strip() or "it listed no files"))
    for rel in listed:
        if rel.startswith("/") or ".." in rel.split("/"):
            raise SeedError("%s lists %r: its files must be plain paths under sb/" % (installer, rel))
    return listed


def vm_dir_files(vm_dir):
    """The files of VM_DIR (relative paths, "/"-separated) and the clutter names skipped."""
    found, skipped = [], []
    for root, dirs, files in os.walk(vm_dir):
        rel_root = os.path.relpath(root, vm_dir)
        for name in sorted(dirs):
            if SKIP_RE.match(name):
                skipped.append(os.path.normpath(os.path.join(rel_root, name)) + "/")
                dirs.remove(name)
            elif os.path.islink(os.path.join(root, name)):
                raise SeedError("%s is a symbolic link; the seed takes only real files and folders "
                                "from %s" % (os.path.join(root, name), vm_dir))
        dirs.sort()
        for name in sorted(files):
            rel = os.path.normpath(os.path.join(rel_root, name)).replace(os.sep, "/")
            if SKIP_RE.match(name):
                skipped.append(rel)
            else:
                found.append(rel)
    return found, skipped


def seed_file_plan(vm_dir):
    """Checks that VM_DIR, the manifest and the generated files fit together, so the seed holds
    exactly what install-into-target.sh installs. Returns (files to copy into sb/, names skipped).
    """
    listed = manifest_files(vm_dir)
    found, skipped = vm_dir_files(vm_dir)
    in_vm_dir = set(found)
    problems = []
    for rel in GENERATED:
        if rel not in listed:
            problems.append("render-seed.py writes sb/%s, but %s's MANIFEST doesn't install it"
                            % (rel, INSTALLER))
        if rel in in_vm_dir:
            problems.append("%s has a file where the seed's generated sb/%s goes"
                            % (os.path.join(vm_dir, rel), rel))
    for rel in listed:
        if rel not in GENERATED and rel not in in_vm_dir:
            problems.append("%s's MANIFEST installs %s, but %s isn't there"
                            % (INSTALLER, rel, os.path.join(vm_dir, rel)))
    known = set(listed) | set(SEED_FILES) | set(TEMPLATES) | {INSTALLER}
    for rel in found:
        if rel not in known:
            problems.append("%s isn't in %s's MANIFEST, so it wouldn't reach the VM: add a line "
                            "for it there, or move it out of %s"
                            % (os.path.join(vm_dir, rel), INSTALLER, vm_dir))
    if problems:
        raise SeedError("the seed wouldn't match what the VM installs:\n  " + "\n  ".join(problems))
    return [INSTALLER] + [rel for rel in listed if rel not in GENERATED], skipped


def copy_vm_files(vm_dir, sb_dir, files):
    """Copies FILES (paths relative to VM_DIR) into sb_dir. Returns the number copied."""
    for rel in files:
        source = os.path.join(vm_dir, *rel.split("/"))
        if os.path.islink(source) or not os.path.isfile(source):
            raise SeedError("%s isn't a regular file (symbolic links aren't copied onto the "
                            "seed)" % source)
        for part in rel.split("/"):
            if not SAFE_NAME_RE.match(part):
                raise SeedError("%s: seed file names must be up to 64 letters, digits, '.', "
                                "'_' or '-', starting with a letter or digit" % source)
        dest = os.path.join(sb_dir, *rel.split("/"))
        os.makedirs(os.path.dirname(dest), exist_ok=True)
        shutil.copyfile(source, dest)
        os.chmod(dest, 0o755 if os.stat(source).st_mode & 0o111 else 0o644)
    return len(files)


def check_sb(sb_dir, listed):
    """The rendered sb/ holds every file the manifest installs (and the installer)."""
    missing = [rel for rel in [INSTALLER] + listed
               if not os.path.isfile(os.path.join(sb_dir, *rel.split("/")))]
    if missing:
        raise SeedError("the rendered sb/ lacks %s, which %s installs" % (", ".join(missing),
                                                                          INSTALLER))


def dev_tools_conf(vm_dir, s):
    path = os.path.join(vm_dir, "dev-tools.conf")
    text = read_text(path, "the tool sets template")
    for tool in tool_sets(s):
        pattern = re.compile(r"^%s=.*$" % tool, re.M)
        if not pattern.search(text):
            raise SeedError("%s has no %s= line to set" % (path, tool))
        text = pattern.sub("%s=%s" % (tool, s[tool]), text)
    return text


def vm_conf(s):
    values = [
        ("CPUS", s["CPUS"]),
        ("MEMORY_MIB", s["MEMORY_MIB"]),
        ("DISK_GIB", s["DISK_GIB"]),
        ("GUEST_ARCH", s["GUEST_ARCH"]),
        ("HOST_PLATFORM", s["HOST_PLATFORM"]),
        ("NETWORK_MODE", s["NETWORK_MODE"]),
        ("CLIPBOARD", s["CLIPBOARD"]),
        ("SOUND", s["SOUND"]),
        ("GPU_ACCEL", s["GPU_ACCEL"]),
        ("DNS", s["DNS"]),
        ("VM_NAME", s["VM_NAME"]),
        ("UBUNTU_RELEASE", s["UBUNTU_RELEASE"]),
    ]
    # Shell-quoted, as scripts in the VM source this file (the values are plain words anyway)
    return VM_CONF_HEADER + "".join("%s=%s\n" % (k, shlex.quote(v)) for k, v in values)


def firewall_lines(lines, what, only_kind=None):
    for line in lines:
        fields = line.split()
        if not fields or fields[0] not in FIREWALL_KINDS or (only_kind and fields[0] != only_kind):
            raise SeedError("%s line %r: expected %s" % (
                what, line, only_kind or "block-network, allow-network, allow or block"))
        if "#" in line:
            raise SeedError("%s line %r: a '#' would start a comment there" % (what, line))
    return "".join(line + "\n" for line in lines)


def check_rules_files(vm_dir, files):
    """Parses the rules files (name → text) with the VM's own parser (vm/netrule.py), so a rule the
    VM couldn't load is found now, not at its first boot."""
    netrule_path = os.path.join(vm_dir, "netrule.py")
    if not os.path.isfile(netrule_path):
        raise SeedError("%s is missing; the firewall rules can't be checked" % netrule_path)
    # Imported without writing a __pycache__ into the repo's vm/ (it would end up on the seed)
    sys.dont_write_bytecode = True
    spec = importlib.util.spec_from_file_location("sb_netrule", netrule_path)
    netrule = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(netrule)
    if not hasattr(netrule, "parse_conf") or not hasattr(netrule, "BadInput"):
        raise SeedError("%s has no parse_conf(); the firewall rules can't be checked" % netrule_path)
    with tempfile.TemporaryDirectory() as tmp:
        for name, text in files.items():
            path = os.path.join(tmp, name)
            with open(path, "w", encoding="utf-8") as f:
                f.write(text)
            try:
                netrule.parse_conf(path)
            except netrule.BadInput as error:
                raise SeedError("the firewall rules the VM would get in %s don't load:\n%s"
                                % (name, str(error).replace(path, name)))


# Text that only a private key file has (OpenSSH, PEM and PuTTY formats; SSH.com's "---- BEGIN
# SSH2 ENCRYPTED PRIVATE KEY ----" too)
PRIVATE_KEY_MARKERS = (b"PRIVATE KEY", b"PuTTY-User-Key-File")
# The first line of an RFC 4716 public key file
RFC4716_BEGIN = "---- BEGIN SSH2 PUBLIC KEY"


def check_key(path):
    """--check-key: 0 if every line of PATH (but blanks and # comments) is an OpenSSH public key,
    3 if PATH holds a private key, 5 if it can't be read, 6 if it has no key lines, 7 if it's an
    RFC 4716 public key, 8 if it holds only DSA keys, 9 if it holds other keys too (which can go in
    without the DSA ones), 4 if it's something else."""
    try:
        with open(path, "rb") as f:
            data = f.read()
    except OSError:
        return 5
    if any(marker in data for marker in PRIVATE_KEY_MARKERS):
        return 3
    try:
        text = data.decode("utf-8")
    except UnicodeDecodeError:
        return 4
    lines = [line.strip() for line in text.splitlines()]
    lines = [line for line in lines if line and not line.startswith("#")]
    if not lines:
        return 6
    if lines[0].startswith(RFC4716_BEGIN):
        return 7
    others = [line for line in lines if not DSA_KEY_RE.match(line)]
    if not others:
        return 8
    if not all(PUBKEY_RE.match(line) for line in others):
        return 4
    return 9 if len(others) < len(lines) else 0


def authorized_keys(paths):
    """The keys of the SSH_PUBKEY files, one per line, each once. Only public key lines are taken,
    so a private key saved as .pub by mistake never reaches the VM. A DSA key, which the VM's
    OpenSSH can't use, is left out (check_key's 9). Each line is just the key type and the key: the
    comment (often user@hostname) stays on the host."""
    keys, seen = [], set()
    for path in paths:
        found = 0
        for number, line in enumerate(read_text(path, "SSH public key").splitlines(), 1):
            line = line.strip()
            if not line or line.startswith("#") or DSA_KEY_RE.match(line):
                continue
            if not PUBKEY_RE.match(line):
                raise SeedError("%s line %d isn't an OpenSSH public key (ssh-ed25519 AAAA... "
                                "comment); is it the right file?" % (path, number))
            found += 1
            key = " ".join(line.split()[:2])
            if key not in seen:
                seen.add(key)
                keys.append(key)
        if not found:
            raise SeedError("%s has no public key in it" % path)
    return "".join(key + "\n" for key in keys), len(keys)


def meta_data(s):
    """The NoCloud meta-data. Both values quoted: YAML reads an unquoted 2026, yes or on as a number
    or a boolean, and cloud-init then drops the whole seed. They hold only letters, digits and . _ -
    (the INSTANCE_ID and HOSTNAME checks), so the quotes need no escapes."""
    return 'instance-id: "%s"\nlocal-hostname: "%s"\n' % (s["INSTANCE_ID"], s["HOSTNAME"])


def render(vm_dir, settings_path, out_dir):
    s, rep = read_settings(settings_path)
    if not os.path.isdir(vm_dir):
        raise SeedError("VM_DIR %s isn't a folder" % vm_dir)
    if os.path.exists(out_dir) and (not os.path.isdir(out_dir) or os.listdir(out_dir)):
        raise SeedError("OUT_DIR %s must be a new or empty folder" % out_dir)

    # Everything is read and checked before anything is written
    user_data = render_user_data(vm_dir, s)
    late_commands = check_yaml(user_data)
    vendor_data = read_text(os.path.join(vm_dir, "vendor-data"), "the vendor-data")
    tools_conf = dev_tools_conf(vm_dir, s)
    rules = AGENT_NET_HEADER + firewall_lines(rep["FW_RULE"], "FW_RULE")
    detected = DETECTED_HEADER + firewall_lines(rep["FW_DETECTED"], "FW_DETECTED",
                                                only_kind="block-network")
    check_rules_files(vm_dir, {"sb-agent-net.conf": rules, "sb-agent-net-detected.conf": detected})
    keys, key_count = authorized_keys(rep["SSH_PUBKEY"])
    to_copy, skipped = seed_file_plan(vm_dir)

    os.makedirs(out_dir, exist_ok=True)
    write_text(os.path.join(out_dir, "user-data"), user_data)
    write_text(os.path.join(out_dir, "meta-data"), meta_data(s))
    write_text(os.path.join(out_dir, "vendor-data"), vendor_data)
    sb_dir = os.path.join(out_dir, "sb")
    copied = copy_vm_files(vm_dir, sb_dir, to_copy)
    etc = os.path.join(sb_dir, "etc")
    write_text(os.path.join(etc, "sb-dev-tools.conf"), tools_conf)
    write_text(os.path.join(etc, "sb-vm.conf"), vm_conf(s))
    write_text(os.path.join(etc, "sb-agent-net.conf"), rules)
    write_text(os.path.join(etc, "sb-agent-net-detected.conf"), detected)
    write_text(os.path.join(sb_dir, "authorized_keys"), keys)
    check_sb(sb_dir, manifest_files(os.path.join(out_dir, "sb")))

    tools = [t.lower() for t in tool_sets(s) if s[t] == "true"]
    print("    user-data: %s" % ("%d late-commands, valid YAML (PyYAML)" % late_commands
                                 if late_commands is not None else "YAML not checked here (no PyYAML)"))
    print("    meta-data: instance-id %s, hostname %s" % (s["INSTANCE_ID"], s["HOSTNAME"]))
    print("    sb/: %s and the %d files its manifest installs from %s%s" % (
        INSTALLER, copied - 1, vm_dir, " (skipped %s)" % ", ".join(skipped) if skipped else ""))
    print("    sb/etc: tool sets %s; %d firewall rules, %d detected; sb/authorized_keys: %d SSH key%s"
          % (", ".join(tools) or "none", len(rep["FW_RULE"]), len(rep["FW_DETECTED"]), key_count,
             "" if key_count == 1 else "s"))


def main(argv):
    if argv in (["-h"], ["--help"]):
        print(__doc__.strip())
        return 0
    if len(argv) == 2 and argv[0] == "--check-key":
        return check_key(argv[1])
    if len(argv) == 2 and argv[0] == "--check-dns":
        try:
            check_dns_server(argv[1])
        except SeedError:
            return 4
        return 0
    if len(argv) != 3:
        print("Usage: python3 -I render-seed.py VM_DIR SETTINGS_FILE OUT_DIR (see --help)",
              file=sys.stderr)
        return 1
    try:
        render(*argv)
    except SeedError as problem:
        print("render-seed.py: %s" % problem, file=sys.stderr)
        return 1
    return 0


if __name__ == "__main__":
    sys.exit(main(sys.argv[1:]))
