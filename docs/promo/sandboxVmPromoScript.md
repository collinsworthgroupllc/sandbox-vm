# sandbox-vm: give AI agents a computer of their own: the script

What it promises, and what is on the screen while it does. It runs 2:56.

## 0:00 It runs as you

_Shown: a terminal asks who the agent is, and gets the answer: you._

Every command an AI agent runs on your computer runs as you.

## 0:07 What it can reach

_Shown: your files, keys, logins, and network, each found in turn._

It can read your files. Your keys. Your logged-in sessions. And it's already on your network.

## 0:14 Nine seconds

_Shown: a clock runs, second by second, while a database and its backups go out. Source: OECD.AI,
incident 2026-04-27._

One coding agent deleted a company's production database, and its backups. It took nine seconds.

## 0:26 No agent needed

_Shown: an install, and the one package in its tree that turns red. Source: CISA, April 20, 2026._

And it doesn't take an agent. Two poisoned releases of axios, a hugely popular package, pulled in a
remote access trojan.

## 0:35 Approve, or hope

_Shown: permission prompts pile up, until someone switches them off._

So you approve every prompt, one by one. Or you turn the prompts off, and hope.

## 0:44 A computer of its own

_Shown: a glowing frame closes around the agent, and the dark turns to daylight._

Or, you give it a computer of its own.

## 0:48 sandbox-vm

_Shown: the name, and the VM’s real desktop inside a laptop._

This is sandbox-vm. One command builds a complete Linux desktop, in a virtual machine, on the
computer you already have.

## 0:58 What gets through

_Shown: the VM in the laptop: the internet is open to it; your files, keys, router, and home network
are not. A note says that the clipboard and microphone are shared until you turn them off._

Your agents run inside it. So do your editor, your browser, and every package you're not sure about.
It shares no folders with your computer. And its firewall lets agents reach the internet, but not
your home network.

## 1:14 Go ahead

_Shown: three risky commands, each marked unsafe, then contained once the VM is around them._

So, those risky commands you'd never let an agent run? Let it. Skip the permission prompts. Install
the mystery package. What's unsafe on your computer isn't so unsafe in here.

## 1:28 When it goes wrong

_Shown: the agent deletes its own home folder. Around the VM, the daylight stays; the VM is thrown
away, and a clean one takes its place._

And when something does go wrong? The fallout is contained. Throw it away, run setup again, and
minutes later, you have a clean one.

## 1:41 How your code travels

_Shown: GitHub, your computer, and the VM, with a branch on its way there and back: init, commit,
fetch, quarantine, scan, review, merge, push._

And your code? It travels through you. Clone from GitHub to your computer, as always. One command,
sandbox-git init, copies your branch into the VM. The agent works and commits there. It never gets
your GitHub login. Then you fetch. Its commits wait in quarantine on your computer, where nothing in
them runs. Four scanners, installed once, look for secrets, unsafe code, and known vulnerabilities.
You read the changes, merge them, and push to GitHub. The VM cannot.

## 2:22 Up and running

_Shown: the three commands on Linux, and what a Mac needs; then a real install's own lines and
clock, sped up, and the VM's login and desktop._

Setup is quick. Clone it. Prepare your computer, once. Run setup. The install runs by itself. This
one took thirteen minutes. Log in, choose your passwords, sign in to your agent, and go.

## 2:39 A small bad day

_Shown: the words alone._

Does it remove every risk? No. Nothing does. But it can turn a terrible day into a small one.

## 2:47 Free and open source

_Shown: the name, its address, and the small print._

sandbox-vm. Free and open source, for Ubuntu and Mac.

## Sources

- The nine seconds: OECD.AI, [incident
  2026-04-27-6153](https://oecd.ai/en/incidents/2026-04-27-6153).
- axios: CISA, [Supply Chain Compromise Impacts Axios Node Package
  Manager](https://www.cisa.gov/news-events/alerts/2026/04/20/supply-chain-compromise-impacts-axios-node-package-manager),
  April 20, 2026.
