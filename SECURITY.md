# Security

## Report a vulnerability

Please report it privately, not in a public issue, so it isn't announced before it's fixed. On
GitHub, open the repo's **Security** tab and choose
[**Report a vulnerability**](https://github.com/collinsworthgroupllc/sandbox-vm/security/advisories/new).
Only you and the maintainer can see the report.

This project is maintained by one person, so replies are best effort, with no promised timeline.

## What to report

- A way for sb-agent to read an API key the LLM proxy holds, or send it anywhere but its provider.
- A way for sb-agent, or anything it runs, to get past its firewall.
- `sandbox-git` running code from the VM on the host, or hiding changes or scan results from you.
- `setup.sh` installing something it didn't check, or changing the host beyond what the docs say.
- Something this project sets up that lets code in the VM get root, or reach the host.

## What not to report here

- Limits the docs already state: the known limits in
  [what protects you, by threat](docs/risks.md#what-protects-you-by-threat), and the pages it links
  to.
- Bugs in the software this uses, such as QEMU, KVM, Ubuntu, UTM or the AI tools. Report those to
  their own projects.

## What's supported

Only the `main` branch. There are no versioned releases, so fixes go there.
