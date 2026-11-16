#!/bin/bash
# Android development tools for sb-agent, installed in ~ (no sudo): SDKMAN + Java, the Android SDK,
# Android Studio and the phone and watch emulators. Safe to rerun: each step skips or updates what
# is already installed.
# sb-agent's first-run setup (sb-firstrun) runs this at its desktop login whenever it changed since
# its last successful run, if ANDROID=true in /etc/sb-dev-tools.conf.
# To run it by hand, as sb-agent: /usr/local/lib/sandbox-vm/dev-tools-android.sh
# Needs the apt packages from dev-tools-system.sh.
#
# x86_64 VMs only: Google makes no Android Studio, emulator or SDK tools for arm64 Linux. The
# emulators need KVM in the VM (/dev/kvm), which a Linux host gives it through nested
# virtualization; on a Mac, UTM can't, so there this installs everything except the emulators.

set -euo pipefail

# ShellCheck checks vm/tool-set-lib.sh as part of this script (.shellcheckrc lets it follow this)
# shellcheck source-path=SCRIPTDIR source=vm/tool-set-lib.sh disable=SC1091
. "$(dirname "$0")/tool-set-lib.sh"

require_sb_agent "Android Studio and its plugins include AI agents, which"

# --- Versions (bump to update) ---
# Java from SDKMAN: a major version (installs its newest build) or an exact id from `sdk list java`
JAVA_VERSION="21"
JAVA_VENDOR="tem"    # Eclipse Temurin
# Bootstrap only: this pinned download runs once, from a temp folder, to install "cmdline-tools;latest",
# then it's deleted. What stays in the SDK (cmdline-tools;latest, platform-tools, the emulator and
# system images) is Google's current release, checked only against Google's package list over HTTPS
# (docs/tools.md, "Where the tools come from"). Update it later from Android Studio.
ANDROID_CMDLINE_TOOLS_BUILD="15859902"
ANDROID_CMDLINE_TOOLS_SHA256="4e4c464f145a7512b57d088ac6c278c03c9eea610886b35a5e0804e74eedf583"
# Installed once; Android Studio updates itself after that. The current link and the SHA-256 of
# each download are on https://developer.android.com/studio: update them together.
ANDROID_STUDIO_URL="https://edgedl.me.gvt1.com/android/studio/ide-zips/2026.2.2.8/android-studio-rabbit2-linux.tar.gz"
ANDROID_STUDIO_SHA256="b47fdcc0703019618a7afd5ad1822cafc5de66bed984640be2977a0fdb538304"

ANDROID_HOME="$HOME/Android/Sdk"
ANDROID_PACKAGES=(
    "platform-tools"     # adb
)
# Emulators: "name|system image|device profile". The emulator and the system images are installed
# automatically when the VM has KVM.
# List images with: sdkmanager --list | grep system-images; profiles with: avdmanager list device -c
AVDS=(
    "pixel8|system-images;android-36;google_apis_playstore;x86_64|pixel_8"
    "wear|system-images;android-36;android-wear-signed;x86_64|wearos_large_round"
)

case "$(uname -m)" in
    x86_64) ;;
    aarch64)
        echo "Error: Android tools can't be installed in this arm64 VM. Google makes no Android Studio,"
        echo "emulator or SDK tools (adb, build-tools, aapt2) for ARM-based Linux. Develop for Android on"
        echo "the Mac itself, or in a VM on a Linux or Intel Mac host. To stop this running at every"
        echo "login, as sb-admin run: sudo sed -i 's/^ANDROID=.*/ANDROID=false/' /etc/sb-dev-tools.conf"
        exit 1 ;;
    *)
        echo "Error: Android tools need an x86_64 VM; this one has a $(uname -m) CPU"
        exit 1 ;;
esac

# SDKMAN's name for this platform in its API
SDKMAN_PLATFORM="linuxx64"

# The emulators need KVM. Without it they stop with "x86_64 emulation currently requires hardware
# acceleration", and ARM system images don't run on an x86_64 VM either, so they aren't installed.
if [ -e /dev/kvm ]; then
    HAVE_KVM=true
else
    HAVE_KVM=false
fi

# Under ~ rather than /tmp: the Android Studio download is large and /tmp may be in RAM
mkdir -p "$HOME/.cache"
WORK_DIR="$(mktemp -d "$HOME/.cache/sb-dev-tools.XXXXXX")"
trap 'rm -rf "$WORK_DIR"' EXIT

for cmd in curl zip unzip git tar; do
    if ! command -v "$cmd" >/dev/null; then
        echo "Error: '$cmd' not found. As sb-admin, run: sudo /usr/local/lib/sandbox-vm/dev-tools-system.sh"
        exit 1
    fi
done

# check_sha256 FILE SHA256: stops unless FILE's SHA-256 is SHA256 (a damaged or altered download)
check_sha256() {
    local actual
    actual="$(sha256sum "$1" | cut -d' ' -f1)"
    if [ "$actual" != "$2" ]; then
        echo "Error: $(basename "$1") doesn't match its published SHA-256 (expected $2, got $actual): a damaged or altered download. Run this script again."
        exit 1
    fi
}

# --- SDKMAN + Java ---
echo "== SDKMAN, Java $JAVA_VERSION ($JAVA_VENDOR)"
export SDKMAN_DIR="$HOME/.sdkman"
if [ ! -s "$SDKMAN_DIR/bin/sdkman-init.sh" ]; then
    # rcupdate=false: the "Shell environment" step below loads SDKMAN, at the end of ~/.bashrc as it requires.
    # Saved first, not piped to bash: a download that stops partway doesn't run.
    curl -fsSL -o "$WORK_DIR/sdkman-install.sh" "https://get.sdkman.io?rcupdate=false"
    bash "$WORK_DIR/sdkman-install.sh"
fi
# Answer yes to prompts (e.g. "make this the default version?") so installs run unattended
sed -i 's/^sdkman_auto_answer=.*/sdkman_auto_answer=true/' "$SDKMAN_DIR/etc/config"

if [[ "$JAVA_VERSION" == *-* ]]; then
    JAVA_ID="$JAVA_VERSION"
else
    # Newest build of that major version from this vendor; the list is ordered newest first. The ids
    # differ per platform, so they come from this platform's list.
    JAVA_ID=$(curl -fsSL "https://api.sdkman.io/2/candidates/java/$SDKMAN_PLATFORM/versions/list?installed=" \
        | grep -oE "(^| )${JAVA_VERSION}\.[^ ]*-${JAVA_VENDOR}( |$)" | tr -d ' ' | head -1 || true)
    if [ -z "$JAVA_ID" ]; then
        echo "Error: no Java $JAVA_VERSION build from '$JAVA_VENDOR' in SDKMAN; see: sdk list java"
        exit 1
    fi
fi

# SDKMAN doesn't support set -e or set -u
set +eu
# shellcheck disable=SC1091  # installed at run time, by SDKMAN's installer above
. "$SDKMAN_DIR/bin/sdkman-init.sh"
sdk selfupdate >/dev/null
if [ ! -d "$SDKMAN_DIR/candidates/java/$JAVA_ID" ]; then
    sdk install java "$JAVA_ID"
fi
sdk default java "$JAVA_ID"
set -eu
# The build asked for, as the default: a failed install or update leaves "current" on the old one
if [ ! -x "$SDKMAN_DIR/candidates/java/$JAVA_ID/bin/java" ] ||
    [ "$(readlink -f "$SDKMAN_DIR/candidates/java/current")" != "$(readlink -f "$SDKMAN_DIR/candidates/java/$JAVA_ID")" ]; then
    echo "Error: installing Java $JAVA_ID with SDKMAN failed (see its messages above)"
    exit 1
fi
export JAVA_HOME="$SDKMAN_DIR/candidates/java/current"
export PATH="$JAVA_HOME/bin:$PATH"

# --- Android SDK ---
echo "== Android SDK in $ANDROID_HOME"
export ANDROID_HOME
SDKMANAGER="$ANDROID_HOME/cmdline-tools/latest/bin/sdkmanager"
AVDMANAGER="$ANDROID_HOME/cmdline-tools/latest/bin/avdmanager"
if [ ! -x "$SDKMANAGER" ]; then
    # sdkmanager can't replace the copy it runs from (it installs to latest-2 instead), so a
    # temporary copy installs the current "cmdline-tools;latest" into the SDK
    curl -fsSL -o "$WORK_DIR/cmdline-tools.zip" \
        "https://dl.google.com/android/repository/commandlinetools-linux-${ANDROID_CMDLINE_TOOLS_BUILD}_latest.zip"
    check_sha256 "$WORK_DIR/cmdline-tools.zip" "$ANDROID_CMDLINE_TOOLS_SHA256"
    unzip -q "$WORK_DIR/cmdline-tools.zip" -d "$WORK_DIR"
    # Each --install shows the licenses of what it installs and accepts them (from yes), as setup.sh's
    # summary told you; no others. < <(yes) rather than a pipe: yes ends with an error when sdkmanager
    # stops reading, and pipefail would take that for sdkmanager failing.
    "$WORK_DIR/cmdline-tools/bin/sdkmanager" --sdk_root="$ANDROID_HOME" --install "cmdline-tools;latest" < <(yes)
fi
if [ "$HAVE_KVM" = "true" ]; then
    ANDROID_PACKAGES+=("emulator")
    for avd in "${AVDS[@]}"; do
        IFS='|' read -r _ image _ <<< "$avd"
        ANDROID_PACKAGES+=("$image")
    done
fi
"$SDKMANAGER" --sdk_root="$ANDROID_HOME" --install "${ANDROID_PACKAGES[@]}" < <(yes)
echo "Accepted for you, as setup.sh's summary said: Google's licenses for these SDK packages:"
find "$ANDROID_HOME/licenses" -type f -printf '  %f\n' 2>/dev/null | sort || true
echo "  Their text is in each package's package.xml in $ANDROID_HOME, and at https://developer.android.com/studio/terms"

# --- Emulators ---
# Existing emulators are kept as they are; delete one (avdmanager delete avd -n <name>) to recreate it
echo "== Emulators"
if [ "$HAVE_KVM" != "true" ]; then
    echo "Skipped: this VM has no KVM (/dev/kvm), which the Android emulator needs, so neither the"
    echo "emulator nor its system images are installed. On a Mac that's expected: UTM can't give the VM"
    echo "nested virtualization. Run your apps on the host instead, with the host's adb, once you've"
    echo "fetched the code there with sandbox-git and read its scan results and changes: docs/android.md."
    echo "An SSH tunnel can give adb here the host's emulators and phones too, but while it's open,"
    echo "anything in this VM can use the host's adb server, outside sb-agent's firewall. If you need it:"
    echo "adb kill-server here, then on the host: ssh -R 5037:127.0.0.1:5037 sb-agent@<VM address>."
    echo "Disconnect real devices from the host first, and close the session when you're done."
    echo "If this VM gets /dev/kvm later, run this script again to add the emulators."
else
    EXISTING_AVDS="$("$AVDMANAGER" list avd -c 2>/dev/null || true)"
    for avd in "${AVDS[@]}"; do
        IFS='|' read -r name image device <<< "$avd"
        if grep -qx "$name" <<< "$EXISTING_AVDS"; then
            echo "Emulator '$name' exists"
        else
            # "no": don't create a custom hardware profile. avdmanager exits 0 even when it fails, and
            # Wear images print a harmless "Could not load devices ... devices.xml" error
            echo no | "$AVDMANAGER" create avd -n "$name" -k "$image" -d "$device"
            # Output first, then grep: grep -q stopping early could fail the pipe (pipefail)
            EXISTING_AVDS="$("$AVDMANAGER" list avd -c 2>/dev/null || true)"
            if ! grep -qx "$name" <<< "$EXISTING_AVDS"; then
                echo "Error: creating emulator '$name' failed"
                exit 1
            fi
        fi
    done
fi

# --- Android Studio ---
echo "== Android Studio"
STUDIO_DIR="$HOME/.local/share/android-studio"
if [ ! -x "$STUDIO_DIR/bin/studio" ]; then
    curl -fL --progress-bar -o "$WORK_DIR/android-studio.tar.gz" "$ANDROID_STUDIO_URL"
    check_sha256 "$WORK_DIR/android-studio.tar.gz" "$ANDROID_STUDIO_SHA256"
    tar xzf "$WORK_DIR/android-studio.tar.gz" -C "$WORK_DIR"
    rm -rf "$STUDIO_DIR"
    mkdir -p "$(dirname "$STUDIO_DIR")"
    mv "$WORK_DIR/android-studio" "$STUDIO_DIR"
fi
mkdir -p "$HOME/.local/share/applications"
cat > "$HOME/.local/share/applications/android-studio.desktop" <<EOF
[Desktop Entry]
Type=Application
Name=Android Studio
Exec="$STUDIO_DIR/bin/studio" %f
Icon=$STUDIO_DIR/bin/studio.svg
Categories=Development;IDE;
Terminal=false
StartupWMClass=jetbrains-studio
EOF

# --- Shell environment ---
# Rewritten on every run so changes here reach ~/.bashrc. Kept at the end of the file because
# SDKMAN must be loaded last.
echo "== Environment in ~/.bashrc"
bashrc_block "sb dev-tools android" "$(cat <<EOF
export ANDROID_HOME="$ANDROID_HOME"
export PATH="\$ANDROID_HOME/cmdline-tools/latest/bin:\$ANDROID_HOME/platform-tools:\$ANDROID_HOME/emulator:\$PATH"
# SDKMAN sets JAVA_HOME and PATH for Java; must stay last
export SDKMAN_DIR="\$HOME/.sdkman"
[[ -s "\$SDKMAN_DIR/bin/sdkman-init.sh" ]] && source "\$SDKMAN_DIR/bin/sdkman-init.sh"
EOF
)"

record_stamp

echo ""
if [ "$HAVE_KVM" = "true" ]; then
    echo "Android tools are up to date. Open a new terminal to pick up the PATH changes."
else
    echo "Android tools are up to date, without the emulators (no KVM; see above). Open a new terminal"
    echo "to pick up the PATH changes."
fi
