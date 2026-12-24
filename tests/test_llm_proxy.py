#!/usr/bin/env python3
"""Tests the VM's LLM proxy. The first class reads its files. The second runs the real nginx on a
free local port, with the proxy's real config pointed at a fake provider in a temp folder: nothing
is installed, and no account or service is touched. It needs nginx and openssl, and skips without
them. vm/llm-proxy itself never runs here, as it changes the system: its functions are copied out."""

import http.client, json, os, re, shutil, socket, ssl, subprocess, tempfile, threading, time
import unittest
from http.server import BaseHTTPRequestHandler, ThreadingHTTPServer

REPO = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
CONF = os.path.join(REPO, "vm", "llm-proxy.conf")
FORWARD = os.path.join(REPO, "vm", "llm-proxy-forward.conf")


def read(*parts):
    with open(os.path.join(REPO, *parts)) as f:
        return f.read()


def from_script(name):
    """One function of vm/llm-proxy, as text."""
    match = re.search(r"^%s\(\) \{\n.*?^\}\n" % name, read("vm", "llm-proxy"), re.M | re.S)
    assert match, name
    return match.group()


def providers():
    """PROVIDERS in vm/llm-proxy."""
    return re.search(r"^PROVIDERS=\(([^)]*)\)", read("vm", "llm-proxy"), re.M).group(1).split()


class Files(unittest.TestCase):
    def test_every_provider_has_a_location(self):
        conf = read("vm", "llm-proxy.conf")
        # Each provider's location is the one that reads its key file
        found = re.findall(r"(?m)^\s*location (.+) \{\n\s*include /etc/sb-llm-proxy/keys/([a-z]+)\.conf;", conf)
        self.assertEqual(sorted(name for _, name in found), sorted(providers()))
        for path, name in found:
            self.assertIn(name, path)

    def test_known_providers_are_the_ones_in_PROVIDERS(self):
        code = ('PROVIDERS=(%s)\ndie() { echo "$*"; exit 1; }\n' % " ".join(providers())
                + from_script("provider_names") + from_script("known_provider") + 'known_provider "$1"')
        def run(name):
            return subprocess.run(["bash", "-c", code, "_", name], stdout=subprocess.PIPE, text=True)
        for name in providers():
            self.assertEqual(run(name).returncode, 0, name)
        for name in ("", "other", providers()[0].upper(), " ".join(providers()[:2]), providers()[0] + "*"):
            out = run(name)
            self.assertEqual(out.returncode, 1, repr(name))
            self.assertIn("unknown provider '%s': use " % name, out.stdout)

    def test_provider_names(self):
        for names, want in (("a", "a"), ("a b", "a or b"), ("a b c", "a, b or c")):
            code = "PROVIDERS=(%s)\n" % names + from_script("provider_names") + "provider_names"
            out = subprocess.run(["bash", "-c", code], stdout=subprocess.PIPE, text=True)
            self.assertEqual(out.stdout, want + "\n")

    def test_listens_only_inside_the_vm(self):
        self.assertEqual(re.findall(r"^\s*listen (\S+);", read("vm", "llm-proxy.conf"), re.M),
                         ["127.0.0.1:4141"])

    def test_refuses_other_hosts_and_web_pages_from_outside(self):
        conf = read("vm", "llm-proxy.conf")
        server = conf[conf.index("    server {"):]
        self.assertIn("if ($llm_wrong_host) {\n            return 421", server)
        self.assertIn("if ($llm_foreign_origin) {\n            return 403", server)
        # The Origin rule, with Python's re: the same syntax as nginx's PCRE for this pattern, and
        # like nginx it searches, so the pattern must anchor itself. nginx's ~ is case-sensitive, as
        # re is without re.I. Browsers send the origin in lower case.
        pattern = re.search(r'"~(.*)" 0;\n        default 1;\n    \}\n', conf).group(1)
        for origin in ("http://localhost", "http://localhost:5173", "http://127.0.0.1:8000",
                       "http://[::1]:3000"):
            self.assertTrue(re.search(pattern, origin), origin)
        for origin in ("null", "https://evil.example", "http://localhost.evil.example",
                       "http://127.0.0.1.evil.example:80", "http://evil.example/http://localhost",
                       "https://localhost:5173", "http://localhost:5173/x", "file://",
                       "HTTP://LOCALHOST:80"):
            self.assertFalse(re.search(pattern, origin), origin)

    def test_checks_the_providers_certificates(self):
        self.assertRegex(read("vm", "llm-proxy.conf"), r"(?m)^\s*proxy_ssl_verify on;")

    def test_no_root_in_the_service(self):
        unit = read("vm", "sb-llm-proxy.service")
        self.assertIn("User=sb-llm-proxy\n", unit)
        self.assertIn("NoNewPrivileges=true\n", unit)
        self.assertRegex(unit, r"(?m)^CapabilityBoundingSet=$")
        self.assertNotIn("AmbientCapabilities", unit)

    def test_writes_only_its_own_files(self):
        unit = read("vm", "sb-llm-proxy.service")
        for line in ("ProtectSystem=strict", "ProtectHome=true", "PrivateTmp=true",
                     "PrivateDevices=true", "TemporaryFileSystem=/dev/shm:"):
            self.assertRegex(unit, r"(?m)^%s" % re.escape(line))

    def test_every_file_is_installed(self):
        manifest = read("vm", "install-into-target.sh")
        for line in ("0755  llm-proxy ", "0644  llm-proxy.conf ", "0644  llm-proxy-forward.conf ",
                     "0644  sb-llm-proxy.service "):
            self.assertIn(line, manifest)

    def test_a_key_cant_change_the_config(self):
        code = "LC_COLLATE=C\n" + from_script("valid_key") + 'valid_key "$1"'
        def ok(key):
            return subprocess.run(["bash", "-c", code, "_", key]).returncode == 0
        for key in ("sk-ant-api03-Ab_c-1", "sk-ant-oat01-Ab_c-1", "sk-proj-A1.b~c+d/e=f", "xai-abc123",
                    "AQ.Ab_c-1"):
            self.assertTrue(ok(key), key)
        for key in ("", 'a"b', "a b", "a$b", "a;b", "a\nb", "a\\b", "a}b", "é"):
            self.assertFalse(ok(key), repr(key))

    def test_the_key_line(self):
        code = from_script("key_line") + 'key_line "$1"'
        out = subprocess.run(["bash", "-c", code, "_", "abc"], stdout=subprocess.PIPE, text=True)
        self.assertEqual(out.stdout, 'set $llm_key "abc";\n')


class FakeProvider(BaseHTTPRequestHandler):
    protocol_version = "HTTP/1.1"
    seen = []

    def log_message(self, *args):
        pass

    def handle_one(self):
        length = int(self.headers.get("Content-Length") or 0)
        FakeProvider.seen.append({"path": self.path, "headers": self.headers,
                                  "body": self.rfile.read(length)})
        if self.headers.get("Upgrade"):
            self.send_response(101)
            self.send_header("Upgrade", self.headers["Upgrade"])
            self.send_header("Connection", "Upgrade")
            self.end_headers()
            self.wfile.write(b"hello from the provider")
            self.wfile.flush()
            self.close_connection = True
        elif self.path == "/v1/stream":
            self.send_response(200)
            self.send_header("Transfer-Encoding", "chunked")
            self.end_headers()
            for part in (b"first", b"second"):
                self.wfile.write(b"%x\r\n%s\r\n" % (len(part), part))
                self.wfile.flush()
                time.sleep(0.6)
            self.wfile.write(b"0\r\n\r\n")
        else:
            body = b'{"ok":true}'
            self.send_response(200)
            self.send_header("Content-Length", str(len(body)))
            self.end_headers()
            self.wfile.write(body)

    do_GET = do_POST = handle_one


def free_port():
    with socket.socket() as s:
        s.bind(("127.0.0.1", 0))
        return s.getsockname()[1]


@unittest.skipUnless(shutil.which("nginx") and shutil.which("openssl"), "needs nginx and openssl")
class RealNginx(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.dir = tempfile.mkdtemp()
        cls.addClassCleanup(shutil.rmtree, cls.dir, True)
        def openssl(*args):
            subprocess.run(("openssl",) + args, check=True, cwd=cls.dir, capture_output=True)
        for ca in ("ca", "other"):
            openssl("req", "-x509", "-newkey", "rsa:2048", "-nodes", "-keyout", ca + ".key",
                    "-out", ca + ".pem", "-subj", "/CN=" + ca, "-days", "2")
        openssl("req", "-newkey", "rsa:2048", "-nodes", "-keyout", "srv.key", "-out", "srv.csr",
                "-subj", "/CN=provider")
        with open(os.path.join(cls.dir, "ext"), "w") as f:
            f.write("subjectAltName=DNS:api.anthropic.com,DNS:api.openai.com,DNS:api.x.ai,"
                    "DNS:generativelanguage.googleapis.com\n")
        openssl("x509", "-req", "-in", "srv.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                "-CAcreateserial", "-out", "srv.pem", "-days", "2", "-extfile", "ext")
        cls.upstream = ThreadingHTTPServer(("127.0.0.1", 0), FakeProvider)
        cls.upstream.daemon_threads = True
        context = ssl.SSLContext(ssl.PROTOCOL_TLS_SERVER)
        context.load_cert_chain(os.path.join(cls.dir, "srv.pem"), os.path.join(cls.dir, "srv.key"))
        cls.upstream.socket = context.wrap_socket(cls.upstream.socket, server_side=True)
        threading.Thread(target=cls.upstream.serve_forever, daemon=True).start()
        cls.addClassCleanup(cls.upstream.server_close)
        cls.addClassCleanup(cls.upstream.shutdown)
        keys = {"anthropic": "REAL-A", "openai": "REAL-O", "xai": "REAL-X", "gemini": "REAL-G"}
        cls.port = cls.start("full", keys, "ca.pem")
        cls.keyless_port = cls.start("keyless", {}, "ca.pem")
        cls.plan_port = cls.start("plan", {"anthropic": "sk-ant-oat01-REAL"}, "ca.pem")
        cls.untrusting_port = cls.start("untrusting", keys, "other.pem")

    @classmethod
    def start(cls, name, keys, ca):
        """Runs nginx with the proxy's own files, changed only in where things are."""
        base = os.path.join(cls.dir, name)
        os.makedirs(os.path.join(base, "keys"))
        os.makedirs(os.path.join(base, "run"))
        for provider in providers():
            with open(os.path.join(base, "keys", provider + ".conf"), "w") as f:
                f.write('set $llm_key "%s";\n' % keys.get(provider, ""))
        port = free_port()
        with open(FORWARD) as f:
            forward = f.read().replace("https://$llm_host", "https://127.0.0.1:%d"
                                       % cls.upstream.server_address[1])
        with open(os.path.join(base, "forward.conf"), "w") as f:
            f.write(forward)
        with open(CONF) as f:
            conf = f.read()
        for old, new in (("/run/sb-llm-proxy", base + "/run"), ("/etc/sb-llm-proxy", base),
                         ("/usr/local/lib/sandbox-vm/llm-proxy-forward.conf", base + "/forward.conf"),
                         ("/etc/ssl/certs/ca-certificates.crt", os.path.join(cls.dir, ca)),
                         ("syslog:server=unix:/dev/log,tag=sb_llm_proxy,nohostname", base + "/access.log"),
                         ("127.0.0.1:4141", "127.0.0.1:%d" % port),
                         ("localhost:4141", "localhost:%d" % port)):
            if old not in conf:
                raise AssertionError("%s no longer has %r" % (CONF, old))
            conf = conf.replace(old, new)
        path = os.path.join(base, "nginx.conf")
        with open(path, "w") as f:
            f.write(conf)
        proc = subprocess.Popen(["nginx", "-c", path, "-g", "daemon off;"], stdout=subprocess.DEVNULL,
                                stderr=subprocess.PIPE)
        cls.addClassCleanup(proc.wait)
        cls.addClassCleanup(proc.terminate)
        for _ in range(100):
            with socket.socket() as s:
                if s.connect_ex(("127.0.0.1", port)) == 0:
                    return port
            if proc.poll() is not None:
                raise AssertionError(proc.stderr.read().decode())
            time.sleep(0.05)
        raise AssertionError("nginx didn't start")

    def ask(self, path, port=None, method="POST", headers=None, body=b"{}"):
        FakeProvider.seen.clear()
        conn = http.client.HTTPConnection("127.0.0.1", port or self.port, timeout=10)
        conn.request(method, path, body, headers or {})
        reply = conn.getresponse()
        data = reply.read()
        conn.close()
        return reply.status, data

    def test_anthropic_gets_the_real_key_in_its_header(self):
        status, data = self.ask("/anthropic/v1/messages?beta=true", body=b'{"model":"m"}', headers={
            "x-api-key": "placeholder", "Authorization": "Bearer placeholder",
            "anthropic-beta": "some-feature", "anthropic-version": "2023-06-01"})
        self.assertEqual((status, data), (200, b'{"ok":true}'))
        sent = FakeProvider.seen[0]
        self.assertEqual(sent["path"], "/v1/messages?beta=true")
        self.assertEqual(sent["body"], b'{"model":"m"}')
        self.assertEqual(sent["headers"]["Host"], "api.anthropic.com")
        self.assertEqual(sent["headers"].get_all("x-api-key"), ["REAL-A"])
        self.assertIsNone(sent["headers"]["Authorization"])
        self.assertEqual(sent["headers"]["anthropic-beta"], "some-feature")

    def test_a_claude_plans_token_goes_as_a_bearer_token(self):
        # Claude Code sends its beta header itself; the proxy passes it on and adds none
        status, data = self.ask("/anthropic/v1/messages", port=self.plan_port, headers={
            "Authorization": "Bearer placeholder", "anthropic-beta": "oauth-2025-04-20"})
        self.assertEqual(status, 200)
        sent = FakeProvider.seen[0]
        self.assertEqual(sent["headers"].get_all("Authorization"), ["Bearer sk-ant-oat01-REAL"])
        self.assertIsNone(sent["headers"]["x-api-key"])
        self.assertEqual(sent["headers"].get_all("anthropic-beta"), ["oauth-2025-04-20"])
        status, _ = self.ask("/anthropic/v1/messages", port=self.plan_port, headers={"x-api-key": "placeholder"})
        self.assertIsNone(FakeProvider.seen[0]["headers"]["anthropic-beta"])

    def test_openai_and_xai_get_a_bearer_token(self):
        for name, host, key in (("openai", "api.openai.com", "REAL-O"), ("xai", "api.x.ai", "REAL-X")):
            status, _ = self.ask("/%s/v1/responses" % name, headers={
                "x-api-key": "placeholder", "Authorization": "Bearer placeholder"})
            self.assertEqual(status, 200)
            sent = FakeProvider.seen[0]
            self.assertEqual(sent["path"], "/v1/responses")
            self.assertEqual(sent["headers"]["Host"], host)
            self.assertEqual(sent["headers"].get_all("Authorization"), ["Bearer " + key])
            self.assertIsNone(sent["headers"]["x-api-key"])

    def test_gemini_gets_the_real_key_in_its_header(self):
        placeholders = {"x-goog-api-key": "placeholder", "x-api-key": "placeholder",
                        "Authorization": "Bearer placeholder"}
        for path, want in (
                ("/gemini/v1/models", "/v1/models"),
                ("/gemini/v1beta/models/m:streamGenerateContent?alt=sse",
                 "/v1beta/models/m:streamGenerateContent?alt=sse"),
                ("/gemini/v1beta/files/f:download?alt=media", "/v1beta/files/f:download?alt=media"),
                # An upload starts under the base URL. Google's Node SDK then keeps only the host of
                # the base URL, so the rest of it comes without /gemini.
                ("/gemini/upload/v1beta/files", "/upload/v1beta/files"),
                ("/upload/v1beta/files?upload_id=a&upload_protocol=resumable",
                 "/upload/v1beta/files?upload_id=a&upload_protocol=resumable"),
                ("/gemini/upload/v1/files", "/upload/v1/files"),
                # Names that only look like the refused calls
                ("/gemini/v1beta/models/permissions:generateContent",
                 "/v1beta/models/permissions:generateContent"),
                ("/upload/v1beta/environments/e/files/auth_tokens.py",
                 "/upload/v1beta/environments/e/files/auth_tokens.py")):
            status, _ = self.ask(path, headers=placeholders)
            self.assertEqual(status, 200, path)
            sent = FakeProvider.seen[0]
            self.assertEqual(sent["path"], want)
            self.assertEqual(sent["headers"]["Host"], "generativelanguage.googleapis.com")
            self.assertEqual(sent["headers"].get_all("x-goog-api-key"), ["REAL-G"])
            self.assertIsNone(sent["headers"]["x-api-key"])
            self.assertIsNone(sent["headers"]["Authorization"])

    def test_a_key_in_a_gemini_url_is_dropped(self):
        # Google takes it over the key in the header, so a placeholder there would hide the real key
        for args, want in (("?key=placeholder", ""), ("?key=", ""), ("?alt=sse&key=placeholder", "?alt=sse&"),
                           ("?key=placeholder&alt=sse", "?alt=sse"), ("?a=1&key=p&b=2", "?a=1&b=2"),
                           ("?monkey=1&keys=2", "?monkey=1&keys=2")):
            status, _ = self.ask("/gemini/v1/models" + args, method="GET", body=None)
            self.assertEqual(status, 200, args)
            self.assertEqual(FakeProvider.seen[0]["path"], "/v1/models" + want)
            self.assertEqual(FakeProvider.seen[0]["headers"].get_all("x-goog-api-key"), ["REAL-G"])

    def test_gemini_calls_that_give_access_away_are_refused(self):
        for path in ("/v1beta/auth_tokens", "/v1beta/Auth_Tokens", "/v1beta/%61uth_tokens",
                     "/v1beta/x/../auth_tokens", "/v1beta//auth_tokens", "/v1beta/auth_tokens/",
                     "/v1beta/interactions/i/auth_tokens", "/v1beta/interactions/i/auth_tokens/t",
                     "/v1beta/tunedModels/t/permissions", "/v1beta/tunedModels/t/permissions/p",
                     "/v1beta/corpora/c/permissions", "/v1beta/tunedModels/t:transferOwnership"):
            for start in ("/gemini", "/gemini/upload", "/upload"):
                status, data = self.ask(start + path)
                self.assertEqual(status, 404, start + path)
                self.assertIn(b"gives access", data)
                self.assertEqual(FakeProvider.seen, [], start + path)

    def test_only_gemini_gets_its_header(self):
        for name in ("anthropic", "openai", "xai"):
            status, _ = self.ask("/%s/v1/models" % name, headers={"x-goog-api-key": "placeholder"})
            self.assertEqual(status, 200)
            self.assertIsNone(FakeProvider.seen[0]["headers"]["x-goog-api-key"], name)

    def test_nothing_else_is_forwarded(self):
        for path in ("/", "/v1/messages", "/anthropic/", "/anthropic/admin", "/openai/v2/x",
                     "/anthropic/v1/../../etc/passwd", "/other/v1/models",
                     "/gemini/", "/gemini/v1alpha/models", "/gemini/v1x/models", "/upload/",
                     "/upload/v1alpha/files", "/anthropic/upload/v1/files", "/v1beta/models",
                     "/gemini/ws/google.ai.generativelanguage.v1beta.GenerativeService.BidiGenerateContent",
                     # Anthropic's Admin API, which an unscoped personal key can call
                     "/anthropic/v1/organizations/me", "/anthropic/v1/Organizations/invites",
                     "/anthropic/v1/x/../organizations/users", "/anthropic/v1/%6Frganizations/me"):
            status, _ = self.ask(path, method="GET", body=None)
            self.assertEqual(status, 404, path)
            self.assertEqual(FakeProvider.seen, [], path)

    def test_a_path_the_rewrite_cant_read_is_never_forwarded(self):
        # A newline (%0A) in the path stops the rewrite from matching. nginx would then send the path
        # as written, here past the Admin API's location.
        for path in ("/anthropic/v1/a%0Ab", "/openai/v1/a%0Ab", "/xai/v1/a%0Ab", "/anthropic/v1/a%09b",
                     "/gemini/v1beta/a%0Ab", "/upload/v1beta/a%0Ab", "/gemini/v1beta/a%0A/../auth_tokens",
                     "/v1/organizations/me/../../../anthropic/v1/a%0Ab"):
            status, _ = self.ask(path, method="GET", body=None)
            self.assertIn(status, (400, 404), path)
            self.assertEqual(FakeProvider.seen, [], path)

    def test_another_host_is_refused_and_nothing_is_sent(self):
        for host in ("evil.example:%d" % self.port, "127.0.0.1", "api.anthropic.com"):
            status, data = self.ask("/anthropic/v1/messages", headers={"Host": host})
            self.assertEqual(status, 421, host)
            self.assertIn(b"answers only as", data)
            self.assertEqual(FakeProvider.seen, [], host)
        # nginx refuses an empty Host itself
        status, _ = self.ask("/anthropic/v1/messages", headers={"Host": ""})
        self.assertEqual(status, 400)
        self.assertEqual(FakeProvider.seen, [])
        status, _ = self.ask("/anthropic/v1/messages", headers={"Host": "localhost:%d" % self.port})
        self.assertEqual(status, 200)

    def test_web_pages_from_outside_the_vm_are_refused(self):
        for origin in ("https://evil.example", "null", "http://localhost.evil.example",
                       "http://evil.example/http://localhost", "HTTP://LOCALHOST:80"):
            for method in ("POST", "OPTIONS"):
                status, data = self.ask("/openai/v1/responses", method=method, headers={"Origin": origin})
                self.assertEqual(status, 403, (origin, method))
                self.assertIn(b"refuses web pages", data)
                self.assertEqual(FakeProvider.seen, [], origin)

    def test_a_get_from_another_sites_page_is_refused(self):
        # An image or a script on a page: no Origin, but the browser says it's from another site.
        # Google wraps a reply in a script (?callback=), which such a page could read.
        for path in ("/gemini/v1beta/files?callback=f", "/openai/v1/files", "/anthropic/v1/files"):
            status, data = self.ask(path, method="GET", body=None, headers={"Sec-Fetch-Site": "cross-site"})
            self.assertEqual(status, 403, path)
            self.assertIn(b"refuses web pages", data)
            self.assertEqual(FakeProvider.seen, [], path)
        for headers in ({}, {"Sec-Fetch-Site": "none"}, {"Sec-Fetch-Site": "same-site"},
                        {"Sec-Fetch-Site": "cross-site", "Origin": "http://localhost:5173"}):
            status, _ = self.ask("/gemini/v1beta/files", method="GET", body=None, headers=headers)
            self.assertEqual(status, 200, headers)

    def test_web_pages_from_this_vm_get_through(self):
        for origin in ("http://localhost:5173", "http://127.0.0.1:8000", "http://[::1]:3000"):
            status, _ = self.ask("/openai/v1/responses", headers={"Origin": origin})
            self.assertEqual(status, 200, origin)
            self.assertEqual(FakeProvider.seen[0]["headers"]["Origin"], origin)

    def test_no_key_is_refused_and_nothing_is_sent(self):
        for name in providers():
            status, data = self.ask("/%s/v1/models" % name, port=self.keyless_port)
            self.assertEqual(status, 503)
            self.assertIn(("sudo llm-proxy set-key " + name).encode(), data)
            self.assertEqual(json.loads(data).keys(), {"error"})
            self.assertEqual(FakeProvider.seen, [])

    def test_a_provider_it_cant_verify_never_gets_the_key(self):
        for name in providers():
            status, _ = self.ask("/%s/v1/models" % name, port=self.untrusting_port)
            self.assertEqual(status, 502, name)
            self.assertEqual(FakeProvider.seen, [], name)

    def test_a_reply_arrives_as_its_written(self):
        conn = http.client.HTTPConnection("127.0.0.1", self.port, timeout=10)
        start = time.time()
        conn.request("POST", "/anthropic/v1/stream", b"{}")
        reply = conn.getresponse()
        self.assertEqual(reply.read(5), b"first")
        self.assertLess(time.time() - start, 0.5)
        self.assertEqual(reply.read(), b"second")
        conn.close()

    def test_websockets_get_through(self):
        with socket.create_connection(("127.0.0.1", self.port), timeout=10) as s:
            s.sendall(b"GET /openai/v1/responses HTTP/1.1\r\nHost: 127.0.0.1:%d\r\nUpgrade: websocket\r\n"
                      b"Connection: Upgrade\r\n\r\n" % self.port)
            data = b""
            while b"hello from the provider" not in data:
                part = s.recv(4096)
                if not part:
                    break
                data += part
        self.assertIn(b"101", data.split(b"\r\n")[0])
        self.assertIn(b"hello from the provider", data)


if __name__ == "__main__":
    unittest.main()
