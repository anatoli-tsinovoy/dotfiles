# AGENTS.md - AI Agent Instructions for dotfiles Repository

Personal dotfiles for macOS, Linux, and Termux using GNU Stow for symlink management.

## Quick Reference

```bash
# Bootstrap (detects macOS, native Termux or a supported Linux distribution)
./install.sh                            # Full setup (packages + stow)
./install.sh --force                    # Remove conflicting targets before Stow
./install.sh --plan                     # Show the selected dependency order without applying
./install.sh --plan --target arch --arch x86_64 --container

# Ubuntu shared hosts: preview, then apply as your own user without sudo.
./install.sh --plan --target ubuntu --scope user
./install.sh --scope user

# AL2023: Python 3.9 remains untouched; apply automatically installs Python 3.11.
sudo dnf install -y python3.11          # Install Python 3.11 before a non-mutating preview
./install.sh --plan                     # Native AL2023 preview; --plan does not mutate
./install.sh --plan --target amzn       # Cross-target plan for AL2023

# Verification (NO AUTOMATED TESTS)
bash -n script.sh                       # Syntax check bash
shellcheck script.sh                    # Lint bash (if installed)
zsh -n ~/.zshrc                         # Syntax check zsh after stow
stylua --check nvim/                    # Check lua formatting

# Container testing (recommended for Linux changes)
podman run -it -v ./:/root/dotfiles:ro python:3.13-slim bash
```

## Project Structure

```
dotfiles/
├── install.sh             # Detects the flavor, bootstraps Python if needed, runs the plan
├── packages.toml          # Logical packages and typed per-flavor installers
├── scripts/
│   ├── install/                   # Planner, providers and declarative Bash configuration steps
│   ├── linux/install-binaries.sh  # Source-only vendor installer functions for supported Linux targets
│   ├── macos/macos-defaults.sh     # macOS system preferences
│   └── tailscale-et.sh             # Tailscale + ET setup (mac/linux only)
├── shims/                 # OS-specific binary wrappers
│   ├── linux/.local/bin/  # bat fallback, fd→fdfind, node→bun
│   └── macos/.local/bin/  # docker→podman
├── termux/                # Termux-specific config
│   ├── .termux/           # Termux app settings
│   └── .local/bin/        # Termux-specific helpers
├── zsh/                   # Unified zsh config (ORDER-SENSITIVE)
├── nvim/                  # LazyVim-based Neovim config
├── git/                   # .gitconfig + .gitconfig.macos
├── omniwm/                # OmniWM + Hammerspoon config (macOS only)
├── ghostty/               # Ghostty config and light/dark themes
├── keycastr/              # Not stowed; defaults applied by the macOS configuration step
└── tern/                  # Not stowed; configured on macOS/Linux when `tern` is on PATH
    ├── settings.json      # Keys merged into <tern config dir>/settings.json
    └── themes/*.css       # CSS themes (@import the omp dotfiles-* themes) symlinked into <tern config dir>/themes/
```

## Shell Script Style

```bash
#!/usr/bin/env bash
set -euo pipefail                       # ALWAYS at top

# Logging helpers (emoji prefixes)
log_info() { echo "ℹ️  $*"; }
log_ok() { echo "✅ $*"; }
log_skip() { echo "⏭️  $*"; }
log_warn() { echo "⚠️  $*"; }

command_exists() { command -v "$1" &>/dev/null; }

# IDEMPOTENT pattern - always check before install
install_tool() {
  command_exists tool && { log_skip "tool installed"; return 0; }
  log_info "Installing tool..." && log_ok "tool installed"
}

# Linux vendor installer helpers are in scripts/linux/install-binaries.sh.
```

**Quoting:** Always `"$var"`, `"$@"`. Use `${var:-default}` for defaults.

## Critical: zsh Config Order

The `.zshrc` is **order-sensitive**. Sections must execute in sequence:

1. **PATH setup** - tools available for rest of config
2. **Termux config** - sourced BEFORE compinit (sets fpath for completions)
3. **Oh My Zsh + compinit** - loads plugins and completions
4. **Tool aliases** (bat theming, fzf preview)
5. **Vi-mode keybindings** - resets some bindings
6. **OS-specific config** - `.zshrc.macos`, `.zshrc.linux` sourced at END

**Termux detection:** `is_termux()` checks `$TERMUX_VERSION` or `$PREFIX` containing `com.termux`.

**Startup order (macOS):** `~/.zshenv` → `/etc/zprofile` → `~/.zprofile` → `~/.zshrc`.
`/etc/zprofile` runs `path_helper`, which rebuilds PATH with `/etc/paths` first and
drops Homebrew behind `/usr/bin`. Re-sourcing `~/.zsh/path-macos.zsh` from
`~/.zprofile` restores Homebrew order, so `/usr/bin/env bash` resolves to brew's
bash 5; the `emojify` git pager does not run under Apple's 3.2. The module is
idempotent: `typeset -U path PATH` makes the re-source a reorder.

**Login shell (macOS):** Homebrew's `bin/zsh` (`/opt/homebrew/bin/zsh` on Apple Silicon), registered in `/etc/shells` and
applied by the `set-macos-default-shell` step (needs sudo). `~/.zcompdump` is
keyed by `$ZSH_VERSION` because `compinit -C` skips its own version check and would
otherwise load a dump written by the other zsh.

**GUI launchers** (including `omniwm/.hammerspoon/init.lua` and
`open-in-neovim.applescript`) do not inherit the interactive shell PATH.
Hammerspoon shell bindings prepend Homebrew's bin directories explicitly;
Ghostty commands use `/usr/bin/env` and inherit their caller's environment.

## Stow Package Layout

Packages mirror home directory structure:

```
nvim/.config/nvim/init.lua  →  ~/.config/nvim/init.lua
zsh/.zshrc                  →  ~/.zshrc
termux/.termux/colors.properties → ~/.termux/colors.properties
```

**NEVER use `stow --adopt`** - overwrites repo files with target files.

## OS-Specific Notes

| OS | Package Manager | Binary Names | Notes |
|----|-----------------|--------------|-------|
| macOS | Homebrew | upstream | Uses podman (docker shim provided) |
| Debian / Ubuntu | APT | bat, fdfind | Bat comes from a GitHub release .deb; eza, git-delta, and gitleaks use APT as the primary provider on all architectures, with verified latest-release fallbacks in `~/.local/bin` on arm64/x86_64 only when the APT package is unavailable; shims wrap remaining name mismatches |
| Fedora / Arch | DNF / pacman | upstream | Native catalog variants; not equivalent to the Debian vendor inventory |
| Amazon Linux 2023 (`amzn`) | DNF | upstream | Independent target, not a Fedora alias; base RPM inventory differs from Fedora. Linux hosts and containers on arm64 and x86_64 are supported. Eza uses the verified latest GitHub release in `~/.local/bin`. |
| Termux | pkg | upstream | No sudo, no systemd, skips tailscale-et.sh |

On Linux, `detect_target` reads the distribution's `ID` from `os-release`;
AL2023 is detected natively as `amzn`. Unknown IDs do not fall through to APT.
The AL2023 system Python 3.9 is left untouched. On apply, bootstrap automatically
installs Python 3.11; for a non-mutating preview, install it first with
`sudo dnf install -y python3.11`, then run `./install.sh --plan`. Use
`./install.sh --plan --target amzn` to plan AL2023 from another target.

## Arch light/dark appearance

Search Fuzzel for **Toggle Light/Dark Mode**. The applet stores the preference
in `org.gnome.desktop.interface color-scheme`. Waybar 0.16.0 follows it through
the desktop portal, using `style-light.css` for light and `style.css` otherwise.
Fuzzel and swaylock read the preference when opened. The applet also switches
Mako's light mode and sets the Adwaita variant for GTK3 apps such as Thunar;
Niri reapplies those two settings at login. Use the applet rather than changing
`color-scheme` alone to keep all components in sync. The Polkit agent retains
its dedicated GTK theme.

Waybar's 36 px height and 2 px top margin reserve 38 px together. Keep that
sum unchanged when resizing the bar to preserve Niri's tiled window area.
Waybar's Tern workspace glyph uses a small stowed font built from the same SVG
as OmniWM. Rebuild it with `uv run scripts/linux/build-waybar-tern-font.py`
after changing the SVG.

## Arch Niri Polkit authentication prompt

Niri starts `/usr/lib/polkit-gnome/polkit-gnome-authentication-agent-1` with
`GTK_THEME=Dotfiles-Polkit`. Its GTK3 theme is
`arch-desktop/.local/share/themes/Dotfiles-Polkit/gtk-3.0/gtk.css`, layered on
GTK's built-in Adwaita dark. The theme applies only to the authentication agent,
so other GTK applications are unchanged. Theme changes take effect when the
agent starts in the next Niri session; keep its trusted UI, PAM flow, identities,
details, and authentication behavior intact.

## Android apps in Termux

`scripts/termux/open-in-neovim/` and `scripts/termux/termux-omp/` contain
separate bundled APKs, sources, and build instructions; both are Stow-ignored.
`./install.sh` installs the private Tern host and OMP CLI on release-supported
destinations. The available private assets cover macOS ARM64; Linux x86_64
glibc on Debian, Ubuntu, Ubuntu-user, Fedora, Amazon Linux 2023, and Arch; and
native Termux ARM64. Desktop commands go to `~/.local/bin`; Termux commands go
to `$PREFIX/bin`. Tern uses its signed, version-tagged fork host installer;
OMP uses its private raw release asset and verifies its release digest before
installing it with mode `0755`. GitHub CLI auth with Contents:read access to
both private repositories is required: on Termux, `pkg install gh` then
`gh auth login`, or `GH_TOKEN` with that access. There is no upstream fallback
for unsupported architectures. A non-symlink Tern CLI already at the managed
path is backed up before replacement. The bootstrap still opens separate
Android installers for **Open in Neovim** and **omp**; no new APK is
auto-installed.
The Termux core app is
separate: bootstrap does not install or update it. The [custom Termux app
runbook](scripts/termux/termux-app.md) covers the `kitty-graphics` app fork and
optional Termux:API accessibility forks; neither APK is installed by bootstrap.

The Android installation and `RUN_COMMAND` approvals remain user actions; the
installer cannot silently install apps or grant Android permissions. In an
interactive bootstrap the app prompts are serialized: finish or cancel each
Android installation, return to Termux, and press Enter before the next app is
opened. Cancelling stops setup before another installer opens. Non-interactive
bootstrap skips the omp installer; run
`scripts/termux/install-termux-omp.sh` from an interactive Termux session to
install it later. `scripts/termux/setup-storage.sh` runs native storage setup
only when `~/storage` is absent; existing storage trees are never rebuilt.
Missing access opens Android permission settings instead.

Both installers enable `allow-external-apps` while preserving existing settings
in a regular properties file. Native Termux ignores symlinked
`termux.properties`; setup migrates such settings without overwriting the
symlink target. Reloading is performed with Termux in the foreground.
`RUN_COMMAND` permits trusted companion apps to run commands as the Termux user;
grant it only to these trusted apps.

Normal device bootstrap needs no APK copying, SDK/JDK, or SSH. Maintainers build
the APKs on a host with a JDK and Android SDK platform/build-tools. Both build
scripts share `scripts/termux/build-android-app.sh`:

```sh
ANDROID_HOME=/path/to/Android/Sdk scripts/termux/open-in-neovim/build.sh
ANDROID_HOME=/path/to/Android/Sdk scripts/termux/termux-omp/build.sh
```

Open in Neovim retains Android API 26 minimum, target API 28, and its existing
signing cache at `${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/open-in-neovim/`.
`omp` companion builds with compile SDK 35, target SDK 34, and minimum API 26. Its APK
is refreshed at `scripts/termux/termux-omp/termux-omp.apk`; its distinct
persistent signing key and password live under
`${XDG_CACHE_HOME:-$HOME/.cache}/dotfiles/termux-omp/`. Keep each app's key and
matching `.keystore.pass` outside the repository to preserve upgrades.

Open in Neovim passes original shared-storage paths to
`termux/.local/bin/termux-open-in-neovim` through Termux's `RUN_COMMAND` API and
does not copy files into Downloads. **Open in Neovim** edits the original;
**Show location in Termux** prints its resolved path and opens a shell in its
parent without starting Neovim. Private/cloud providers that expose only a
`content://` URI show the URI and an explanation without importing a copy.

The `omp` companion requires the modern Termux `RUN_COMMAND` named-shell API: source
support is present in official `v0.119.0-beta.1` and newer nightly/beta builds,
and in the verified `0.118.3-kitty.9` fork. Older Termux versions are not
guaranteed to support it. The app uses `RUN_COMMAND` to open/focus a named
Termux session, `OMP Workspace`, running tmux session `pomp` on the dedicated
`tmux -L termux-omp` socket. Its **New OMP session** shortcut requests a new
shell-backed window. Bootstrap supplies Termux `tmux` and, on native Termux ARM64, installs the
private `omp-android-arm64` CLI. Do not attach this workspace through the
default tmux socket.

`Share to OMP` and `Share to new OMP` copy shared text or file paths to the
Android clipboard and open the requested workspace mode; payloads are never
auto-pasted or executed. Generated/inaccessible shared files are privately
staged under `$HOME/.cache/termux-omp/shares`, not Downloads. Failed imports clean
their temporary files; successful staged files are pruned after one week during
a later import and may also be removed manually. The app declares Android
Internet access only for capability-protected `127.0.0.1` stream fallback.

## OmniWM and Hammerspoon

OmniWM is macOS-only. Stow manages Hammerspoon files from `omniwm/.hammerspoon`
under `~/.hammerspoon`, and OmniWM files from `omniwm/.config/omniwm` under
`$config_root/omniwm`. OmniWM's config root is the absolute `$XDG_CONFIG_HOME`, or
`~/.config` when it is unset or relative. The package ships
`omniwm/.config/omniwm/settings.luau` and `shell/shell.luau`.
OmniWM writes through the settings symlink, so UI edits intentionally
update the repository file. Saves of `settings.luau` and its loaded helpers
reload the settings automatically.

The installer backs up conflicting regular files as timestamped
`*.dotfiles-backup-*` siblings. A normal Stow conflict leaves the original
files in place. Compare them with the repository and merge any local edits
you want to keep, then rerun `./install.sh --force` to replace conflicts.
Never use `stow --adopt`.

The shipped OmniShell look is in `omniwm/.config/omniwm/shell/`, especially
`shell/themes/dotfiles.luau` and `shell/lib/look.luau`. Hammerspoon bindings are in
`omniwm/.hammerspoon/init.lua`; Option+Shift+O launches `omniwm/.hammerspoon/ssh-tunnel.sh`.
Generated font and app-map artifacts belong in `$config_root/omniwm/shell/`, outside
the repository. Stow OmniWM with `--no-folding` so those live output paths remain
writable. To rebuild the generated font and app map after changing their overlay
sources, pass the absolute config directory where OmniWM stores its configuration:

```bash
config_root="${XDG_CONFIG_HOME:-}"
if [[ "$config_root" != /* ]]; then config_root="$HOME/.config"; fi
bash scripts/macos/sketchybar-app-font/install-sketchybar-app-font.sh "$config_root"
```

OmniWM needs Accessibility and Input Monitoring permissions; Hammerspoon needs Accessibility.

## Chrome PWAs (macOS)

The `setup-chrome-pwas` step keeps the YouTube and Netflix Chrome PWAs installed. Chrome
installs PWAs silently only through an enforced `WebAppInstallForceList` policy (MDM or an approved
configuration profile; `defaults write` sets recommended level, which this policy ignores), so the
script asks per missing app, opens its site in Chrome and polls
`~/Applications/Chrome Apps.localized/*.app` until the user clicks Install (any key skips).
Apps are matched by `CrAppModeShortcutURL` in their `Info.plist`, since bundle IDs
(`com.google.Chrome.app.<id>`) differ per install. Netflix serves its manifest only when logged in.
Without a terminal on stdin, missing apps are only reported. Add apps to the `apps` array there.

## Tern

Tern is installed from the private fork on supported destinations as described
above. The `apply-tern-settings` step runs on macOS and Linux only when `tern`
is on PATH, and needs `jq`.
The `apply-tern-settings` step runs on macOS and Linux only when `tern` is on PATH, and needs `jq`.
On Arch it also sets Tern's shell to `/usr/bin/zsh`, so new tabs and splits
don't inherit a stale `SHELL=/bin/bash` from an existing desktop session.

- Config dir: the parent of `tern plugin dir`, which honours `$TERN_CONFIG_DIR` and Tern's per-OS
  default (`~/Library/Application Support/Tern` on macOS).
- `settings.json` is not stowed: Tern saves by writing `settings.json.tmp` and renaming it over the
  file (checked in 0.9.34), which replaces a symlink with a regular file. `install.sh` deep-merges
  `tern/settings.json` into the live file instead; repo keys win, other live keys stay. Tern also
  drops keys equal to its defaults on save, so a repo key set to a default disappears from the live
  file after the next UI change without changing behaviour.
- Settings changed in the Tern UI land only in the live file; copy them into `tern/settings.json`
  or the next `install.sh` reverts them.
- `tern/themes/*.css` are only read by Tern, so they are symlinked into `<config dir>/themes/`.

## OMP plugins

`scripts/install/configure-common.sh` lists the personal OMP plugins.
If `omp` is on `PATH`, bootstrap attempts every plugin in that list. All
installs are best effort: bootstrap warns on each failure and continues.
Git runs noninteractively, so SSH sources need working SSH credentials and
preconfigured host trust.

OMP manages `package.json`, `bun.lock`, and `omp-plugins.lock.json` in the
machine's plugin directory (normally `~/.omp/plugins/`). These files are local
state, not tracked or stowed. If an older manifest still lists inaccessible
dependencies, back up the local manifest and remove those entries before
rerunning bootstrap. OMP resolves the whole manifest even when installing
just one plugin.

### Optional work checkout

After successful public setup, `./install.sh` always prints a reminder to run
`~/dotfiles-work/install.sh` if private work setup is needed. The public
installer never invokes or inspects the private installer; `--plan` remains
non-mutating and does not run private setup. `--force` applies only to public
setup.

The separate checkout owns its packages, plugins, and `~/.zshrc.work`. The
personal baseline OMP configuration is `config.yml`; private work settings
belong in `config-work.yml` and `models-work.yml`, not the removed
`personal.yml`. OMP reads `PI_CONFIG_FILES` and `PI_MODELS_FILES` from its agent
`.env`; `pomp` bypasses both overlay lists. Edit work settings in the private
checkout, not via global OMP saves. Neither installer merges YAML into the other
checkout. New OMP installs use real directories. On existing folded installs,
keep runtime data in place and exclude the private links from both Git and Stow.

## TDM (macOS)

Run `./install.sh` on macOS to build and install TDM. The build requires the Xcode
Command Line Tools. In Spotlight, search for `tdm` and open **TDM - Toggle Appearance**
to switch between Light and Dark without disabling Auto or opening Control Center.
TDM relies on a private macOS API and may stop working after a macOS update.

## Ghostty

Ghostty config lives in `ghostty/.config/ghostty/` and stows to `~/.config/ghostty/`.

- Keep `macos-titlebar-style = hidden`; OmniWM still matches the invisible window title used by btop.
- Keep exact light/dark palettes in `themes/Dotfiles Dark` and `themes/Dotfiles Light`; their names must match `theme` in `config`.
- Keep one-off commands out of the global `command` setting. Hammerspoon launches btop, tmux and SSH with `open -na Ghostty.app --args ... -e ...`.
- `scripts/macos/btop/install-btop.sh` builds `/Applications/btop.app` for Spotlight, Raycast, and Alfred.
- Validate the staged config without stowing:

```bash
XDG_CONFIG_HOME="$PWD/ghostty/.config" \
  /Applications/Ghostty.app/Contents/MacOS/ghostty +validate-config
```

## Arch Linux and Niri

Run `./install.sh` as the regular Arch user with `sudo` access, not as root.
Preview the desktop and AUR packages first with:

```sh
./install.sh --plan --target arch --arch x86_64 --host
```

The Arch `et` catalog variant installs Eternal Terminal's combined client/server package from the AUR; installing it does not enable SSH or ET listeners.

The desktop profile targets official x86-64 Arch. It stows the Niri, Waybar,
Mako, Fuzzel, and Ghostty files, and backs up conflicting existing desktop
config files with a `.dotfiles-backup-*` suffix before replacing them with links.
The config honors absolute `XDG_CONFIG_HOME`; otherwise it lives in `~/.config`.
The Arch host installer sets the invoking user's login shell to `/usr/bin/zsh`.
For an existing setup, run `chsh -s /usr/bin/zsh` and log out and back in.
The installer does not configure hardware, enable a display manager, or start
a session. Log in as usual or run
`niri-session` from a local TTY; use `niri validate` to check the live config.

Niri uses Super where OmniWM and Hammerspoon use Option. The named workspaces
and bindings are in `arch-desktop/.config/niri/config.kdl`. Use Super+H/J/K/L to
focus and add Shift to move. Super+1–9 and Super+Ctrl+1–6 select named workspaces;
Shift moves the focused window there. Super+Space opens Fuzzel, as do Super+D
and Super+Shift+M. Super+Shift+Space still opens the Niri overview.
Super+Shift+S selects a screenshot region to copy without writing a file or
enabling clipboard history. The Niri session expands a lone tiled window to
the workspace width and restores its previous width when another tiled window
joins. Floating windows do not count.
Auto-fit sets column widths rather than entering fullscreen. When the tiled
window count changes, it can replace Niri's manual column-maximize state.
Super+Ctrl+Up toggles full column width without hiding Waybar or removing gaps;
Ctrl+Enter is left to terminal apps rather than toggling Ghostty fullscreen.
In an already-running Ghostty instance, reload its config with Ctrl+Shift+,
to apply the unbind without closing terminal sessions.
Niri keeps conventional scrolling direction for both the mouse and touchpad; the
touchpad scroll distance is 65% of the default, and tap-to-click remains disabled.
Super+Ctrl+Shift+L locks with swaylock; swayidle uses the same locker after
five idle minutes and before suspend. The lock screen uses the session's
light or dark palette and a softly blurred copy of `~/Pictures/Wallpapers/orbital-portal.png`
when that image is available. The ring only appears on input, with distinct
keypress and Backspace colors and no divider lines. Niri prepares the cached
backgrounds at startup; to refresh them after changing the wallpaper, run
`sh ~/.local/bin/arch-desktop-prepare-lock-wallpaper`.
Waybar shows Nerd Font glyphs for workspace apps, network, audio, and battery.
The bar labels workspaces 10–15 as a–f without changing their shortcuts.
Hover status glyphs for device names or percentages. Restart Waybar if the
fonts were installed after it started. Mako honors app-specified timeouts
and defaults to five seconds; Super+N dismisses notifications immediately.
Super+G opens regular Chrome; Super+V opens only the WhatsApp Web Chrome app
window. Spotify and YouTube open as Chrome app windows.
There is no equalize-all-columns binding or equivalent for macOS-only app
integrations. Verify monitor routing, media keys, locking, and suspend on
hardware.

When testing the official Arch image under amd64 emulation on Apple Silicon, a
Pacman `error restricting syscalls via seccomp: 22` can be worked around with
`DisableSandboxSyscalls` under `[options]` in the **disposable container's**
`/etc/pacman.conf`. Leave package signature verification, the download user,
and the real Arch machine's configuration unchanged.

## Lua Style (Neovim)

2-space indent, 120 column width. LazyVim plugin format:

```lua
return {
  {
    "author/plugin-name",
    opts = { key = "value" },
  },
}
```

## File Types & Formatters

| Type | Formatter | Notes |
|------|-----------|-------|
| `.sh` | shfmt | shellcheck for linting, `bash -n` for syntax |
| `.lua` | stylua | 2-space indent, 120 cols |
| `.json/.jsonc` | prettier | Use `$schema` when available |
| `.toml` | - | Single quotes, `#` comments |

## Agent Rules

1. **No automated tests** - verify by syntax check and container testing
2. **Edit in repo** - never edit `~/.config/` directly (they're symlinks)
3. **Cross-platform** - preview every affected flavor before changing shared catalog entries
4. **Order matters** - especially in `.zshrc` (Termux before compinit)
5. **Idempotency** - all install functions must be safe to run multiple times
6. **Container detection** - skip lazydocker/docker when inside containers
7. **No sudo on Termux** - use pkg directly, never run_privileged

## Common Patterns

### Adding a package or a configuration step

Add or extend a logical package in `packages.toml`. A variant selects `on` flavors,
optionally `arch` or `container`, then names its installer with `via`. Native
managers keep resolving their own library dependencies. Put dependencies that this
repo owns in `needs`, using logical IDs. A Bun tool needs `bun`; a PyPI CLI uses
`via = 'uv'` and needs `uv`. The catalog uses Bun, not npm, for JavaScript and
TypeScript CLI installs. Use `via = 'bun', package = 'PACKAGE', needs = ['bun']`;
optional Bun fields `minimum_release_age` (positive seconds) and `ignore_scripts`
apply only to variants that declare them. These are not global defaults. A tool
with a Node runtime needs `node` in `needs`. On macOS, `via = 'brew', uv =
'PACKAGE'` lets Bundle invoke `uv tool install` with its existing upgrade and
Python-selection policy. Neither path uses pipx or `uv pip install` to install
tools. Termux retains native `nodejs-lts` as a runtime; the catalog does not
install Pi or manage the manually provided OMP binary. For vendor installers
use `via = 'shell-script'` with a repo-relative `file` and Bash `function`.

To use a second installer only when the primary is unavailable, add an inline
`fallback` table with its own `via`, the normal fields for that provider, and
optional `arch` and `needs`. It applies on the primary variant's targets, only
on the listed architectures if `arch` is set, and cannot declare another
fallback. Shell-script and Bash configuration steps cannot serve as probed
primaries; a shell-script installer can be a fallback. Static `--plan` shows
the primary and the eligible conditional fallback without probing. Both
installers' prerequisites are part of the plan. During apply, native package
managers check availability after repository preparation, and providers that
depend on catalog setup check after that setup. Only confirmed absence selects
the fallback; query errors and failed installs stop the plan.

Use `via = 'github', repo = 'OWNER/REPO', executable = 'BINARY', asset =
'ARCHIVE.tar.gz', member = 'PATH/IN/ARCHIVE'` for a single executable from the
latest stable release of a public GitHub repository. `asset` can also be a table
keyed by architecture (for example, `arm64` and `x86_64`). The asset name must
match exactly. `asset` and `member` support `{tag}` and `{version}` (the tag with
one initial `v` removed); `member` also supports `{asset_stem}` (the selected
asset name without `.tar.gz`). Declare `prepare-local` in `needs` and include
`ca-certificates` on Debian and Ubuntu. The provider requires GitHub's published
SHA-256 for the selected asset and verifies it before installing the one declared
regular archive member to `~/.local/bin`. Missing or invalid digests are errors,
not unavailability. Use vendor installers for other archive formats or layouts
that require more than one installed file.

On Arch, prefer `via = 'pacman'`. For AUR-only packages, declare `via = 'aur'`,
`on = ['arch']`, `package = 'NAME'`, and `needs = ['arch-base-devel', 'git']`.
Set `base` only if the source package base differs from the installed name.
Review the [AUR](https://wiki.archlinux.org/title/Arch_User_Repository)
recipes before installing; they are community-maintained, not signed Arch
repository packages. The installer runs `makepkg` as your user and uses `sudo`
for Pacman operations. It skips an AUR package if it is already installed; this
is bootstrap, not an AUR update manager.

Declare configuration in `scripts/install/configure.toml`, also with `file`,
`function`, `on`, and `needs`. It shares the package DAG: either kind can depend
on the other. `after_packages = true` makes a step wait for every selected
package; reserve it for operations such as preparing Stow targets. Bash
fragments must be safe to source and compatible with Bash 3.2. The installer
calls the function from the checkout root in a fresh strict Bash process; don't
rely on an earlier function's exports or working directory.

Preview with `./install.sh --plan --target FLAVOR`. Target, architecture, and
host/container overrides are plan-only. A plan requires an available
Python 3.11+ and never installs it. Real apply bootstraps Python with the host
package manager if necessary. Debian and Ubuntu can use an isolated uv-managed
runtime when the distro's Python is
too old. Termux upgrades once before package installs, including any Python
bootstrap. Arch performs a full `pacman -Syu` rather than a partial upgrade;
the Python bootstrap can satisfy that upgrade if Python is not yet installed.

### Ubuntu shared hosts

`./install.sh --scope user` is opt-in on x86-64 and arm64 Ubuntu. It installs
tools in your account and does not run APT or set up system services. It needs
`curl`, `git`, `unzip`, `tar`, `gzip`, and working HTTPS trust; commands on
`PATH` can come from cluster modules. If Stow or Zsh is missing, the installer
builds it locally. The Stow build needs Make and Perl; the Zsh build needs
Make, `xz`, and a native C toolchain, but no system ncurses development package.
If Python 3.11+ is missing on apply, the installer can bootstrap a private
Python with uv; `--plan` still requires Python to be available and makes no
changes.

Use `./install.sh --plan --target ubuntu --scope user` to see the local
package selection before applying. In the manifests, `on = ["ubuntu-user"]`
selects this profile; `ubuntu-user` is not a CLI target. `--scope system`
is the default and keeps the normal Ubuntu APT route. Stow handles home
configuration the same way in either scope.

The user profile does not stow the APT-specific `fd` and `bat` shims. If
reusing a home directory with those shims already stowed, unstow that package
first so the shims cannot mask the user-installed commands:
`stow -D -d "$PWD/shims" -t "$HOME" linux` from the repo root.

### Adding new dotfiles
1. Create package: `mkdir -p newpkg/.config/newpkg`
2. Add config files mirroring home structure
3. Add the Stow call to the relevant declarable configuration function and give it the `stow` dependency.
4. Verify: `stow -n -t ~ newpkg` (dry-run)
