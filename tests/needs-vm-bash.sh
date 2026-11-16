# shellcheck shell=bash
# Sourced first by every test that loads vm/agent-net, or runs verify-vm code that an older bash
# can't run. That code runs only in the VM, on bash 5. On an older bash (a Mac's /bin/bash is 3.2),
# such a test skips (exit 77, which tests/check.sh lists as skipped) rather than fail.
# SB_TEST_BASH_MAJOR stands in for the version, so tests/test-firewall-boot.sh can check the skip on
# any bash.
if [ "${SB_TEST_BASH_MAJOR:-${BASH_VERSINFO[0]}}" -lt 5 ]; then
    echo "skipped: this runs code from the VM, which needs bash 5 or later, and this is bash $BASH_VERSION"
    exit 77
fi
