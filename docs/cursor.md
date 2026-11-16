# Cursor

`--cursor` installs Cursor, the AI code editor, for sb-agent only, as the system package `cursor`
during the VM's install. As sb-admin, update it with `sudo apt update && sudo apt upgrade`.

Start it from the applications menu, or with `cursor`.

## Sign in

Use a login to a separate Cursor account, paid just in time
([how](sign-in.md#way-2-a-login-to-a-separate-account)). An agent can read this login.

## Why Cursor can't use the LLM proxy

The [LLM proxy](llm-proxy.md) doesn't work with Cursor, because Cursor's requests don't start in the
VM. Cursor says that [all requests are routed through its
servers](https://cursor.com/help/models-and-usage/api-keys), and its servers can't reach an address
inside your VM. Cursor also says custom API keys only work with chat models, so Tab completion keeps
using Cursor's own.

Don't try to get around this by opening the proxy to the internet: anyone who found it could spend
your keys.

**Don't put a real API key in Cursor's settings.** Cursor sends the key to its servers with every
request, and an agent running as sb-agent can read Cursor's files. If you add a key anyway, make it
a disposable one with a spending limit.
