# The LLM proxy

Every VM has an LLM proxy. It lets sb-agent's AI tools use a real API key that sb-agent can't read.

A tool sends its request to the proxy with a placeholder where the key would go. The proxy puts in
the real key and passes the request to the provider.

```mermaid
flowchart LR
    tool["AI tool, as sb-agent<br>holds a placeholder"] -->|"127.0.0.1:4141"| proxy["LLM proxy, as sb-llm-proxy<br>holds the real key"]
    proxy -->|"HTTPS, certificate checked"| provider["Anthropic, OpenAI, xAI or Google"]
```

The proxy is nginx, from Ubuntu's signed packages. It does nothing until you give it a key.

## Quick start

### What it supports

**Claude Code can use a Claude plan through it.** The proxy holds the plan's long-lived token,
and Claude Code is billed to the plan, at subscription prices.
[The steps](#claude-code-on-a-claude-plan) are below.

The proxy holds API keys, and for Claude Code, a Claude plan's long-lived token. It can't hold a
login, such as a claude.ai, ChatGPT, Grok or Cursor login: the tool keeps a login and sends it
itself. So a login stays in sb-agent's home, where an agent can read it. For a login, use
[a separate account](sign-in.md#way-2-a-login-to-a-separate-account).

| Tool | What it can use through the proxy |
|---|---|
| [Claude Code](claude.md) | [A Claude plan's token](#claude-code-on-a-claude-plan): yes. An API key: yes |
| [The Claude app](claude.md) | An API key, as a gateway: yes. Not a plan's token: Anthropic refuses it outside Claude Code |
| [Codex CLI](codex.md) | An API key: yes |
| [The ChatGPT desktop app](codex.md#the-chatgpt-desktop-app) | Unknown |
| [Grok Build](grok.md) | An API key: yes |
| [Cursor](cursor.md#why-cursor-cant-use-the-llm-proxy) | Nothing. Its requests start on Cursor's servers |
| VS Code, JetBrains IDEs | It depends on each extension or AI plugin |
| [The Gemini API](#let-an-agent-use-the-gemini-api), called by an agent or your own code | An API key: yes. Not its Live API |
| An app you build | An API key, from the app's server side: yes |

An app's browser pages are allowed only from the VM's own loopback (a dev server on `localhost`).

### Claude Code on a Claude plan

For Claude Code, the proxy can hold a Claude plan's long-lived token instead of an API key. It costs
less, and agents can't read it either.

| | A plan's long-lived token | An API key |
|---|---|---|
| Billed | The plan, at subscription prices | Per token, at API prices |
| Can an agent read it? | No | No |
| Works with | Claude Code only. Anthropic refuses other apps' requests with it | Claude Code, the Claude app and your own apps |
| Needs | A Pro, Max, Ultra, Team or Enterprise plan on the VM's [separate account](sign-in.md#way-2-a-login-to-a-separate-account) | A Claude Console account with prepaid credits |
| Lasts | A year, or until you [log the account out of all its sessions](#more-on-the-key) | Until you revoke it in the Console |
| Can't do | Remote Control, or claude.ai connectors | Your plan's features |

The proxy holds one Anthropic credential. With the token in it, the Claude app and your own apps
can't use the proxy for Anthropic.

For the token:

1. **Log sb-agent out of the VM's desktop.** You'll copy the token on the host, and the shared
   clipboard would let the VM read it.
2. **On the host, in a terminal, run `claude setup-token`.** Install
   [Claude Code](https://code.claude.com/docs/en/setup) on the host first if it isn't there.
3. **Approve with the VM's separate account, not your own.** If the browser opens signed in to your
   own claude.ai account, don't approve. Copy the sign-in link into a private window, sign in there
   with the VM's account, and approve. The token prints in the terminal.
4. **Save it in the VM's proxy over SSH,** and paste it at the prompt. It replaces an Anthropic API
   key, if the proxy has one:

   ```sh
   ssh -t sb-admin@ADDRESS sudo llm-proxy set-key anthropic
   ```

5. **Clear the clipboard:** copy something harmless on the host. Close the private window.
6. **Log in as sb-agent.** If Claude Code was signed in before, run `/logout` in it: an agent can
   read that login. Check the token with `llm-proxy test anthropic`. Then add this to
   `~/.claude/settings.json`. The token here is a placeholder, and the proxy puts in the real one:

   ```json
   {
     "env": {
       "ANTHROPIC_BASE_URL": "http://127.0.0.1:4141/anthropic",
       "CLAUDE_CODE_OAUTH_TOKEN": "llm-proxy"
     }
   }
   ```

   Use `CLAUDE_CODE_OAUTH_TOKEN`, as here, not the `ANTHROPIC_AUTH_TOKEN` of an API key's
   settings.
7. **Start `claude`.** Its `/status` shows the base URL.

### Steps for an API key

Do this once for each provider you use. [More on the key](#more-on-the-key) says why each step
matters.

1. **On the host, make an API key for this VM,** with a spending limit. Make a normal API key,
   never an admin key:

   | Provider | Make the key | Limit it |
   |---|---|---|
   | Anthropic | [Claude Console](https://platform.claude.com/settings/keys) | a workspace of the VM's own, with a spend limit |
   | OpenAI | [API keys](https://platform.openai.com/api-keys) | a project of the VM's own, with a budget |
   | xAI | [xAI Console](https://console.x.ai) | only the models and endpoints your tools use |
   | Google (Gemini) | [Google AI Studio](https://aistudio.google.com/apikey) | a project of the VM's own, with billing on and a [monthly spend cap](https://aistudio.google.com/spend) |

   For Anthropic, this is an API key, billed at API prices. For Claude Code on a Claude plan, a
   long-lived token costs less ([compare](#claude-code-on-a-claude-plan)).
2. **Log sb-agent out of the VM's desktop.** Code in the VM can read the shared clipboard while you
   copy the key.
3. **Log in as sb-admin, and save the key.** It asks for the key, so the key stays out of your
   shell's history:

   ```sh
   sudo llm-proxy set-key anthropic     # or openai, xai or gemini
   llm-proxy test anthropic             # the provider should accept it
   ```

4. **Clear the clipboard:** copy something harmless on the host. Then log sb-admin out.
5. **Log in as sb-agent, and point each tool at the proxy.** Each key below is a placeholder. The
   proxy puts in the real one. Don't also sign in to an account in the tool: an agent could read
   that login.

   **Claude Code** (Anthropic): add this to `~/.claude/settings.json`. Then start `claude`. Its
   `/status` shows the base URL.

   ```json
   {
     "env": {
       "ANTHROPIC_BASE_URL": "http://127.0.0.1:4141/anthropic",
       "ANTHROPIC_AUTH_TOKEN": "llm-proxy"
     }
   }
   ```

   **The Claude app** (Anthropic): open **Help → Troubleshooting → Enable Developer Mode**, then
   **Developer → Configure Third-Party Inference**. Choose a gateway, with
   `http://127.0.0.1:4141/anthropic` as the base URL and `llm-proxy` as the key.

   **Codex CLI** (OpenAI): add this to `~/.codex/config.toml`:

   ```toml
   openai_base_url = "http://127.0.0.1:4141/openai/v1"
   forced_login_method = "api"
   ```

   Then log Codex in: `printf 'llm-proxy' | codex login --with-api-key`.

   **Grok Build** (xAI): add these lines to the end of `~/.profile`, then log out and back in:

   ```sh
   export GROK_XAI_API_BASE_URL=http://127.0.0.1:4141/xai/v1
   export XAI_API_KEY=llm-proxy
   ```

   **The Gemini API** (Google): see the next section.

### Let an agent use the Gemini API

An agent such as Claude Code can call Google's Gemini API through the proxy, for example to make
images. The agent still runs on its own provider's model.

1. **Save a Gemini key in the proxy,** with steps 1 to 4 above. The provider's name is `gemini`.
2. **Log in as sb-agent, and add these lines to the end of `~/.profile`.** Then log out and back in.
   Google's Gen AI SDKs for Python and Node.js read both. The key is a placeholder.

   ```sh
   export GOOGLE_GEMINI_BASE_URL=http://127.0.0.1:4141/gemini
   export GEMINI_API_KEY=llm-proxy
   ```

3. **Tell the agent about it.** For Claude Code, add this to `~/.claude/CLAUDE.md`. For Codex, add
   it to `~/.codex/AGENTS.md`.

   ```
   You can use the Gemini API at http://127.0.0.1:4141/gemini, with paths under /v1/ and /v1beta/.
   A proxy there adds the real key, so never ask for one. Google's Gen AI SDKs find the address in
   the environment. With curl, send no key. If a reply has a link to
   https://generativelanguage.googleapis.com, use the proxy's address in place of that part.
   The Live API and /v1alpha/ don't work here.
   ```

An upload with Google's Python SDK sends the file itself straight to Google, not through the proxy.
Google gives the SDK an address for it, which needs no key.

## What it protects

- **sb-agent can't read the keys.** They're in `/etc/sb-llm-proxy/keys`, which only root and the
  proxy can open.
- **A bug in the proxy doesn't reach sudo or your network.** It runs as its own account,
  `sb-llm-proxy`, with no sudo and no login. nginx never runs as root here. Its service can't
  connect to the networks sb-agent's firewall blocks, such as your LAN, router or host
  ([which](#what-the-proxy-can-reach)).
- **The keys go only to their providers.** It forwards only to `api.anthropic.com`,
  `api.openai.com`, `api.x.ai` and `generativelanguage.googleapis.com` (Gemini), and only after
  checking the provider's certificate. It forwards only `/v1/` paths, and for Gemini also `/v1beta/`
  and uploads. It forwards only a path it has rewritten itself, and refuses one with a control
  character in it, which could slip past its checks.
- **An agent can't change your account's settings.** OpenAI and xAI take a separate admin or
  management key for that, not the API key the proxy holds. Anthropic's Admin API
  (`/v1/organizations`) also takes a personal key, so the proxy never forwards it. A Claude plan's
  token can only make model requests. Gemini's API can share a tuned model or a corpus with other
  accounts, so the proxy never forwards those calls.
- **A crash doesn't save the keys.** A core dump of nginx would hold them. The service sets
  `LimitCORE=0`, which stops a dump written to a file. It doesn't stop one the kernel pipes to a
  program, so the install removes apport, which would save it to `/var/crash`.
- **Nothing outside the VM can reach it directly.** It listens only on `127.0.0.1`.
- **Web pages from the internet can't spend the keys or read the replies.** It refuses a request
  whose Origin header isn't on the VM's own loopback, and one whose Host isn't `127.0.0.1:4141` or
  `localhost:4141`. A browser sets Origin on a POST, a fetch from another site and a WebSocket. A
  plain GET, such as an image or a script on a page, has no Origin. The proxy refuses it if the
  browser says it's from another site (`Sec-Fetch-Site: cross-site`).

## What it doesn't protect

- **An agent can still spend your money.** It can't read the key, but it can use it through the
  proxy. Give the VM its own key, with a spending limit at the provider. The proxy has no budgets.
  With a Claude plan's token, it can use up the plan's usage, so use the VM's separate account.
- **An agent can reach what the key can.** Through the proxy, it can list, download and delete
  the files stored in the key's project or workspace, read OpenAI's stored chat completions, and
  start fine-tunes. So give the VM a project or workspace of its own ([more](#more-on-the-key)).
- **An agent can pass access on.** OpenAI's API issues short-lived tokens for its realtime voice
  sessions. An agent can get one through the proxy and use it from anywhere until it expires,
  billed to you. Gemini has such tokens too, but the proxy never forwards the calls that make them.
- **Subscription logins aren't covered.** A claude.ai, ChatGPT, Grok or Cursor login stays in
  sb-agent's home, where an agent can read it. To use the proxy, a tool must use an API key, which
  the provider bills by use, or for Claude Code, a Claude plan's token. For a login, use [a separate
  account](sign-in.md#way-2-a-login-to-a-separate-account).
- **The key is still in the VM.** Root can read it, and sb-admin has sudo. An agent that takes over
  sb-admin has your keys. To rule that out, [run the proxy on the
  host](#run-it-on-the-host-instead).
- **It doesn't check what's sent.** Agents can still send your code to any provider they can reach.

### What the proxy can reach

The proxy is outside sb-agent's firewall, because it has to reach the providers. sb-agent can use it
to reach those providers' APIs and nothing else. The proxy's service has a filter of its own. It
blocks:

- **Every private network,** such as your LAN, your router, the host and your VPNs. It also blocks
  multicast and broadcast. These blocks are in the service itself.
- **The other networks sb-agent's firewall blocks:** each network its rules block, and each one
  `agent-net detect` found. Among them are this network's public IPv4 address, which leads back
  into your router, and each network you block with `agent-net block`. An IPv4 one is also blocked
  in its NAT64 form, as for sb-agent. agent-net writes these to
  `/etc/systemd/system/sb-llm-proxy.service.d/sb-agent-net.conf` each time it loads its rules: at
  boot, on `apply`, after a change, and when `detect` finds a new network. The proxy uses them at
  once, without a restart.

Two kinds of sb-agent's blocks don't apply to the proxy. A blocked port isn't copied, because the
filter blocks whole addresses only. A block of every address (`0.0.0.0/0` or `::/0`) isn't copied
either, because the proxy needs the internet to reach the providers. sb-agent's allow rules don't
open anything for the proxy.

The proxy still reaches loopback, where it listens and looks up names, and the rest of the internet.
If you block a network that a provider's API is in, the proxy can't reach that provider either.

### Let it reach a blocked address

Do this only if the providers' traffic must pass through a blocked address, such as a company
gateway, or if a provider's API is in a network you blocked. The keys can then reach that address.
As sb-admin:

```sh
sudo systemctl set-property sb-llm-proxy IPAddressAllow=10.1.2.3    # the gateway's address
sudo systemctl set-property sb-llm-proxy IPAddressAllow=            # undo it
```

An allowed address wins over the blocked networks. The setting stays after a reboot. verify-vm names
the address you allowed. It reads the allows on the proxy's slices too, as systemd adds them. It
warns on an allow wider than one address in a private network or in a network sb-agent's rules
block, on a range with the VM's gateway in it with NAT, and on the gateway's own address with NAT
(the host). One address inside a network sb-agent's rules block also warns, as for a provider's API
there. It fails one that covers a whole private range, a network `agent-net detect` found (such as
this network's public address), all of a network or address sb-agent's rules block (such as your
router's IPv6 address, or one LAN address you block inside a private range), the gateway with
bridged networking or an unknown network mode (your router), or the gateway's NAT64 form. Each
kind of allow gets its own line. It also checks that the proxy blocks each network sb-agent's firewall blocks, in its NAT64
form too.

## More on the key

**Give the VM a key of its own,** in a project or workspace that only this VM uses, with a spending
limit. An agent can reach everything stored there. Limit the key where the provider allows:

- **Anthropic:** make a [workspace](https://platform.claude.com/docs/en/manage-claude/workspaces)
  for the VM, with a spend limit, and scope the key to it. A key that isn't scoped works in every
  workspace your account can use.
- **OpenAI:** make a
  [project](https://help.openai.com/en/articles/9186755-managing-your-work-in-the-api-platform-with-projects)
  for the VM, with a budget. Give the key
  [restricted permissions](https://help.openai.com/en/articles/8867743-assign-api-key-permissions),
  with None for what your tools don't use, such as Files and Fine-tuning. Leave it read access to
  Models: `llm-proxy test` lists them.
- **xAI:** limit the key to the
  [models and endpoints](https://docs.x.ai/developers/management-api-guide) your tools use, and give
  it a rate limit.
- **Google (Gemini):** make a project for the VM in Google AI Studio, and give it a
  [monthly spend cap](https://aistudio.google.com/docs/billing#project-spend-caps). Google calls the
  cap experimental, and says spending can go over it for about 10 minutes. Turn on billing for the
  project: without it, Google uses what you send to improve its products, and
  [people may read it](https://aistudio.google.com/docs/terms#data-use-unpaid). By default, a key
  made in AI Studio works only with the Gemini API.

**Keep it off the shared clipboard.** The clipboard is [shared by
default](network.md#turn-it-off-or-on), and code in the VM can read it, then and later
([why](network.md#clipboard-sharing)). So log sb-agent out of the desktop before you copy the key,
or turn sharing off. Clear the clipboard before sb-agent logs back in.

**To change a key later,** do the quick start's steps again: 1 to 4 for an API key, 1 to 5 for a
plan's token. For a plan's token, revoke the old one first. Logging out of all sessions after you
make the new one would end the new one too. The clipboard steps matter more then: by that time, agents have run in the VM, and
code they left there may read the clipboard. When you recreate the VM, its keys go with it. Revoke
them at the provider, and set new ones.

**To revoke a Claude plan's token,** log the VM's account out of all its sessions. On the host, sign
in to claude.ai with that account, go to Settings → Account, and click **Log Out**. This ends the
account's tokens from `claude setup-token`. It also signs the account out everywhere else
([Anthropic's help](https://support.claude.com/en/articles/10310342)). In the VM,
`llm-proxy test anthropic` then says the provider refused the key.

Until you revoke it, the token works for a year. An agent can't read it from the proxy, but one that
took over sb-admin or root could copy it. So make it only with the VM's separate account, and revoke
it when you recreate the VM.

## Commands

| Command | What it does |
|---|---|
| `llm-proxy status` | The service and each provider's address. With `sudo`, also which keys are set |
| `sudo llm-proxy set-key PROVIDER` | Saves a key for `anthropic`, `openai`, `xai` or `gemini`. For `anthropic`, an API key or a Claude plan's token |
| `sudo llm-proxy remove-key PROVIDER` | Removes a key from the proxy. Revoke it at the provider too |
| `llm-proxy test [PROVIDER]` | Asks each provider, through the proxy, whether it accepts the key |

| Provider | Base URL |
|---|---|
| Anthropic | `http://127.0.0.1:4141/anthropic` |
| OpenAI | `http://127.0.0.1:4141/openai/v1` |
| xAI | `http://127.0.0.1:4141/xai/v1` |
| Google (Gemini) | `http://127.0.0.1:4141/gemini` |

## Where things are

| What | Where |
|---|---|
| The command | `/usr/local/bin/llm-proxy` |
| The service | `sb-llm-proxy.service`, which runs nginx as `sb-llm-proxy` |
| Its config | `/usr/local/lib/sandbox-vm/llm-proxy.conf` and `llm-proxy-forward.conf` |
| The keys | `/etc/sb-llm-proxy/keys/`: `root:sb-llm-proxy`, mode 0750, each file 0640 |
| Its log | `sudo journalctl -t sb_llm_proxy` for requests, `sudo journalctl -u sb-llm-proxy` for the service. The log has no keys or request contents |

Ubuntu's own `nginx.service` is masked, because it would listen on port 80 of every address.

## If something goes wrong

| What you see | What it means |
|---|---|
| `The LLM proxy has no anthropic key` | No key is set: `sudo llm-proxy set-key anthropic` |
| `the provider refused the key` | The key is wrong or revoked. For OpenAI, it may also lack read access to Models, which the test asks for. For Gemini, it may be limited to other IP addresses, or be less than a minute old. A key that is out of credit may still pass the test, as listing models costs nothing |
| `the proxy couldn't reach the provider` | Check the VM's DNS and network. If the provider's certificate can't be verified, the proxy refuses to send the key |
| `the proxy didn't answer` | `sudo systemctl status sb-llm-proxy` |
| `rate_limit_error` from Anthropic, in an app other than Claude Code | The proxy may hold a Claude plan's token, which works only with Claude Code. Use an API key for other apps |
| The log shows Claude Code's `HEAD /anthropic/api/hello` with 404, and maybe one early `POST /v1/messages` with 429 | Normal with a Claude plan's token. `/api/hello` is Claude Code's startup check. It's outside `/v1/`, so the proxy doesn't forward it. Claude Code shows no warning for either, and its later requests get 200 |
| `never forwards a Gemini call that gives access to others` | The call makes a token that works outside the VM, or shares a model or corpus with other accounts. [Why it's refused](#what-it-protects) |
| A tool still asks you to log in | It's not using the proxy. Check its settings in [quick start step 5](#quick-start) |

`verify-vm` checks that the proxy is running in its sandbox, listens only on `127.0.0.1`, refuses other host names
and web pages from outside the VM, and keeps its keys private. It also checks where core dumps go,
and fails if they go to apport.

## Run it on the host instead

The proxy is in the VM because that works with no setup on your host. Running it on the host can be
more secure, for the same reason as
[firewall rules on the host](linux-host.md#filter-the-vms-traffic-on-the-host): it's out of the
VM's reach.

- **What you gain:** the keys aren't in the VM at all. An agent that takes over sb-admin, or root,
  gets the VM's firewall and everything else in the VM, but not your keys.
- **What you pay:** a service on your host that a hostile VM can reach, so a bug in it is a way out
  of the VM. In the VM, the same bug reaches the `sb-llm-proxy` account. That account has the keys
  and the internet. It has no sudo, and it can't reach the networks sb-agent's firewall blocks
  ([which](#what-the-proxy-can-reach)).

To do it, run the same nginx config on the host:

1. Copy `vm/llm-proxy.conf` and `vm/llm-proxy-forward.conf`, and change their paths to folders of
   your own. On a Mac, also change `proxy_ssl_trusted_certificate` to `/etc/ssl/cert.pem`, and
   `access_log` to a file of your own. A Mac has no `/etc/ssl/certs/ca-certificates.crt` or
   `/dev/log`, so `nginx -t` fails without these.
2. Change `listen` to the host's address on the VM's network, never every interface: usually
   `192.168.122.1` on Linux and `192.168.64.1` on a Mac. Put the same address and port in the
   `$llm_wrong_host` map, in place of `127.0.0.1:4141` and `localhost:4141`. On Linux, that address
   is there while libvirt's `default` network is up, usually from boot. On a Mac, it exists only
   while a VM is running, so start the proxy after the VM.
3. Change `resolver` to a DNS server the host can use.
4. Run nginx as an account of its own, not as yourself and not as root.
5. Make the key files the config includes, one for each provider, in a folder only root and that
   account can open (mode 0750, group set to that account), and point the `include` lines for them
   in `llm-proxy.conf` at that folder. Each file is owned by root, with group set to that account
   and mode 0640, and holds one line: `set $llm_key "YOUR_KEY";`, or `set $llm_key "";` for a
   provider you don't use. `nginx -t` fails while one is missing. Reload nginx after you change one.
6. In the VM, as sb-admin, open that one port to sb-agent, and use that address in each tool's base
   URL:

   ```sh
   sudo agent-net allow 192.168.122.1:4141
   ```

7. On the host, allow only the VM to reach that port. This repo gives no host rule for that, on
   Linux or a Mac, so set one up in your host's own firewall.

The other VMs on that network can reach it too. [Keep API keys on the
host](firewall.md#keep-api-keys-on-the-host) has more on opening a host service.

## Why nginx

The job here is small: add a key and pass the request on. So the proxy should be small too, because
it reads requests from an agent you can't trust. These were looked at in November 2026:

| Option | Why not |
|---|---|
| [Gatehouse](https://github.com/trmlabs/trm-gatehouse) (TRM Labs) | It calls itself pre-release, "Not yet recommended for production". It has no release to install, and expects HashiCorp Vault |
| [Gatehouse](https://github.com/bshandley/gatehouse) (bshandley) | A secrets vault that agents call through its own tools, not a proxy for these apps |
| [Agent Vault](https://github.com/Infisical/agent-vault) | Its README says it's no longer recommended, and to run it on a different machine from the agents |
| [Bifrost](https://docs.getbifrost.ai/quickstart/gateway/setting-up) | Budgets and a dashboard, but its admin API shares the port the agent uses, and a fresh install has no password |
| [LiteLLM](https://github.com/BerriAI/litellm) | Budgets and per-tool keys, but much more code, and its PyPI releases [were hijacked in March 2026](https://heise.de/-11224139) |

nginx gives up budgets, per-tool keys and a dashboard. In return it has no admin port or database
for an agent to reach, it comes from Ubuntu's signed packages for amd64 and arm64, and Ubuntu
updates it. Ubuntu's package restarts only its own nginx service, which is masked here, so
`llm-proxy install` adds an apt hook (`/etc/apt/apt.conf.d/80sb-llm-proxy`): after any package
change, it restarts the proxy if the change replaced nginx or a library the running proxy uses,
such as OpenSSL. Set spending
limits at each provider.
