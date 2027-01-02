# Custom Termux app: Kitty graphics

This runbook covers the `anatoli-tsinovoy/termux-app` `kitty-graphics` source branch. The core Termux Android app is separate from this repository's Termux bootstrap. [`./install.sh`](../../install.sh) installs Termux packages, stows dotfiles, configures the shell/storage, and installs the separate Open in Neovim and `omp` companion APKs; it does **not** install or update the Termux core app.

For an ordinary Termux install, use F-Droid. This custom build provides experimental Kitty graphics and clipboard support.

## Source and signatures

- [Fork repository](https://github.com/anatoli-tsinovoy/termux-app)
- [`kitty-graphics` branch and fork README](https://github.com/anatoli-tsinovoy/termux-app/tree/kitty-graphics)

Use the source-build procedure below. The fork README's generic GitHub release/Actions links point to upstream `termux/termux-app`; this runbook does not rely on or claim any APK release artifacts for the fork.

The debug APK is signed with the public GitHub test key from `app/testkey_untrusted.jks`. It can update a Termux install signed with that same key, but **cannot update an F-Droid-signed install**. Android also requires Termux and its plugin apps (Termux:API, Boot, Float, Styling, Tasker, Widget) to use matching signing keys. Do not mix F-Droid plugin APKs with the test-key app, or vice versa.

The test key is public, not a private publisher identity. Only install builds from source you trust.

## Fetch and build

Build on a desktop/laptop host configured for Android development, not in the Termux shell on the Android device. This project uses the Android Gradle Plugin and native NDK build; its documented build route requires a host JDK, Android SDK, and the pinned Android NDK. The configuration is Gradle wrapper 9.2.1, Android Gradle Plugin 8.13.2, compile SDK 36, and NDK 29.0.14206865. Use JDK 17 or newer, configure `ANDROID_HOME` to the host SDK, install/accept the SDK Platform 36 and NDK 29.0.14206865 packages, and have network access for Gradle/dependency/bootstrap downloads. Put Android platform-tools (`adb`) on `PATH` to install to a device. The repository does not document a native Termux-on-Android build environment.

For a fresh checkout:

```sh
git clone --branch kitty-graphics --single-branch \
  https://github.com/anatoli-tsinovoy/termux-app.git "$HOME/termux-app"
```

For an existing checkout, first confirm it is the fork and has no local changes you need to preserve. Fetch and fast-forward that branch; do not reset local work:

```sh
cd "$HOME/termux-app"
git remote -v
git status --short
git fetch origin kitty-graphics
git switch kitty-graphics
git pull --ff-only origin kitty-graphics
```

Set `ANDROID_HOME` to the actual SDK path on the build host, then build the universal Android 7+ package variant (the fork README specifies this variant for Android 7 and later):

```sh
export ANDROID_HOME="$HOME/Android/Sdk" # replace with the host's SDK path
cd "$HOME/termux-app"
TERMUX_PACKAGE_VARIANT=apt-android-7 ./gradlew assembleDebug
```

The resulting APK is:

```text
app/build/outputs/apk/debug/termux-app_apt-android-7-debug_universal.apk
```

## Install or update

With USB debugging enabled and the device authorized, run the following on the build host. For an update, the installed app must have the same test-key signature.

```sh
cd "$HOME/termux-app"
adb install -r app/build/outputs/apk/debug/termux-app_apt-android-7-debug_universal.apk
```

## Apply the dotfiles configuration

After installing/updating the app, apply the current dotfiles checkout from a fresh native Termux shell:

For a fresh environment without a dotfiles checkout, first clone this repository:

```sh
pkg install git
git clone https://github.com/anatoli-tsinovoy/dotfiles.git "$HOME/dotfiles"
```

From your dotfiles checkout, run:

```sh
cd "$HOME/dotfiles"
./install.sh
```

On native Termux ARM64, `./install.sh` installs the private `anatoli-tsinovoy/tern` host from its signed fork release and the private `anatoli-tsinovoy/oh-my-pi` `omp-android-arm64` binary after digest verification, setting it executable (`0755`) in `$PREFIX/bin` before completions and plugins load. Authenticate GitHub CLI first with read access to both private repositories (`pkg install gh` then `gh auth login`, or set `GH_TOKEN` with Contents:read access to both). No sudo or silent fallback is used. The bootstrap still installs the separate Open in Neovim and `omp` companion APKs interactively; it does not auto-install any new APK or this custom Termux core APK. A non-interactive bootstrap skips the `omp` APK installer; run `scripts/termux/install-termux-omp.sh` interactively later. Open a fresh Termux session after it completes; if tmux is already running, reload its configuration with the configured prefix-`R` binding (normally `Ctrl-b R`) or run `tmux source-file ~/.tmux.conf`.
The [`omp` companion instructions](termux-omp/README.md) cover named-session support, share behavior, and signing/build details.

[`tmux/.tmux.conf`](../../tmux/.tmux.conf) enables clipboard access and passthrough with `set -g set-clipboard on` and `set -g allow-passthrough on`.

## Managed Tern local host

On native Termux ARM64, `./install.sh` installs the fork's private signed Tern host release before completions and plugins. See the bootstrap notes above for GitHub CLI authentication. Install the matching Android client separately from the fork's private releases.

In Tern, open **Hosts → This device** and grant Termux command access only to a trusted build: it allows running commands as your Termux user. Tern starts its own loopback listener; don't run `tern remote serve` on port 8376 at the same time.

Use **Tern** to share into the local omp workspace or **New Tern tab** for a fresh tab. These are separate from **Share to OMP** and **Share to new OMP**. Shared content is not executed or submitted.

### Disable Android child-process trimming (optional)

Android can count Tern, shells and omp workers toward its shared limit of 32
“phantom” processes even while Termux runs a foreground service. If several
panes disconnect together, consider disabling this limit **device-wide**.
This lets other apps keep more child processes too. It does not prevent
low-memory kills. Leave **Background process limit** at **Standard limit**.

From an authorized ADB host, use the phone's serial from `adb devices -l`.
Record the first value for rollback; the last command should print `false`.

```sh
adb devices -l
serial='PHONE_SERIAL'  # Replace with the phone's serial or IP:port
key=settings_enable_monitor_phantom_procs
adb -s "$serial" shell settings get global "$key"
adb -s "$serial" shell settings put global "$key" false
adb -s "$serial" shell settings get global "$key"
```

The override normally survives reboots. `max_phantom_processes` can still
show `32`: the override disables enforcement, not the configured limit.
To undo it, run `adb -s "$serial" shell settings delete global "$key"` if the
original value was `null`; otherwise restore it with `put` instead of `delete`.
Turn off wireless debugging if you enabled it just for setup.

## OMP phone control (opt-in)

The Android OMP fork has built-in phone control. `/phone` is an alias for
`/computer`. Both operate on the **physical phone screen (display 0)**.
No virtual display, Shizuku, or adapter app is required.

1. Follow the [Termux:API accessibility instructions](#termuxapi-accessibility-fork)
   to install the matching-signer APK and `termux-accessibility` CLI and manually
   enable the service in Android Settings.
2. Start OMP locally in Termux. Control is **off by default in each session**.
   Use `/phone on` or `/computer on` in the session that should control the phone.
   Avoid touching the screen during gestures. For inspection without input,
   set `computer.takeover: refuse`.
3. Use `/phone off` or `/computer off` when done. This does not revoke Android's
   accessibility grant. Disable **Termux:API** in **Settings → Accessibility**
   when you no longer need it.

## `omp` companion

The separate `omp` companion requires the newer named-shell `RUN_COMMAND` API:
official Termux `v0.119.0-beta.1` or newer nightly/beta builds, or the verified
`0.118.3-kitty.9` fork. Older versions are not guaranteed to support it. The
app and its `RUN_COMMAND`/loopback share-import behavior are documented in the
[`omp` README](termux-omp/README.md). On native Termux ARM64, `./install.sh`
installs the private `omp-android-arm64` CLI into `$PREFIX/bin` after verifying
its release digest; the separate Android companion APK remains an interactive
user install.

## Kitty graphics and clipboard limits

The fork implements an experimental **subset**, not the complete Kitty graphics protocol. Verified transport is direct terminal output and one tmux layer with `allow-passthrough` enabled; nested tmux is unsupported. A sample command from the fork README is:

```sh
timg -pk image.jpg
```

Supported actions/data include transmit, transmit-and-display, display, query, and delete with PNG, raw RGB, or raw RGBA data, including chunked transfers and common placement/cropping operations. File, temporary-file, and shared-memory transmission, zlib compression, animation, composition, arbitrary placeholder-addressed placement, z-index, and pixel offsets are not supported.

The fork's kitty.9 OSC 52 path sends clipboard text to Android's `ClipboardManager`. Android's clipboard transaction limits apply. The `termux-clipboard-set` and `termux-clipboard-get` shell commands require the matching Termux:API companion app.

## Termux:API accessibility fork

OMP phone control uses the [`accessibility` Termux:API app fork](https://github.com/anatoli-tsinovoy/termux-api/tree/accessibility) and the [`accessibility` CLI fork](https://github.com/anatoli-tsinovoy/termux-api-package/tree/accessibility). This setup is separate from Kitty graphics and `./install.sh`. It adds only `termux-accessibility` under `~/.local/bin` and leaves the `termux-api` package intact. Neither install enables the Android accessibility service.

The debug API APK uses the same public test key as the custom Termux app above, so it can update a Termux:API APK signed with that key. It cannot update an F-Droid-signed API APK. Termux and Termux:API must use matching signing keys; do not mix signing sources.

Verified on this device: API app commit `1b632f7c0d2d2ed1389a104279f4fedae243dff1`
([successful build](https://github.com/anatoli-tsinovoy/termux-api/actions/runs/44113083772))
and CLI commit `b1422875ac7efa379591a24fcb73225dd7263225`. The APK's signer
certificate matches the installed Termux and Termux:API certificate:
`b6da01480eefd5fbf2cd3771b8d1021ec791304bdd6c4bf41d3faabad48ee5e1` (SHA-256).
After the in-place update and manual service enablement, UI XML, PNG screenshots,
a tap opening Settings, and a swipe scrolling its list were observed on Android 16.


### Build or download the API APK

For a source build on a host with JDK 17, Android SDK command-line tools, and network access:

```sh
git clone --branch accessibility --single-branch \
  https://github.com/anatoli-tsinovoy/termux-api.git "$HOME/termux-api"
export ANDROID_HOME="$HOME/Android/Sdk" # replace with the host's SDK path
sdkmanager "platforms;android-35" "build-tools;35.0.0"
cd "$HOME/termux-api"
./gradlew assembleDebug
```

The local APK is written under `app/build/outputs/apk/debug/` (the default filename is `termux-api-app_v0.53.0+debug.apk`). Alternatively, the fork's [GitHub Action Build workflow](https://github.com/anatoli-tsinovoy/termux-api/actions/workflows/github_action_build.yml) runs on pushes to `accessibility` and supports manual dispatch. Download its artifact from the corresponding Actions run; the artifact name includes the app version and short commit SHA. It is a per-run Actions artifact, not a GitHub Release asset.

Install/update the APK from an authorized ADB host, or without ADB copy it to shared storage and open Android's installer from Termux:

```sh
adb install -r /path/to/termux-api-app.apk
# Or, on the device (run termux-setup-storage if ~/storage is not set up):
termux-open --view "$HOME/storage/downloads/termux-api-app.apk"
```

The update must have the matching signing key. For the manual route, allow installs from Termux if Android prompts. ADB is only an optional APK-install method: using the feature does not require root or ADB.

### Generate and install the CLI helper

Run in Termux. CMake generates scripts using the actual `$PREFIX`; copy only the new helper so the existing `termux-api` package files remain untouched. Do not run `cmake --install`.

```sh
: "${PREFIX:?Run this inside Termux}"
pkg install git cmake clang
git clone --branch accessibility --single-branch \
  https://github.com/anatoli-tsinovoy/termux-api-package.git "$HOME/termux-api-package"
cmake -S "$HOME/termux-api-package" \
  -B "$HOME/.cache/termux-api-package-build" \
  -DCMAKE_INSTALL_PREFIX="$PREFIX" \
  -DCMAKE_POLICY_VERSION_MINIMUM=3.5
mkdir -p "$HOME/.local/bin"
install -m755 "$HOME/.cache/termux-api-package-build/scripts/termux-accessibility" \
  "$HOME/.local/bin/termux-accessibility"
```

### Enable and use

In Android **Settings → Accessibility → Termux:API**, enable the service manually. On Android 13 or later, if Android blocks the accessibility toggle for this sideloaded app, open **Settings → Apps → Termux:API → ⋮ → Allow restricted settings**, then return to Accessibility and enable it; labels can vary by device.

This service has broad, sensitive access across apps: it can inspect accessibility window content (including visible text), take screenshots, enter text, dispatch gestures, and invoke system-wide accessibility actions. Enable it only while needed and trust the app/source. Disable it at any time in **Settings → Accessibility → Termux:API**.

The APK declares Android 7/API 24 as its minimum, but the current implementation calls Android 11/API 30 accessibility display and screenshot methods without runtime guards. Treat Android 11+ as the practical minimum.

Begin with non-mutating queries on a screen without sensitive content:

```sh
termux-accessibility list-displays
termux-accessibility dump 0
```

`dump` reads the current window tree and may expose visible text; do not save or share sensitive output. The CLI adds `swipe x1 y1 x2 y2 [display-id] [duration-ms]` (display defaults to `0`, duration to `300` ms); `click x y [display-id] [duration-ms]` defaults to display `0` and `1` ms.

Click and swipe return JSON: `{"success":true}` means Android reported gesture
completion, not that a particular control acted. Rejection, cancellation, timeout,
invalid input, or a disabled service returns `success:false` and an `error`.
Verify the UI afterward. Keep the phone untouched during scripted gestures:
coordinates from an earlier dump become unsafe if the foreground changes.

For a harmless gesture check, keep Termux in the foreground, clear its terminal, hide the keyboard, and choose two coordinates from the current display's reported dimensions that lie inside visibly empty terminal space—not on a control, keyboard, or navigation area. Then substitute those device-specific coordinates:

```sh
termux-accessibility swipe "$X1" "$Y1" "$X2" "$Y2" "$DISPLAY_ID" 300
```

Do not guess or reuse coordinates from another device, and do not test on an app with controls or sensitive data open.
