# Custom Termux app: Kitty graphics

This runbook covers the `anatoli-tsinovoy/termux-app` `kitty-graphics` source branch. The core Termux Android app is separate from this repository's Termux bootstrap. [`./install.sh`](../../install.sh) installs Termux packages, stows dotfiles, configures the shell/storage, and installs the separate Open in Neovim and `omp` companion APKs; it does **not** install or update the Termux core app.

For an ordinary Termux install, F-Droid remains the default. Switch to this custom build only if you want its experimental Kitty graphics/clipboard changes and accept the source-signature migration below.

## Source and signatures

- [Fork repository](https://github.com/anatoli-tsinovoy/termux-app)
- [`kitty-graphics` branch and fork README](https://github.com/anatoli-tsinovoy/termux-app/tree/kitty-graphics)

Use the source-build procedure below. The fork README's generic GitHub release/Actions links point to upstream `termux/termux-app`; this runbook does not rely on or claim any APK release artifacts for the fork.

The debug APK is signed with the public GitHub test key from `app/testkey_untrusted.jks`. It can update a Termux install signed with that same key, but **cannot update an F-Droid-signed install**. Android also requires Termux and its plugin apps (Termux:API, Boot, Float, Styling, Tasker, Widget) to use matching signing keys. Do not mix F-Droid plugin APKs with the test-key app, or vice versa.

If switching from F-Droid, back up before uninstalling. Termux app uninstall removes its private data, including `$HOME` and `$PREFIX`; installing the custom APK over F-Droid will fail with a signature mismatch. Uninstall the F-Droid Termux app and every installed Termux plugin from Android Settings before installing a different signing source. If you need plugins afterward, install only matching-signature builds; this app build does not provide fork plugin APKs.

### Back up before a source migration

Run this inside the existing Termux app. Approve the storage permission prompt. The archives are written to Android shared storage under `Download`, **outside Termux's private app storage**, so they survive uninstall. Check that both archives were created and copy them to another safe location before uninstalling; they contain private files such as SSH keys and package data.

```sh
(
  set -eu
  : "${PREFIX:?Run this command inside Termux}"
  termux-setup-storage
  backup_dir="$HOME/storage/shared/Download/termux-backup-$(date +%Y%m%d-%H%M%S)"
  mkdir -p "$backup_dir"
  tar -czf "$backup_dir/home.tar.gz" -C "$HOME" .
  tar -czf "$backup_dir/prefix.tar.gz" -C "$PREFIX" .
  tar -tzf "$backup_dir/home.tar.gz" >/dev/null
  tar -tzf "$backup_dir/prefix.tar.gz" >/dev/null
  printf 'Verified backup archives in: %s\n' "$backup_dir"
)
```

These archives preserve files from both Termux home and the package prefix; they do not preserve Android app-private state, permissions, or plugin installation/signatures. Treat them as recovery material, not a guaranteed app migration: after installing a different source, review what to restore, and expect to reinstall packages or repair configuration. In particular, do not blindly overlay an old `$PREFIX` onto a new bootstrap and assume every package will work.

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

With USB debugging enabled and the device authorized, use `adb install -r` only when the installed Termux app has the same test-key signature. This updates the existing app without first uninstalling it:

```sh
cd "$HOME/termux-app"
adb install -r app/build/outputs/apk/debug/termux-app_apt-android-7-debug_universal.apk
```

A signature mismatch is not fixed by `-r`; do not uninstall before the backup and plugin checks above. For a source migration, uninstall all old-source Termux/plugin apps first, then perform a plain initial install of the built APK and install only matching-signature plugins if needed. The test key is public, not a private publisher identity; only install builds from source you trust.

For that initial install, run on the authorized ADB host:

```sh
adb install app/build/outputs/apk/debug/termux-app_apt-android-7-debug_universal.apk
```

## Apply the dotfiles configuration

After installing/updating the app, apply the current dotfiles checkout from a fresh native Termux shell:

For a fresh environment without a dotfiles checkout, first clone this repository:

```sh
pkg install git
git clone https://github.com/anatoli-tsinovoy/dotfiles.git "$HOME/dotfiles"
```

Keep an existing/restored checkout rather than cloning over it. Then run:

```sh
cd "$HOME/dotfiles"
./install.sh
```

On Termux, the installer installs `TermuxPkgfile` packages, stows common and Termux configuration (including tmux), sets zsh as the default shell when needed, handles shared-storage setup, and installs the separate Open in Neovim and `omp` helper APKs. It does not install this custom Termux core APK. Open a fresh Termux session after it completes; if tmux is already running, reload its configuration with the configured prefix-`R` binding (normally `Ctrl-b R`) or run `tmux source-file ~/.tmux.conf`.
See the [`omp` companion instructions](termux-omp/README.md) for its named-session support, manual `omp` command requirement, share behavior, and signing/build details. In an interactive bootstrap, complete the Open in Neovim Android installer before the `omp` installer opens. A non-interactive bootstrap skips the `omp` installer; run `scripts/termux/install-termux-omp.sh` from an interactive Termux session later.

The current dotfiles configuration already has `set -g set-clipboard on` and `set -g allow-passthrough on` in [`tmux/.tmux.conf`](../../tmux/.tmux.conf). The `native-termux-clipboard` dotfiles branch is not merged into the current `main` history, but the current checkout already has these settings and does not load the old private `terminal-clipboard` tmux proxy. That branch also contains unrelated changes; do not switch to it just to use this app or enable passthrough. Installing the APK first and opening a fresh native Termux session is the relevant activation order.

## Managed Tern local host (opt-in)

The regular dotfiles bootstrap does not install Tern. To install the fork's native Termux arm64 binary for managed local-host support, first install and authenticate GitHub CLI with read access to the private `anatoli-tsinovoy/tern` repository, then run this explicitly from native Termux:

```sh
pkg install gh jq curl openssl-tool tar gzip
gh auth login --hostname github.com
cd "$HOME/dotfiles"
scripts/termux/install-tern-local-host.sh
```

The wrapper fetches the fork's unmodified `install.sh` through authenticated GitHub API access. That installer downloads only the Termux arm64 release and verifies the fork's signed manifest plus archive digest before installation. It installs under `~/.local/share/tern/build` and links `tern` into `$PREFIX/bin`; it leaves a pre-existing non-symlink `$PREFIX/bin/tern` untouched. Re-running the wrapper installs the current stable release in the same managed location. Tern's settings and session data remain in their normal locations; do not point `TERN_INSTALL_DIR` at a directory containing unrelated data. This is an explicit install, not part of `./install.sh`.

Install the matching Android client from the fork's private releases. In Termux,
enable `allow-external-apps=true` as for the companion below. In Tern, open
**Hosts → This device** and grant Termux command access only to a trusted build:
it allows running commands as your Termux user. Tern starts its own loopback
listener; don't run `tern remote serve` on port 8376 at the same time.

Use **Tern** to share into the local omp workspace or **New Tern tab** for a
fresh tab. These are separate from **Share to OMP** and **Share to new OMP**.
Install `omp` separately in Termux. Shared content is not executed or submitted.

### Personal OMP phone access (opt-in)

`omp-phone` is part of the personal OMP plugin setup when `omp` is available. To set it up manually, install the matching-signer accessibility Termux:API APK and the `termux-accessibility` CLI using the instructions below, then start a fresh OMP session. The plugin exposes `/phone`, which is **off by default for every session**; enable only the session you intend to use with `/phone on`, and use `/phone off` when done. Installing the APK or CLI does not enable Android's accessibility service. Enable **Termux:API** manually in Android **Settings → Accessibility** only if you choose to grant that sensitive access. Keep that service disabled when not using phone control.

## `omp` companion

The separate `omp` companion requires the newer named-shell `RUN_COMMAND` API:
official Termux `v0.119.0-beta.1` or newer nightly/beta builds, or the verified
`0.118.3-kitty.9` fork. Older versions are not guaranteed to support it. The
app and its `RUN_COMMAND`/loopback share-import behavior are documented in the
[`omp` README](termux-omp/README.md). Install the `omp` command yourself
and ensure it is on Termux's `PATH`; the Android companion APK does not provide
the CLI.

## Kitty graphics and clipboard limits

The fork implements an experimental **subset**, not the complete Kitty graphics protocol. Verified transport is direct terminal output and one tmux layer with `allow-passthrough` enabled; nested tmux is unsupported. A sample command from the fork README is:

```sh
timg -pk image.jpg
```

Supported actions/data include transmit, transmit-and-display, display, query, and delete with PNG, raw RGB, or raw RGBA data, including chunked transfers and common placement/cropping operations. File, temporary-file, and shared-memory transmission, zlib compression, animation, composition, arbitrary placeholder-addressed placement, z-index, and pixel offsets are not supported.

The fork's kitty.9 OSC 52 path sends clipboard text to Android's `ClipboardManager`; the README says the old private tmux clipboard workaround is no longer needed. Android's own clipboard transaction limits still apply. This app-level Kitty clipboard path is separate from the `termux-clipboard-set`/`termux-clipboard-get` shell commands, which still require the matching Termux:API companion app.

## Termux:API accessibility fork

This opt-in feature is separate from the Kitty graphics app and is used by the personal OMP `omp-phone` plugin. It pairs the [`accessibility` Termux:API app fork](https://github.com/anatoli-tsinovoy/termux-api/tree/accessibility) with the [`accessibility` CLI fork](https://github.com/anatoli-tsinovoy/termux-api-package/tree/accessibility). It does not change `./install.sh` or replace the existing `termux-api` package/CLI; the setup below adds only `termux-accessibility` under `~/.local/bin`. Neither installing the APK nor installing the CLI enables the Android accessibility service; that is a separate manual, user-consented Android Settings action.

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
