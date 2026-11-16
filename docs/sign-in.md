# Sign in to the AI tools

An agent in the VM can use any login or key it can reach, as you. So sign in each AI tool in one of
these two ways, and no other. Sign in as sb-agent.

| | 1. An API key, through the LLM proxy | 2. A login to a separate account |
|---|---|---|
| For | Claude Code, the Claude app, Codex CLI and Grok Build ([all tools](llm-proxy.md#what-it-supports)) | Any tool, including Cursor and the ChatGPT app |
| Billed | Per token, at API prices | The account's plan, at subscription prices |
| An agent can | Spend through the key, up to its limit | Read the login and use it from anywhere, until you revoke it. On a personal plan, that includes billing |
| An agent can't | Read the key, or reach billing or settings | Spend more than the bank account holds |
| Steps | [The proxy's quick start](llm-proxy.md#quick-start) | [Below](#way-2-a-login-to-a-separate-account) |

For Claude Code, way 1 can use a Claude plan's long-lived token instead of an API key. It bills the
plan, at subscription prices, and agents can't read it
([steps](llm-proxy.md#claude-code-on-a-claude-plan)).

## Way 2: a login to a separate account

A personal plan's login has full access to its account, billing too. Only an Enterprise account's
admins keep billing from its users. So an agent that reads the login can buy extra usage or
credits. To stop that, the account's card gets money only just before each payment.

Do this once for each provider:

1. **Open a bank account just for this,** with a debit card. Turn off overdraft protection, so a
   charge can't take money from another account.
2. **On the host, make a Google account just for the VM.** Use it only to sign in to the VM's AI
   accounts, such as Claude and the Claude app. Never use it for email you rely on, or for anything
   sensitive, such as a bank, a brokerage or work. Then a rogue agent or a bad package in the VM
   can't reach your personal or work email, logins, or what they open. Make one Google account for
   all your providers, not one for each.
3. **On the host, make a new account at the provider for the VM,** with that Google account. Never
   use your main or work account. Pay for its plan with that debit card. Leave paid extras off,
   such as extra usage and auto-reload.
4. **Keep the bank account empty.** Just before each payment is due, move in only that amount.
5. **In the VM, as sb-agent, sign in to the tool** with that account. Each tool's page has the
   steps: [Claude](claude.md#sign-in), [Codex](codex.md#sign-in), [Grok](grok.md#sign-in) and
   [Cursor](cursor.md#sign-in).
6. **The sign-in opens Chrome.** Sign in there with the VM's Google account:
   - If Chrome offers to turn on sync, choose **No thanks**. Never turn on sync in the VM. It copies
     the Google account's data into the VM, and keeps you signed in.
   - Once the tool says you're signed in, sign out of Google: open
     `https://accounts.google.com/Logout` in Chrome. The tool stays signed in. An agent can't use
     the Google account any more.
7. **When you recreate the VM, revoke its login.** An agent may have copied the login out of the
   VM, and a copy keeps working after the VM is gone. On the host, at the provider, sign the VM's
   account out of its sessions, often with a setting such as "Log out of all devices". It signs
   out only that account. Your own accounts, on your phone and other computers, stay signed in. For
   a Claude account, this also ends a plan's long-lived token
   ([more](llm-proxy.md#more-on-the-key)).

## Never do these

- Never sign in to your main or work account in the VM, at an AI provider or at Google. Use the
  VM's own Google account.
- Never use the VM's Google account for anything but the VM's AI accounts: not for a bank, a
  brokerage, work or email you rely on.
- Never pay with a credit card, or with a card on your main bank account.
- Never enter payment details, or open billing settings, in the VM. Do that on the host.
- Never make an admin key for the VM, or sign in to a provider's API console in the VM. Make API
  keys on the host.
- Never put a real API key in a tool's settings, a file or a terminal as sb-agent. Give it to the
  proxy, as sb-admin.
- Never turn on browser sync in the VM, or stay signed in to Google there.
