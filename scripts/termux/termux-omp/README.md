# omp Android companion

This directory contains the bundled **omp** APK (`com.dotfiles.termuxomp`), its Android source/resources, and the build entry point. It is a separate companion app, not the Termux core app and not the `omp` CLI. The APK is a Stow-ignored repository asset.

The icon resources follow the [LiteRT-Server pattern](https://github.com/anatoli-tsinovoy/LiteRT-Server): a round icon variant is supplied, with a separate monochrome layer for themed icons on Android 13/API 33 and newer. Light/dark palettes follow the launcher's resource configuration, not Termux's theme. A launcher may retain a cached icon across mode changes; this pattern does not guarantee how a particular launcher displays or refreshes the icon.

## Install on Termux

Run `./install.sh` from an interactive native Termux session. It installs the bundled Open in Neovim and omp APKs in sequence after the Termux package and workspace setup. Finish or cancel the first Android installer, return to Termux, and press Enter before the next app installer opens. Cancelling stops setup before the next installer. If the bootstrap has no interactive terminal, it skips the omp installer; run this separately later:

```sh
bash scripts/termux/install-termux-omp.sh
```

The installer stows the Termux helper, preserves native `termux.properties` settings while enabling `allow-external-apps`, and opens Android's package installer. Confirm installation in Android and tap **Open** to approve this app's `com.termux.permission.RUN_COMMAND` request. The installer cannot grant Android permissions or approve installation. Grant `RUN_COMMAND` only to an app you trust: it allows the companion to run its fixed helper as your Termux user.

Termux must support the named-shell `RUN_COMMAND` API used by the app. Source support is verified in official Termux `v0.119.0-beta.1` and newer nightly/beta builds, and in the `0.118.3-kitty.9` fork. Official `v0.118.3` does not provide this named-shell reuse; older versions are not guaranteed to work. Updating or changing Termux signing sources is separate from installing this companion; see the [custom Termux app runbook](../termux-app.md) before switching Termux builds.

The normal bootstrap installs the Termux `tmux` package, but does **not** install the `omp` executable. Install `omp` yourself and make sure `omp` is available on the Termux `PATH` before using the workspace. The APK does not bundle or install the CLI.

## Workspace actions

- Opening **omp** focuses the named Termux session **OMP Workspace**. It runs tmux session `pomp` using the dedicated `tmux -L termux-omp` socket.
- The **New OMP session** launcher shortcut creates a new shell-backed window in that workspace. A cold launch still creates the first `pomp` window. The **Share to OMP** and **Share to new OMP** actions open the existing or new-window mode respectively.
- Detaching from tmux returns successfully so Termux can close the temporary named terminal. Reopening focuses the existing Termux session rather than starting a duplicate. The dedicated socket keeps this app's server separate from the user's default tmux server; do not attach this workspace with plain `tmux attach`.

Share text or attachments from another Android app using either **Share to OMP** or **Share to new OMP**. Plain text is copied verbatim to the Android clipboard. For attachments, the app passes accessible original shared-storage paths where possible and stages provider-only/generated data privately as a fallback. Multiple files are represented as newline-delimited paths; an attachment takes precedence over accompanying caption text. In both modes the app only copies content to the clipboard and opens Termux: it never pastes or executes the shared payload.

Android grants the app Internet permission at install time so it can transfer content from providers that do not expose a readable file path. The app starts a capability-protected stream on `127.0.0.1` only for the import; the Termux helper never follows caller-provided network locations. Files are staged privately under `$HOME/.cache/termux-omp/shares`, not public Downloads. Failed imports remove partial files. Successful imports are pruned after one week during a later import. Remove them sooner with:

```sh
rm -rf -- "$HOME/.cache/termux-omp/shares"
```

## Rebuild the bundled APK

Build on a host with a complete JDK and Android SDK. The APK uses compile SDK 35, target SDK 34, and minimum Android API 26. The builder requires platform `android-35` and build-tools containing `aapt2`, `d8`, `zipalign`, and `apksigner`; it compiles the Java sources and app resources before signing. From the repository root:

```sh
JAVA_HOME=/path/to/jdk \
ANDROID_HOME=/path/to/Android/Sdk \
  scripts/termux/termux-omp/build.sh
```

On the configured host, the concrete build command is:

```sh
ANDROID_HOME=/home/anatoli/Android/Sdk scripts/termux/termux-omp/build.sh
```

The build signs and verifies the APK, then refreshes `scripts/termux/termux-omp/termux-omp.apk`. Its output copy, persistent signing key, and matching password file live under `${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/termux-omp/`. Keep `termux-omp.keystore` and `termux-omp.keystore.pass` private and preserve both on the build host for future in-place Android upgrades. The `omp` key is separate from Open in Neovim's key; never commit signing credentials. Include the rebuilt APK with source changes.
