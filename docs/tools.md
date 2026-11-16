# Tools in the VM

To pick tool sets when you create a VM, see [step 3 of the setup](setup.md#3-choose-options).

In the VM, the scripts named below are in `/usr/local/lib/sandbox-vm/`, and the `dev-tools-*.sh`
scripts are safe to rerun. `sb-firstrun`, `verify-vm` and `agent-net` are commands. Below, `~` means
sb-agent's home.

## What every VM gets

| What | Installed by | When |
|---|---|---|
| Xubuntu's full desktop: LibreOffice, Firefox, Atril (PDF), Ristretto (images), GIMP, Mousepad (text editor), MATE Calculator, the Snap Store and more, without Thunderbird, whoopsie or apport | the installer | during the install |
| git, curl, wget, zip, unzip, tar, jq, tree, htop | `dev-tools-system.sh`, as root | during the VM's install |
| Network tools: `netstat`, `ifconfig`, `route`, `ip`, `ss`, `nc`, `telnet`, `dig`, `nslookup`, `host`, `ping`, `traceroute`, `mtr`, `whois`, `tcpdump`, `nmap` | `dev-tools-system.sh` | during the install |
| Containers: rootless Podman, `docker` (podman-docker), `docker compose` (docker-compose-v2), Buildah, Skopeo | `dev-tools-system.sh` | during the install |
| What the agents' sandboxes need: bubblewrap, socat, an AppArmor profile for `bwrap` | `system-setup.sh` | during the install |
| nvm and Node.js LTS (in `~/.nvm`), Podman's Docker API socket | `dev-tools-user.sh`, as sb-agent | sb-agent's first desktop login |
| Google Chrome, for both accounts | `firstrun/sb-admin.sh`, as sb-admin with sudo | sb-admin's first desktop login |

**Node.js** comes from nvm only. `dev-tools-user.sh` installs nvm v0.40.8 and makes the newest LTS
the default. For other versions, use nvm as sb-agent (`nvm install 22`, a project's `.nvmrc`).

**Containers** run rootless as sb-agent, and sb-agent's firewall applies to them. `docker` runs
Podman. Docker API clients (`docker compose`, IDE plugins, Testcontainers) reach Podman's socket
through `DOCKER_HOST=unix://$XDG_RUNTIME_DIR/podman/podman.sock`. podman-docker's
`/etc/profile.d/podman-docker.sh` sets it for every desktop session and login shell, so apps started
from the menu get it too. `dev-tools-user.sh` sets the same in `~/.bashrc`. `verify-vm` checks both.

**The desktop** is Xubuntu's full install, so LibreOffice and Firefox are there from the start. Open
documents you don't trust as sb-agent, because the firewall doesn't apply to sb-admin. Three things
are taken out. whoopsie goes because it sends crash reports to Canonical, and a crash in this VM can
hold secrets from memory. apport goes because it saves a crashed program's memory to `/var/crash`,
even the [LLM proxy's](llm-proxy.md#what-it-protects), which holds your API keys. Thunderbird goes
because this VM isn't meant for mail. Its snap needs snapd, which doesn't run during the install, so
sb-admin's first login removes it.

**Google Chrome** comes from Google's .deb for the VM's CPU (amd64 or arm64), which adds Google's apt
repository. sb-agent signs in to the AI tools in a browser, so log in as sb-admin first
([step 5 of the setup](setup.md#5-log-in-as-sb-admin-then-as-sb-agent)).

**The agents' own sandboxes.** Claude Code's sandbox (`/sandbox` in `claude`) uses bubblewrap and
socat, Codex's uses bubblewrap, and Grok's optional one (`grok --sandbox workspace`) uses Landlock
and bubblewrap. `system-setup.sh` sets up AppArmor so bubblewrap works
([how-it-works.md](how-it-works.md#apparmor-and-bubblewrap)), and `verify-vm` checks it.

## The optional tool sets

Each one is off unless you give its option to setup.sh (or set `NAME=true` in a
[`--config` file](options.md#use-a-config-file)).

| Option | Installs | Where | Installed by |
|---|---|---|---|
| `--claude` | Claude Code | `~/.local/bin/claude`, `~/.local/share/claude` | `dev-tools-claude.sh`, at sb-agent's login |
| | the Claude desktop app, in beta (package `claude-desktop`: ~180 MB download, ~640 MB installed, plus QEMU for its Cowork mode) | system package, `/usr/bin/claude-desktop` | `dev-tools-system.sh`, during the install |
| `--codex` | OpenAI's Codex CLI | `~/.local/bin/codex`, releases in `~/.codex/packages` | `dev-tools-codex.sh`, at sb-agent's login |
| | the ChatGPT desktop app, which has the Codex app (package `chatgpt`: ~500 MB download, ~1.6 GB installed) | system package, `/usr/bin/chatgpt` | `dev-tools-system.sh`, during the install |
| `--grok` | Grok Build, xAI's coding agent CLI. There's no desktop app: xAI hasn't released one as of October 2026 (the "Grok Build Desktop" apps around are unofficial) | `~/.grok`, with `grok` also linked in `~/.local/bin` | `dev-tools-grok.sh`, at sb-agent's login |
| `--vscode` | Visual Studio Code (package `code`) | system package, `/usr/bin/code` | `dev-tools-system.sh`, during the install |
| `--cursor` | Cursor, the AI code editor (package `cursor`) | system package, `/usr/bin/cursor` | `dev-tools-system.sh`, during the install |
| `--jetbrains` | JetBrains Toolbox. Install WebStorm and other JetBrains IDEs from its window | `~/.local/share/JetBrains/toolbox-setup`; IDEs in `~/.local/share/JetBrains/Toolbox/apps` | `dev-tools-jetbrains.sh`, at sb-agent's login |
| `--android` | SDKMAN and Java 21 (Eclipse Temurin), the Android SDK, Android Studio, and the `pixel8` and `wear` emulators | `~/.sdkman`, `~/Android/Sdk`, `~/.local/share/android-studio` | `dev-tools-android.sh`, at sb-agent's login |

Every tool set but Android has an official arm64 Linux build, so it works on every platform. For
Android, see [android.md](android.md). `--android` accepts Google's Android SDK licenses for you
([which](android.md#googles-licenses)).

Most of the scripts that run at sb-agent's login add `PATH` and other settings to `~/.bashrc`,
between `# >>> sb dev-tools ... >>>` markers. Open a new terminal after they finish. Then, as
sb-agent, signed in one of the [two ways](sign-in.md):

- **Claude Code and the Claude app:** see [claude.md](claude.md).
- **Codex and the ChatGPT app:** see [codex.md](codex.md).
- **Grok:** see [grok.md](grok.md).
- **Cursor:** see [cursor.md](cursor.md).
- **JetBrains:** install WebStorm (or other IDEs) from the Toolbox window.
- **Android:** run Android Studio's first-run wizard and choose the existing SDK in `~/Android/Sdk`.
- **VS Code:** start it from the applications menu, or with `code`.

To keep an API key from sb-agent, give it to the VM's [LLM proxy](llm-proxy.md).

`verify-vm`, run as sb-agent, checks each tool set that's on and prints SKIP for the others.

## Change the tool sets later

The VM keeps its choices in `/etc/sb-dev-tools.conf`, which belongs to root. It has one line per
set: `CLAUDE`, `CODEX`, `GROK`, `VSCODE`, `CURSOR`, `ANDROID` and `JETBRAINS`, each `=true` or
`=false`. To turn one on, as sb-admin:

```sh
sudo sed -i 's/^CURSOR=.*/CURSOR=true/' /etc/sb-dev-tools.conf     # or: sudo nano /etc/sb-dev-tools.conf
```

Then install it:

| Setting | To install it |
|---|---|
| `VSCODE`, `CURSOR` | As sb-admin: `sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh` |
| `GROK`, `JETBRAINS`, `ANDROID` | Log in as sb-agent at the desktop: a terminal opens and installs it ([how-it-works.md](how-it-works.md#5-the-first-logins)). If sb-agent is already logged in, run `sb-firstrun --in-terminal` in a terminal on its desktop, or the script itself, e.g. `/usr/local/lib/sandbox-vm/dev-tools-claude.sh` |
| `CLAUDE`, `CODEX` | Both: `dev-tools-system.sh` for the Claude or ChatGPT app, then sb-agent's login for the CLI |

If VS Code, Cursor, the ChatGPT app or the Claude app is missing, its download probably failed
during the install (log: `/var/log/sb-system-setup.log`). To retry, run `dev-tools-system.sh` as
above.

Turning a set off doesn't uninstall it, and an installed app stays restricted to sb-agent. To get
rid of one, or to change the tool sets from the host, [recreate the VM](../README.md#recreate-the-vm)
with the options you want.

## Update the tools

| Tool | How it updates |
|---|---|
| Claude Code (in the background), Grok Build, Firefox (snap) | By itself |
| Codex CLI | It offers updates when it starts; or run `codex update` |
| VS Code, Cursor, the ChatGPT app (with its Codex), the Claude app, Google Chrome, the apt packages | From their apt repositories. As sb-admin: `sudo apt update && sudo apt upgrade`. Rerunning `dev-tools-system.sh` also upgrades each of the four apps that's on |
| JetBrains Toolbox | By itself. Install and update the IDEs from its window |
| Android Studio | By itself. The command-line tools update from Android Studio |
| Java | Rerun `dev-tools-android.sh` as sb-agent: it installs the newest Java 21 build and makes it the default |
| Node.js | Rerun `dev-tools-user.sh` as sb-agent for the newest LTS, or use `nvm install` |
| nvm | Only when `NVM_VERSION` in `dev-tools-user.sh` changes |

To change a version these scripts pin, see
[docs/maintaining.md](maintaining.md#bump-a-tool-version). A VM you already have keeps the scripts it
was installed with; to give it a changed one, see
[how-it-works.md](how-it-works.md#8-update-the-scripts-in-an-existing-vm). Until sb-agent's next
login runs a changed `dev-tools-user.sh` or tool set script, `verify-vm` warns that it "changed
since its last run".

## Where the tools come from

Ubuntu's packages come from Ubuntu's signed repositories. setup.sh checks the installer ISO against
Ubuntu's signed `SHA256SUMS` ([options.md](options.md#pick-the-ubuntu-release)).

The Claude desktop app comes from Anthropic's signed apt repository. `dev-tools-system.sh` downloads
the signing key and uses it only if its fingerprint is the one Anthropic publishes. apt then checks
the package's signature, from the first install on.

Pinned downloads are checked against a SHA-256: nvm's installer (v0.40.8), Android Studio's first
install (it updates itself after that), and one release of the Android command-line tools, with the
checksums Google publishes. The command-line tools are only a bootstrap: they run once, from a temp
folder, to install the SDK's own `cmdline-tools;latest`, then they're deleted. What stays in the VM
comes unpinned, in the table below. The same holds for nvm: its installer fetches nvm itself by git
tag, and nothing checks that copy.

The rest are **checked only by HTTPS**. Apart from nvm, they're their vendors' latest builds, and
vendors publish no fixed checksum for "latest". So the VM trusts them and their servers, as any
install of these tools does:

| Download | Installed | Runs as |
|---|---|---|
| Google Chrome `.deb` | On every VM, at sb-admin's first login | root in the VM |
| nvm itself, fetched by its git tag | On every VM, at sb-agent's first login | sb-agent, in each of its shells |
| Node.js (the newest LTS), through nvm | On every VM, at sb-agent's first login | sb-agent |
| VS Code, Cursor and ChatGPT app `.deb`s | If you choose them | root in the VM |
| Claude Code, Codex, Grok and SDKMAN install scripts, JetBrains Toolbox | If you choose them (SDKMAN comes with `--android`) | sb-agent |
| The Android SDK's packages: `cmdline-tools;latest`, `platform-tools` (adb), and with KVM the `emulator` and two system images | With `--android` | sb-agent |
| Java 21 (Eclipse Temurin, its newest build), through SDKMAN | With `--android` | sb-agent |

Install scripts are saved to a file before they run, so a download that stops partway doesn't run.
nvm checks Node.js against the `SHASUMS256.txt` it gets from nodejs.org, over the same HTTPS.
`sdkmanager` checks each Android SDK package against a checksum in Google's package list, which it
also gets over HTTPS. SDKMAN checks Java against a checksum its own server sends with the download,
over the same HTTPS. If that server sends none, nothing is checked.
Each `.deb` adds its vendor's apt repository, and later updates come from there.

The VM limits what a tampered download can reach, but nothing here would detect one:

- **A tampered `.deb` runs as root in the VM.** It could remove sb-agent's firewall and reach your
  networks. That's another reason for
  [host-side rules](linux-host.md#filter-the-vms-traffic-on-the-host), which nothing in the VM can
  change.
- **A tampered install script runs as sb-agent.** It gets what sb-agent has: the repos in the VM,
  its AI-tool logins and the internet.

**Why the `.deb` apps don't use signed repositories from the start:** adding each vendor's repository
first, with its signing key kept in this repo, would protect the first install from a tampered
download server, though not from a compromised vendor build. It would also mean keeping up to four
keys current, with VM builds failing when a vendor changes one. For a disposable VM, that isn't
worth it for now.

## Android

What `--android` can do on each platform, and how to test on real phones and watches, is in
[android.md](android.md).

## How AI tools are kept to sb-agent

An agent running as sb-admin could take over the VM and reach your network
([sb-admin is never filtered](firewall.md#sb-admin-is-never-filtered)). So the AI tools are kept to
sb-agent in four ways:

- **The CLIs live in sb-agent's home.** Claude Code, the Codex CLI, Grok, JetBrains Toolbox and
  Android Studio install in `~`. Both homes are mode 0750, so sb-admin can't run them without sudo.
- **Their install scripts refuse other accounts.** `dev-tools-claude.sh`, `dev-tools-codex.sh`,
  `dev-tools-grok.sh`, `dev-tools-jetbrains.sh` and `dev-tools-android.sh` (JetBrains IDEs and
  Android Studio include AI agents too) stop with "Error: run this as sb-agent, not sb-admin." The
  login script that runs the tool sets, `firstrun/sb-agent.sh`, refuses every account but sb-agent.
- **The desktop apps are restricted with `dpkg-statoverride`.** VS Code, Cursor, the ChatGPT app
  and the Claude app are system packages: their vendors ship them for Linux as .deb packages, and
  their Chromium sandbox needs root to set up on Ubuntu. `dev-tools-system.sh` finds each app's
  folder: the folder right under `/usr/share`, `/usr/lib` or `/opt` that `/usr/bin/COMMAND` (or the
  command in its menu entry) leads to, if only that package owns it, e.g. `/usr/share/code`. It
  makes the folder `root:sb-agent` mode 0750, which dpkg keeps through upgrades, so only sb-agent
  and root can start the app, by any command that leads into the folder, such as the
  `/usr/bin/copilot` that VS Code installs.
- **The desktop apps are hidden from sb-admin's menu.** For each menu entry the package installs,
  `dev-tools-system.sh` writes a file with the same name in `/home/sb-admin/.local/share/applications/`
  that says `Hidden=true`.

`dev-tools-system.sh` restricts each of the four apps that's installed, even one that's turned
off, installed by hand, or only partly installed. To check:

```sh
dpkg-statoverride --list     # each app's folder: root sb-agent 750 FOLDER
verify-vm                    # as sb-admin: checks sb-admin can't run the apps, and they're hidden
```

What this doesn't stop:

- **Nothing stops sb-admin from installing an agent in its own home.** Don't. `verify-vm`, run as
  sb-admin, warns if it finds `~/.local/bin/claude`, `~/.local/share/claude`, `~/.local/bin/codex`,
  `~/.codex`, `~/.local/bin/grok` or `~/.grok` in sb-admin's home.
- **Adding another account to the sb-agent group** lets it into the apps' folders and sb-agent's
  home. `verify-vm` fails if the group has any member but sb-agent.
- **Deleting the sb-agent group breaks dpkg** while an override names it. Remove the override
  first: `sudo dpkg-statoverride --remove FOLDER`.
