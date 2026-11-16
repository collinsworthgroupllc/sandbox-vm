# Grok Build

`--grok` installs Grok Build, xAI's coding agent CLI, for sb-agent, at its login, in `~/.grok`,
with `grok` linked in `~/.local/bin`. It updates itself. xAI has no desktop app for it.

## Sign in

Sign in in one of the [two ways](sign-in.md), as sb-agent:

- **The LLM proxy, with an API key.** sb-agent can't read the key. See
  [below](#use-the-llm-proxy).
- **A login to a separate account,** paid just in time
  ([how](sign-in.md#way-2-a-login-to-a-separate-account)). Run `grok` in a project. It signs in
  through the browser (or `grok login --device-auth`). An agent can read this login.

## Use the LLM proxy

The [proxy's quick start](llm-proxy.md#quick-start) has the steps and the settings. They go in
`~/.profile`, not `~/.bashrc`. The desktop session reads `~/.profile` at login, so grok gets them
in a terminal and when an editor starts it (for ACP). In `~/.bashrc`, they would reach only
terminals. They come from [xAI's settings reference](https://docs.x.ai/build/settings/reference).
