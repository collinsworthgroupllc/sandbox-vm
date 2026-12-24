# Claude Code and the Claude desktop app

`--claude` installs both, for sb-agent only.

| Tool | Where | How it updates |
|---|---|---|
| Claude Code | `~/.local/bin/claude`, at sb-agent's login | By itself, in the background |
| The Claude desktop app, in beta | System package `claude-desktop`, during the install | As sb-admin: `sudo apt update && sudo apt upgrade` |

The app comes from Anthropic's signed apt repository, and is ~180 MB to download and ~640 MB
installed, plus QEMU for Cowork ([where the tools come from](tools.md#where-the-tools-come-from)).

## Sign in

Sign in in one of the [two ways](sign-in.md), as sb-agent:

- **An API key or a Claude plan's token, through the LLM proxy.** sb-agent can't read either. For
  Claude Code on a plan, the token costs less ([steps](llm-proxy.md#claude-code-on-a-claude-plan)).
  See [below](#use-the-llm-proxy).
- **A login to a separate account,** made with a Google account just for the VM, and paid just in
  time ([how](sign-in.md#way-2-a-login-to-a-separate-account)). Run `claude`, or start **Claude**
  from the panel icon, the applications menu or `claude-desktop`. An agent can read this login.
  The Claude app can't use the proxy with a login or a plan's token, so it needs this way or an
  API key.

Turn on Claude Code's sandbox with `/sandbox`.

## Use the LLM proxy

The [proxy's quick start](llm-proxy.md#quick-start) has the steps, and the settings for Claude Code
and the Claude app.

- **Claude Code** then bills the API key, or the plan whose token the proxy holds
  ([Anthropic's docs](https://code.claude.com/docs/en/llm-gateway-connect)). Run `/status` to see
  the base URL and credential it's using.
- **The Claude app** doesn't read Claude Code's settings, so it has a gateway setting of its own
  ([Anthropic's docs](https://claude.com/docs/third-party/claude-desktop/gateway)). With a gateway,
  the app doesn't offer Anthropic's cloud environments or Remote Control.

Claude Code can also call Google's Gemini API through the proxy
([steps](llm-proxy.md#let-an-agent-use-the-gemini-api)).

## Cowork

The Claude app's Cowork mode runs its work in a VM of its own, with QEMU and KVM, so it needs
`/dev/kvm` in this VM. That takes
[nested virtualization](linux-host.md#turn-on-nested-virtualization), and sb-agent is already in the
`kvm` group ([what that opens](linux-host.md#what-it-opens-to-agents)). A Mac's VM has no
`/dev/kvm`, so expect Cowork to say it needs KVM there. If it reports something else, see
[Anthropic's docs](https://code.claude.com/docs/en/desktop-linux#cowork-isnt-available).
