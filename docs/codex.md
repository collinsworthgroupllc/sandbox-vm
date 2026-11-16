# Codex and the ChatGPT desktop app

`--codex` installs both, for sb-agent only.

| Tool | Where | How it updates |
|---|---|---|
| Codex CLI | `~/.local/bin/codex`, at sb-agent's login | It offers updates when it starts, or run `codex update` |
| The ChatGPT desktop app, with the Codex app | System package `chatgpt`, during the install | As sb-admin: `sudo apt update && sudo apt upgrade` |

## Sign in

Sign in in one of the [two ways](sign-in.md), as sb-agent:

- **The LLM proxy, with an API key.** sb-agent can't read the key. See
  [below](#use-the-llm-proxy).
- **A login to a separate account,** paid just in time
  ([how](sign-in.md#way-2-a-login-to-a-separate-account)). Run `codex` in a project. It signs in
  with ChatGPT through the browser (or `codex login --device-auth`). Codex keeps this login in
  `~/.codex/auth.json`, where an agent can read it.

## Use the LLM proxy

The [proxy's quick start](llm-proxy.md#quick-start) has the steps and the settings. With
`forced_login_method = "api"`, Codex uses the API key, not a ChatGPT login. OpenAI's docs cover
[both settings](https://developers.openai.com/codex/config-advanced) and
[API key logins](https://developers.openai.com/codex/auth).

## The ChatGPT desktop app

Start it from the applications menu, or with `chatgpt`. An agent can read its login, so use
[a separate account](sign-in.md#way-2-a-login-to-a-separate-account), and treat the login as
disposable.
