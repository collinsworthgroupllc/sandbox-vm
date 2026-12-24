# Maintaining this repo

Jobs that come up now and then, for people changing this repo. For the checks to run on every
change, see [CONTRIBUTING.md](../CONTRIBUTING.md).

## Check a change in a real VM

`tests/check.sh` covers the code, but it runs only parts of verify-vm, with stand-in commands.
verify-vm runs as a whole only in a real VM, in step 4. These steps cover what only a real VM shows.
Do them on each kind of host you have: Linux, an Intel Mac, an Apple silicon Mac.

1. **On the host,** from a clean checkout of that commit: run `tests/check.sh`, then
   `tests/test-fetch.sh --real`, which runs your real scanners against a stand-in VM.
2. **Build two VMs:** one with the defaults, and one with `--android --claude`. Apple silicon
   refuses `--android`, so there the second has `--claude` only. Run each command with `--dry-run`
   first. Build a third with `--no-sound` once on Linux and once on a Mac.
3. **Log in to each VM at its window:** sb-admin first, then sb-agent. Let each one's setup finish.
4. **From the host, for each VM:** run `./setup.sh --verify NAME`, which runs verify-vm as both
   accounts. Type sb-admin's password when sudo asks, for the checks that need root. Then run
   `tests/test-fetch.sh --vm NAME`. Both must end without a FAIL.
5. **Check by hand what no script can:**
   - **The microphone.** In sb-agent's desktop, run `arecord -d 3 -f cd /dev/null` while you watch
     the host's recording indicator ([what to look for](network.md#sound-and-the-microphone)). On a
     Mac, macOS asks before UTM can use the microphone.
   - **No sound card.** In the `--no-sound` VM, `arecord -l` lists no card.
   - **Android** (not on Apple silicon). In the `--android` VM, the install's output lists the
     licenses it accepted. On the host, `./setup.sh --verify NAME --emulators` starts the
     `pixel8` and `wear` emulators. An Intel Mac has none to start.
   - **su-rs.** As sb-agent, `su-rs sb-admin` stops with "Permission denied". verify-vm checks the
     file's mode; this checks what it does.
   - **The LLM proxy.** As sb-admin, `sudo llm-proxy set-key anthropic` with a made-up key such as
     `sk-test`. Then `llm-proxy test anthropic` says "the provider refused the key (401)": the proxy
     found the provider, checked its certificate and passed the request on. Then set a real key or a
     [Claude plan's token](llm-proxy.md#claude-code-on-a-claude-plan), and
     `llm-proxy test anthropic` says the provider accepts it. As sb-agent, make one call through the
     proxy from each AI tool you use ([links](llm-proxy.md#what-it-supports)). Then, as sb-admin,
     `journalctl -t sb_llm_proxy` shows each call with 200
     ([what else is normal](llm-proxy.md#if-something-goes-wrong)). verify-vm
     checks the rest: the service, its address, that it refuses other host names and outside web
     pages, and where core dumps go.
6. **Delete the test VMs:** `./setup.sh --remove NAME`.

## Bump a tool version

These versions are set at the top of the scripts in `vm/`, for new VMs:

- `dev-tools-user.sh`: `NVM_VERSION` and `NODE_VERSION` (`"lts/*"`).
- `dev-tools-android.sh`: `JAVA_VERSION` (a major version or an SDKMAN id), `JAVA_VENDOR`,
  `ANDROID_CMDLINE_TOOLS_BUILD` and `ANDROID_STUDIO_URL` (both used once, for the first install;
  the command-line tools only install the SDK's own, unpinned `cmdline-tools;latest`),
  and `AVDS`. `verify-vm` checks for Java 21, and for the `pixel8` and `wear` emulators by name.
- `dev-tools-system.sh`: `CLAUDE_KEY_FPR`, if Anthropic publishes a new signing key for the Claude
  desktop app's apt repository. Until it's changed, new VMs skip that app, with a warning.

Update a tool's checksum whenever you change its version
([which are pinned](tools.md#where-the-tools-come-from)).

## Add a provider to the LLM proxy

- **`vm/llm-proxy.conf`:** a `location` like the others, with the provider's host and how it takes
  its key: `$llm_x_api_key` or `$llm_x_goog_api_key` for its own header, `$llm_bearer` for
  `Authorization`. Set the ones it doesn't use to `""`. If its ordinary keys can change account
  settings or give others access, a `location` that refuses those paths, as for Anthropic's Admin API
  and Gemini's tokens. Check whether it takes a key in the URL too, as Gemini does.
- **`vm/llm-proxy`:** the provider in `PROVIDERS`. The commands and their messages take the list
  from there, and `tests/test_llm_proxy.py` checks that each provider in it has a `location`.
- **`tests/test_llm_proxy.py`:** the provider's name, and its host in the test certificate.
- **`docs/llm-proxy.md`:** the provider, and which tools use it. Its host also goes in
  [network.md](network.md)'s list of services.

The tests run the real config only where `nginx` is installed. Run them with it once after any
change to `vm/llm-proxy.conf`.

## Change a diagram

The diagrams in [docs/architecture.md](architecture.md) are SVG files in `docs/images/`. They're
text, so a change of wording is a change to a `<text>` line. The shapes are placed by hand, so that
no two lines cross. Keep it that way. Each file's `<style>` has its light and dark colors.

## Add a tool set

Say the new tool installs in sb-agent's home, like Grok, and its setting is `GEMINI`. Its option
must then be `--gemini`: setup.sh turns an option into its setting by uppercasing it. Name its script
`dev-tools-gemini.sh`, since `verify-vm`'s hints assume that name. Change these files:

1. **`vm/dev-tools-gemini.sh`:** start from `dev-tools-grok.sh`. It sources `tool-set-lib.sh`, whose
   helpers do the shared parts. Keep `require_sb_agent` (for an AI agent). Install in `~` without
   sudo, and make the script safe to rerun. Use `bashrc_block` for anything in `~/.bashrc`: it keeps
   SDKMAN's block last, and a symlinked `~/.bashrc` stays one. To remove a block, use
   `bashrc_drop_block`. At the end, call `record_stamp`. Apt packages it needs go in `PACKAGES` in
   `dev-tools-system.sh`, since sb-agent has no sudo.
2. **`vm/dev-tools.conf`:** a `GEMINI=false` line (not commented out), with a comment above it
   saying what it installs.
3. **`vm/install-into-target.sh`:** a `MANIFEST` line:
   `0755  dev-tools-gemini.sh  /usr/local/lib/sandbox-vm/dev-tools-gemini.sh`.
4. **`vm/firstrun/sb-agent.sh`:** a `GEMINI=false` default, an `if [ "$GEMINI" = "true" ]` that adds
   the script to `SCRIPTS`, and its title in `describe()`: the same title as in step 5.
5. **`host/common.sh`:** a line in `TOOL_SET_TABLE`, e.g.
   `"GEMINI|Gemini CLI||Google's Gemini CLI"`. That's the setting, the title of what sb-agent's login
   installs, the system app (none here) and the `--help` text. setup.sh builds the option, `--help`,
   the titles and render-seed.py's list of tool sets from it. If the tool has no arm64 Linux build,
   also add a case in `no_arm64_build` (`host/common/options.sh`).
6. **`vm/verify-vm.sh`:**
   - A `GEMINI=false` default, and `GEMINI` in the `read_conf` list.
   - The script in `INSTALLED_PROGRAMS` and `check_stamps`.
   - A check in `check_dev_tools` with the same title, e.g. `check_cli GEMINI "Gemini CLI" gemini`.
   - For an agent, its paths in `check_no_agents_for_admin`. If its sandbox uses bubblewrap, add
     the setting to the `bwrap` check in `check_dev_tools`.
7. **Docs:** `vm.conf.example`, the README's table, [tools.md](tools.md), [options.md](options.md), and the
   script list in [how-it-works.md](how-it-works.md).
8. **`host/sandbox-git/export.py`:** the folder the tool reads a project's settings from (`.gemini`),
   in the "editor, shell and AI-tool settings" entry of `CATEGORIES`, if it isn't there yet. Then
   the setting and that folder in `folders` in `tests/test_export.py`'s
   `test_every_tool_set_has_its_project_settings_flagged`, which fails until you add them.

`tests/test-tool-sets.sh` fails if the titles in steps 4, 5 and 6 differ, or if `dev-tools.conf` or
`vm.conf.example` has no line for the setting.

A desktop app that comes as a .deb with its own apt repository, like VS Code, needs no script of
its own. Make these changes instead:

- **`vm/dev-tools-system.sh`:** an `AI_APPS` entry (the setting, the package and its `/usr/bin`
  command), its download URLs for amd64 and arm64 in `app_url`, and a `=false` default in `main()`.
  The app is then restricted to sb-agent and hidden from sb-admin's menu, like the others. Its
  Chromium sandbox must work on Ubuntu (an AppArmor profile or a setuid `chrome-sandbox`).
- **`vm/firstrun/sb-agent.sh`:** a `=false` default, and the app in the list at the end that notes
  a missing app.
- **`vm/verify-vm.sh`:** a `=false` default, the setting in the `read_conf` list, and an entry in
  `check_ai_apps`' list: the setting, the package, its apt repository's file name in
  `/etc/apt/sources.list.d/` (without `.sources` or `.list`), its `/usr/bin` commands and its name.
- **Steps 2, 5, 7 and 8 above.** In step 5, the app's name goes in the third field, and the second
  stays empty, as in VS Code's line.

Then check your changes with `./setup.sh --dry-run --gemini`. It renders and checks the seed, and
`render-seed.py` stops if a tool set has no line in `dev-tools.conf` or a file in `vm/` isn't in
the `MANIFEST`.

## When Xubuntu ships an arm64 ISO

On Apple silicon (ARM), every real run checks whether cdimage has
`https://cdimage.ubuntu.com/xubuntu/releases/VERSION/release/xubuntu-VERSION-desktop-arm64.iso`.
When it does, setup.sh warns:

```
[!] Xubuntu now publishes an arm64 ISO — see docs/maintaining.md, "When Xubuntu ships an arm64 ISO".
```

To switch:

1. Check that the new ISO's `casper/install-sources.yaml` lists the source id
   `xubuntu-desktop`: `SOURCE_ID` below goes into `vm/user-data`'s `source: id`.
2. In `host/common/ubuntu-iso.sh`, function `release_source`, make the `aarch64)` case like the
   `x86_64)` one, with `arm64` as the ISO's architecture:

   ```sh
         aarch64)
           RELEASES_URL="$CDIMAGE/xubuntu/releases"; ISO_PREFIX=xubuntu; ISO_ARCH=arm64
           SWITCH_TO_XUBUNTU=false; SOURCE_ID=xubuntu-desktop
           ;;
   ```

3. Optionally delete the block from `# @SWITCH_TO_XUBUNTU_BEGIN@` to `# @SWITCH_TO_XUBUNTU_END@` in
   `vm/user-data`: no VM uses it any more. Keep the `SWITCH_TO_XUBUNTU` setting itself;
   `host/common/render-seed.py` requires it.
4. In `host/mac/create.sh`, take "(the switch to Xubuntu downloads it, so it takes a while)" out of
   the Apple silicon (ARM) text in `backend_next_steps`. If the arm64 live desktop, like the amd64
   one, shows an install icon instead of opening the installer, give Apple silicon (ARM) the Intel
   text in both `backend_summary` (`host/mac/summary.sh`) and `backend_next_steps`. Both choose
   their text by `GUEST_ARCH`.
5. On an Apple silicon (ARM) Mac, run `./setup.sh --dry-run`. The summary's System line should read
   `Xubuntu VERSION (xubuntu-desktop) for aarch64, from xubuntu-VERSION-desktop-arm64.iso`,
   without "switched to Xubuntu during the install".
6. Update the docs that describe the switch:
   [docs/mac-host.md](mac-host.md#apple-silicon-arm-and-intel), the release table in
   [docs/options.md](options.md#pick-the-ubuntu-release), the Mac part of the README's
   [step 4](setup.md#4-create-the-vm) ("Apple silicon (ARM) takes longer"), the install source and
   the late-commands table (the "(aarch64)" row and the command count) in
   [docs/how-it-works.md](how-it-works.md#the-autoinstall-config).

Apple silicon (ARM) then installs from its Xubuntu ISO as Intel does: it no longer downloads Xubuntu
during the install. `--android` stays refused. The warning stops: setup.sh checks only while `SWITCH_TO_XUBUNTU` is
`true`.

## How the committed blobs in host/mac/ were produced

**`host/mac/template.plist`** is a verbatim copy of the `config.plist` of a working VM made in UTM's
New VM wizard: QEMU backend, aarch64/`virt`, 4 GiB memory, 4 CPUs, one VirtIO disk and an ISO on a
USB CD. Templates written any other way kept hitting UTM schema rejections. `mac_render_plist`
(`host/mac/create.sh`, which runs `host/mac/render-plist.py`) rewrites only these keys:

| Key | Set to |
|---|---|
| `Information.Name`, `Information.UUID`, `Information.Notes` | the VM's name, a new UUID, setup.sh's notes |
| `System.CPUCount`, `System.MemorySize` | `--cpus`, `--memory` (MiB) |
| `System.Architecture`, `System.Target` | `aarch64`/`virt` or `x86_64`/`q35`; UTM picks the matching UEFI firmware from these |
| `Network[].Mode`, `MacAddress`, `BridgeInterface` | `Shared` or `Bridged`, a random MAC, the bridge interface (left out to let UTM pick) |
| `Sharing.ClipboardSharing` | `true`, or `false` with `--no-clipboard` |
| `Sound` | the template's, or empty with `--no-sound` |
| `Drive` | `disk.qcow2` (VirtIO), `ubuntu.iso` and `seed.iso` (USB CDs) |
| `QEMU.AdditionalArguments` | empty |

Everything else, such as the display, the hypervisor and UEFI boot, comes from the template.
To regenerate it, make a VM the same way in UTM's wizard (QEMU, not Apple Virtualization), copy its
bundle's `config.plist` to `host/mac/template.plist`, and run `./setup.sh --dry-run`, which renders
the template and checks it with `plutil -lint`.

**`host/mac/empty-disk.qcow2`** (197,248 bytes, 40 GiB virtual size) is the empty disk of a
throwaway VM made through UTM's AppleScript interface:

```
osascript <<'EOF'
tell application "UTM"
    make new virtual machine with properties {backend:qemu, ¬
        configuration:{name:"EmptyDiskDonor", architecture:"aarch64", ¬
        machine:"virt", memory:1024, cpu cores:1, hypervisor:true, ¬
        uefi:true, drives:{{guest size:40960}}}}
end tell
EOF
```

The donor bundle's `Data/<uuid>.qcow2` was copied into the repo, now as
`host/mac/empty-disk.qcow2`, and the donor VM was deleted with `utmctl delete`.
`mac_make_disk` (`host/mac/create.sh`, which runs `host/mac/make-disk.py`) writes each VM's
`Data/disk.qcow2` from it, with the virtual size
and the L1 table's length set for `--disk`. The result is what `qemu-img create -f qcow2 FILE SIZE`
writes, except for the informational feature-name table in the header. One 64 KiB L1 cluster maps up
to 4 TiB, which is why `--disk` is capped at 4096 GiB. `mac_make_disk` refuses a file that isn't a
plain, empty qcow2 v3 image ending in its L1 table.

setup.sh never runs `osascript`: it drives UTM only with utmctl and `open`. Regenerate these files
only if UTM changes its bundle format.
