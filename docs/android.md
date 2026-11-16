# Android

`--android` gives sb-agent SDKMAN and Java 21, the Android SDK, Android Studio and, where the
VM has KVM, the `pixel8` and `wear` emulators ([tools.md](tools.md#the-optional-tool-sets);
[what KVM opens](linux-host.md#what-it-opens-to-agents)). What
works depends on the host, and real phones and watches are built and installed from the host
([why](#real-phones-and-watches-install-from-the-host)).

With `--android`, setup.sh warns if the VM gets less than 16 GiB of memory or 60 GiB of disk. 24 GiB
and 80 GiB are recommended.

## Google's licenses

With `--android`, the install accepts Google's licenses for the Android SDK packages it installs, for
you. setup.sh's summary says so before you agree to create the VM, in its Licenses row. They're
Google's terms for the Android SDK ([developer.android.com/studio/terms](https://developer.android.com/studio/terms)).

Only the licenses of what's installed are accepted. The install shows each one as `sdkmanager`
prints it, then lists the names it accepted, such as `android-sdk-license`. The text of each is in
its package's `package.xml` in `~/Android/Sdk`. A package you add later, in Android Studio or with
`sdkmanager`, asks for its own.

## Linux: everything, with emulators

The emulators need nested virtualization, which Ubuntu turns on by default. If it's off, setup.sh
warns ([linux-host.md](linux-host.md#turn-on-nested-virtualization)). Google's docs say a
[VM-accelerated emulator can't run inside another VM](https://developer.android.com/studio/run/emulator-acceleration#restrictions),
so Google doesn't support this setup. It does work here with nested KVM, in a Xubuntu VM on a
Xubuntu host.

- **Emulators:** `pixel8` (Android 36 with Google Play, Pixel 8 profile) and `wear` (Wear OS,
  Android 36, large round profile). They're listed in `AVDS` at the top of `dev-tools-android.sh`.
  The script keeps emulators that already exist. To recreate one, delete it
  (`avdmanager delete avd -n NAME`) and run the script again.
- **Check:** `./setup.sh --verify NAME --emulators` on the host also boots each emulator headless
  (a few minutes each). So does `verify-vm --emulators` as sb-agent in the VM. The test uses
  `-gpu software`. Start an emulator with that option too if its display misbehaves. To try the
  VM's 3D acceleration instead, use `-gpu host`.
- **Real devices:** [install from the host](#real-phones-and-watches-install-from-the-host), not
  the VM.

## Intel Mac: no emulators

UTM can't give the VM hardware virtualization: there's no `/dev/kvm`, and no setting for it. The
emulator stops with "x86_64 emulation currently requires hardware acceleration", and ARM system
images don't run on an x86_64 VM. So `dev-tools-android.sh` installs Java, the SDK and Android
Studio, but not the emulator or its system images, and creates no emulators. Android Studio, Gradle
builds and adb work. The script and setup.sh's summary say this, and `verify-vm` prints SKIP for
the emulator checks.

Run your apps on the Mac instead, with the Mac's adb, on a real phone or watch or in an emulator in
Android Studio on macOS. Do that once you've fetched the code to the Mac, read its scan results and
reviewed its changes. The steps are the same as [for real
devices](#real-phones-and-watches-install-from-the-host): `./gradlew :app:installDebug` installs to
the emulators and devices the Mac's adb sees. That way the VM never touches the Mac's adb.

### The adb tunnel, and what it exposes

If you do need adb in the VM to reach an emulator on the Mac, an
[SSH](network.md#ssh-into-the-vm) tunnel does that:

```sh
adb kill-server                                 # in the VM, as sb-agent: frees port 5037
ssh -R 5037:127.0.0.1:5037 sb-agent@ADDRESS     # on the Mac
```

While that SSH session is open, adb in the VM uses the Mac's adb server, and sees the Mac's emulators
and phones. **This gets past sb-agent's firewall.** The Mac's adb server has no login and isn't
behind the firewall, so anything running in the VM can use it while the session is open. It can:

- control every phone, watch and emulator the Mac's adb sees: install apps, run a shell on them and
  read their data;
- make the Mac's adb connect to addresses on your LAN (`adb connect`).

So prefer the steps above. If you use the tunnel, disconnect real devices from the Mac first, and
close the session when you're done.

## Apple silicon (ARM): not available

setup.sh refuses `--android` on an Apple silicon (ARM) Mac before it changes anything:

```
[✗] Can't install every tool set you chose:
    • --android isn't available on an Apple silicon (ARM) VM: Google ships no Android Studio, ...
```

Google ships no Android Studio, emulator, platform-tools (adb), build-tools or aapt2 for ARM64 Linux
("Linux machines with ARM-based CPUs aren't currently supported"), and UTM gives the VM no nested
virtualization for an emulator ([as on an Intel Mac](#intel-mac-no-emulators)). Develop for Android
on macOS itself, or make the Android sandbox on a Linux or Intel Mac host. Building or testing
agent-written code on the Mac runs it there ([rule 7](../README.md#rules)), so review it with
`sandbox-git fetch` first ([git-sync.md](git-sync.md#what-it-cant-protect-against)).

If `ANDROID=true` is set in such a VM later, `dev-tools-android.sh` fails at each sb-agent login.
Its message tells you to set it back:
`sudo sed -i 's/^ANDROID=.*/ANDROID=false/' /etc/sb-dev-tools.conf`.

## Real phones and watches: install from the host

Build, install and debug apps on real phones and watches only on the host, and only from code you've
fetched, scanned and reviewed. Develop and test in the VM's emulators, then, in your repo on the
host ([git-sync.md](git-sync.md)):

```sh
~/sandbox-vm/sandbox-git fetch BRANCH     # 1. pull the agent's commits and scan them
~/sandbox-vm/sandbox-git diff BRANCH      # 2. read every change, and fetch's scan results
git merge --ff-only COMMIT                   # 3. accept them: fetch prints this command
./gradlew :app:installDebug                  # 4. build and install, on the host, not the VM
```

In step 4, use `:app:installRelease` for a release build (it needs your signing config), and your
module's name if it isn't `app` (e.g. `:wear:installDebug` for a watch app). Before step 4, the host
needs its own Android Studio (or a JDK and the Android SDK), and its adb must be paired and
connected to the device ([below](#set-up-adb-on-the-host-and-connect-the-device)). Don't install an APK
built in the VM: the agent controls that build, so the APK can contain code that isn't in the source
you reviewed. Building on the host runs the project's Gradle scripts there, so in step 2 read every
change to `*.gradle`, `*.gradle.kts`, `gradle/` (the wrapper and its `distributionUrl`, version
catalogs), `settings.gradle*` and `gradle.properties`, and every new plugin, dependency or
repository, as closely as the app's code ([rule 7](../README.md#rules)).

### Set up adb on the host and connect the device

All of this is on the host and the device, never in the VM.

1. **Install adb.** Android Studio on the host installs it, in its SDK's `platform-tools`. Put that
   on your PATH:

   ```sh
   export PATH="$HOME/Android/Sdk/platform-tools:$PATH"          # Linux, in ~/.bashrc
   export PATH="$HOME/Library/Android/sdk/platform-tools:$PATH"  # Mac, in ~/.zshrc
   ```

   Without Android Studio: `brew install --cask android-platform-tools` on a Mac, or
   `sudo apt install adb` on Ubuntu.
2. **Test it.** `adb version` prints its version (pairing needs 30.0.0 or newer), and
   `adb devices` prints `List of devices attached`, with no devices yet.
3. **Turn on Developer options on the device.** Phone: Settings > About phone > tap Build number
   7 times. Watch (a Pixel Watch, say): Settings > System > About > Versions > tap Build number 7
   times. Put the device on the same Wi-Fi network as the host (a watch needs Wi-Fi itself, not just
   Bluetooth to its phone).
4. **Pair.** On the device, Developer options > Wireless debugging > on, then "Pair device with
   pairing code" (on a watch, "Pair new device"). It shows an address, a pairing port and a 6-digit
   code. On the host, enter the code when asked:

   ```sh
   adb pair DEVICE-IP:PAIRING-PORT
   ```

   Pairing is once per device and host, until you revoke it.
5. **Connect.** The Wireless debugging screen shows a second port, for connecting (not the pairing
   one). It changes when Wireless debugging restarts.

   ```sh
   adb connect DEVICE-IP:PORT
   adb devices                     # the device is listed as "device", not "unauthorized" or "offline"
   ```

   Over USB instead (phones): turn on Developer options > USB debugging, plug in, accept the "Allow
   USB debugging?" prompt, and check `adb devices`. On Linux, USB without sudo needs udev rules:
   `sudo apt install android-sdk-platform-tools-common`, then plug the device in again.

`./gradlew :app:installDebug` installs on every device `adb devices` lists. To pick one, set its
serial (the first column): `ANDROID_SERIAL=DEVICE-IP:PORT ./gradlew :app:installDebug`.

sb-agent's firewall blocks your LAN, the device's address included
([why](firewall.md#what-it-blocks-by-default-and-why)). Don't open it for a device: adb in the VM
would give agents the same control of the device that you have. With it, an agent could:

- install an app and grant it permissions (contacts, SMS, call log, location, camera, microphone)
  with no prompt on the device. The app keeps running after the connection ends, and sends what it
  collects over the device's own network, which sb-agent's firewall doesn't cover
- read shared storage: photos, downloads, documents
- take screenshots and screen recordings, and tap and type while the device is unlocked, so use any
  app that's signed in: email, chat, banking
- read notifications, including messages and sign-in codes. A watch paired to a phone shows that
  phone's notifications
- reconnect later: the pairing key stays in sb-agent's `~/.android`

Android's app sandbox and secure hardware keep other apps' private data and Google Wallet's card
numbers out of reach without root, but that's little comfort with the rest exposed.

Review can miss things, and the app runs on the device with the permissions it gets, so even from
the host:

- use a test device: factory reset, with a throwaway Google account or none, no payment cards and
  no personal contacts. Pair a test watch only to a test phone, never to your own
- when you're done, turn off Wireless debugging (or unplug USB), and use Developer options >
  Revoke USB debugging authorizations
- check the device for apps you didn't install
