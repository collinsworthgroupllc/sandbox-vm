# How the parts fit together

Two diagrams: what can reach what, and how code gets from the VM to your git hosting. Solid green
lines are allowed. Dashed red lines are blocked. The table and the list under them say the same in
words.

## What can reach what

![What can reach what: your networks, your host, the VM and the public internet](images/what-can-reach-what.svg)

| From | To | Allowed? | How |
|---|---|---|---|
| sb-agent | The public internet | Yes | Agents and packages need it. What they send there isn't limited |
| sb-agent | Your LAN, router, host and the private networks on your VPN | **No** | [Its firewall](firewall.md#what-it-blocks-by-default-and-why), from the first boot. It covers its containers and emulators too |
| sb-agent | The LLM proxy | Yes | On `127.0.0.1` only. Tools send a placeholder |
| sb-agent | The real API keys and Claude plan token | **No** | [Only root and the proxy](llm-proxy.md#what-it-protects) can read them |
| sb-agent | sudo | **No** | It has no sudo ([how](how-it-works.md#sb-agent-cant-become-sb-admin-or-root)) |
| The LLM proxy | Its providers' APIs | Yes | Over HTTPS, with their certificates checked ([which providers](llm-proxy.md#what-it-protects)) |
| The LLM proxy | Anything else | **No** | It has no other destination in its config, and its service can't reach [the networks sb-agent's firewall blocks](llm-proxy.md#what-the-proxy-can-reach) |
| sb-admin | Everything | Yes | [It isn't filtered](firewall.md#sb-admin-is-never-filtered), so never run agents as sb-admin |
| Your host | Your networks | Yes | It's on them |
| Your host | The VM | Yes | SSH, with your key. Password logins are off |
| sb-agent | Your host, by SSH | **No** | Its firewall blocks your host's address, and sandbox-git's connections all [start on the host](git-sync.md#what-sandbox-git-protects-against) |
| The VM | Your host's files | **No** | The VM shares no folders with your host |
| The VM | Your host's screen and keys | **No** | [Its desktop is separate](how-it-works.md#the-vm-cant-see-your-hosts-screen). It gets what you type only while its window has focus |
| The VM and your host | The clipboard | Yes, by default | [Turn it off](network.md#turn-it-off-or-on) if you copy secrets on the host |
| The VM | Your host's microphone | Yes, by default | While the VM's window is open. Nothing in the VM asks you first. [Mute it or turn sound off](network.md#sound-and-the-microphone) |

The firewall and the proxy's keys are both in the VM, so root in the VM can reach them.
[Rules](linux-host.md#filter-the-vms-traffic-on-the-host) and
[a proxy](llm-proxy.md#run-it-on-the-host-instead) on the host are out of the VM's reach. A bug in
the VM or the hypervisor can also break these lines ([more](risks.md#even-a-vm-isnt-absolute)).
Each protection, with its limits, is in
[what protects you, by threat](risks.md#what-protects-you-by-threat).

## From your repo to GitHub, through quarantine

Code from the VM waits in quarantine on your host until you've read it. Only you can move it on.

![From your repo to GitHub, through quarantine, in numbered steps](images/repo-to-github.svg)

0. **You clone** your repo and check out a branch on the host, as usual.
1. **init** runs once per repo. It adds a remote named `sandbox`, and copies your branch into the
   VM. That remote takes no tags, and `git fetch --all` skips it. A plain `git fetch` or `git pull`
   from it still works, but skips the scans ([plain git](git-sync.md#how-it-takes-effect)).
2. **fetch** brings the agent's commits to your host over SSH. git checks every object, and
   malformed ones stop the fetch. The commits go to `refs/sandbox-git/vm/`, out of your branches.
3. **A raw copy** of the files goes to a temp folder. Nothing is checked out, so no filter or hook
   from the repo runs. The VM's ignore files and scanner settings are kept apart: no scanner
   obeys them, and gitleaks still reads them for secrets.
4. **The scanners** run on that copy, on the host, where the agent can't change them. Then
   `sandbox/BRANCH` moves to that commit, and `refs/sandbox-git/scanned/` keeps it for
   `sandbox-git diff`. If fetch fails first, neither moves.
5. **The report** lists what they found, and any flagged changes.
6. **You merge** the commit fetch names, after reading the report and `sandbox-git diff`. Merge that
   commit, not `sandbox/BRANCH`, which could move to something nobody scanned.
7. **You push** to your git hosting from the host. The VM never gets credentials for it.
8. **sandbox-git push** sends your commits back to the VM, and the agent carries on.
9. **You pull** other people's changes to the host with `git pull origin`. Step 8 then takes them to
   the VM.

The scans catch mistakes and the obvious, so read the diff ([what they can't
catch](vulnerability-scanning.md#what-the-scans-cant-catch)). [docs/git-sync.md](git-sync.md) has
the commands in full.
