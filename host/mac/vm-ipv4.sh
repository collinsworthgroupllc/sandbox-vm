# shellcheck shell=bash
# mac_first_ipv4: the VM's IPv4 address from utmctl ip-address's answer on stdin, so setup.sh's Mac
# backend and sandbox-git --vm find the same one. Sourced by host/mac.sh and by sandbox-git.

# The answer comes from the VM's guest agent. Only a strict IPv4 address is taken from it. awk stops
# at the first one, so give it the answer with <<<, not a pipe (tests/test-pipes.sh checks this).
mac_first_ipv4() {
    awk '$1 ~ /^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$/ && $1 !~ /^(127|169\.254)\./ { print $1; exit }'
}
