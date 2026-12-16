#!/usr/bin/env bash
set -euo pipefail

source "$DOTFILES_ROOT/scripts/install/configure-common.sh"

configure_macos_defaults() {
  configure_log_info "Applying macOS defaults..."
  bash "$DOTFILES_ROOT/scripts/macos/macos-defaults.sh"
}

configure_macos_open_in_neovim() {
  configure_log_info "Installing Open in Neovim Finder integration..."
  bash "$DOTFILES_ROOT/scripts/macos/open-in-neovim/install-open-in-neovim.sh"
}

configure_macos_btop() {
  configure_log_info "Installing btop Spotlight integration..."
  bash "$DOTFILES_ROOT/scripts/macos/btop/install-btop.sh"
}

configure_macos_toggle_appearance() {
  configure_log_info "Installing TDM - Toggle Appearance..."
  bash "$DOTFILES_ROOT/scripts/macos/toggle-appearance/install-toggle-appearance.sh"
}

configure_macos_keycastr_settings() {
  local plist="$DOTFILES_ROOT/keycastr/io.github.keycastr.plist"
  local key

  if [[ ! -d /Applications/KeyCastr.app ]]; then
    configure_log_skip "KeyCastr not installed; skipping its settings"
    return 0
  fi
  # plutil's xml1 output indents top-level keys with exactly one tab.
  while IFS= read -r key; do
    defaults write io.github.keycastr "$key" "$(plutil -extract "${key//./\\.}" xml1 -o - "$plist")"
  done < <(sed -n 's|^\t<key>\(.*\)</key>$|\1|p' "$plist")
  configure_log_ok "KeyCastr settings applied from keycastr/io.github.keycastr.plist"
}

configure_macos_config_root() {
  local config_root="${XDG_CONFIG_HOME:-}"
  if [[ "$config_root" != /* ]]; then
    config_root="$HOME/.config"
  fi
  printf '%s\n' "$config_root"
}

configure_backup_omniwm_target() {
  local source_root="$1" target_root="$2"
  local source_file target_file backup base existing comparison suffix

  while IFS= read -r -d '' source_file; do
    target_file="$target_root/${source_file#"$source_root"/}"
    [[ -f "$target_file" && ! -L "$target_file" ]] || continue
    comparison="differs from the repository"
    if cmp -s "$source_file" "$target_file"; then
      comparison="matches the repository"
    fi
    for existing in "$target_file".dotfiles-backup-*; do
      if [[ -f "$existing" && ! -L "$existing" ]] && cmp -s "$target_file" "$existing"; then
        continue 2
      fi
    done
    base="$target_file.dotfiles-backup-$(date '+%Y%m%d%H%M%S')"
    backup="$base"
    suffix=0
    while [[ -e "$backup" || -L "$backup" ]]; do
      suffix=$((suffix + 1))
      backup="$base-$suffix"
    done
    cp -p -- "$target_file" "$backup"
    configure_log_warn "Backed up existing config ($comparison): $target_file -> $backup"
  done < <(find "$source_root" -type f -print0)
}

configure_stow_macos_omniwm() {
  local config_root
  config_root="$(configure_macos_config_root)"
  mkdir -p "$DOTFILES_ROOT/private-macos/.private"
  mkdir -p "$config_root/omniwm"

  # Back up regular files before Stow. Ordinary Stow still refuses conflicts.
  configure_backup_omniwm_target "$DOTFILES_ROOT/omniwm/.hammerspoon" "$HOME/.hammerspoon"
  configure_backup_omniwm_target "$DOTFILES_ROOT/omniwm/.config/omniwm" "$config_root/omniwm"

  configure_log_info "Stowing Hammerspoon configuration..."
  configure_run_stow --no-folding --ignore='^\.config$' -t "$HOME" omniwm
  configure_log_info "Stowing OmniWM configuration..."
  configure_run_stow -d "$DOTFILES_ROOT/omniwm/.config" --no-folding -t "$config_root/omniwm" omniwm
}

configure_macos_sketchybar_font() {
  local config_root
  config_root="$(configure_macos_config_root)"
  configure_log_info "Installing SketchyBar app font..."
  bash "$DOTFILES_ROOT/scripts/macos/sketchybar-app-font/install-sketchybar-app-font.sh" "$config_root"
}

configure_stow_macos_specific() {
  configure_log_info "Stowing macOS-specific dotfiles..."
  configure_run_stow -t "$HOME" ghostty private-macos
  cp "$DOTFILES_ROOT/git/.gitconfig.macos" "$HOME/.gitconfig.local"
}

configure_stow_macos_shims() {
  configure_log_info "Stowing macOS shims..."
  configure_run_stow -t "$HOME" -d "$DOTFILES_ROOT/shims" macos
}

configure_run_privileged() {
  if [[ "${EUID:-$(id -u)}" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

configure_set_macos_default_shell() {
  local brew_prefix shell current

  if ! brew_prefix="$(brew --prefix)" || [[ -z "$brew_prefix" ]]; then
    configure_log_warn "Homebrew prefix unavailable; keeping the current login shell"
    return 0
  fi
  shell="$brew_prefix/bin/zsh"
  if [[ ! -x "$shell" ]]; then
    configure_log_warn "$shell not found; keeping the current login shell"
    return 0
  fi

  if ! grep -qxF "$shell" /etc/shells; then
    configure_log_info "Registering $shell in /etc/shells..."
    printf '%s\n' "$shell" | configure_run_privileged tee -a /etc/shells >/dev/null
  fi

  current="$(dscl . -read "/Users/$USER" UserShell 2>/dev/null | awk '{print $2}')"
  if [[ "$current" == "$shell" ]]; then
    configure_log_ok "Login shell already $shell"
    return 0
  fi

  configure_log_info "Setting login shell to $shell (was ${current:-unknown})..."
  configure_run_privileged chsh -s "$shell" "$USER"
  configure_log_ok "Login shell set to $shell (open a new terminal to apply)"
}

configure_setup_sidenote() {
  local plugin_dir

  if ! plugin_dir="$(omp plugin list --json | jq -er '.npm[] | select(.name == "sidenote" and .enabled) | .path')" || [[ -z "$plugin_dir" ]]; then
    configure_log_warn "Could not locate an enabled Sidenote plugin. Check github-personal SSH access and omp plugin list, then rerun ./install.sh." >&2
    return 0
  fi

  configure_log_info "Registering the Sidenote bridge..."
  if ! bun "$plugin_dir/plugins/sidenote/setup.mjs" omp install; then
    configure_log_warn "Could not register the Sidenote bridge. Run /sidenote-setup in omp to retry." >&2
    return 0
  fi

  configure_log_info "In chrome://extensions, enable Developer mode and click Load unpacked."
  configure_log_info "Press Command+Shift+G and select ~/.local/share/sidenote/companion/chrome."
  configure_log_info "In Chrome, open Sidenote → Choose terminals, save a terminal, then launch omp with Open in."
  configure_log_info "After plugin updates, run /sidenote-setup in omp and reload Sidenote in chrome://extensions."
}

configure_chrome_pwa_installed() {
  local app url
  for app in "$HOME/Applications/Chrome Apps.localized"/*.app; do
    url="$(plutil -extract CrAppModeShortcutURL raw "$app/Contents/Info.plist" 2>/dev/null)" || continue
    [[ "$url" == "$1"* ]] && return 0
  done
  return 1
}

configure_setup_chrome_pwas() {
  local chrome="/Applications/Google Chrome.app" entry name origin url response
  local -a apps=(
    "YouTube|https://www.youtube.com/|https://www.youtube.com/"
    "Netflix|https://www.netflix.com/|https://www.netflix.com/browse"
  )

  if [[ ! -d "$chrome" ]]; then
    configure_log_warn "Google Chrome not found; skipping PWAs"
    return 0
  fi
  for entry in "${apps[@]}"; do
    IFS='|' read -r name origin url <<<"$entry"
    if configure_chrome_pwa_installed "$origin"; then
      configure_log_skip "$name PWA installed"
      continue
    fi
    if [[ ! -t 0 ]]; then
      configure_log_warn "$name PWA missing; run the installer from a terminal to install it"
      continue
    fi
    read -rp "Install the $name PWA through Chrome now? [Y/n] " response
    if [[ "$response" =~ ^[Nn] ]]; then
      configure_log_skip "$name PWA"
      continue
    fi
    open -a "$chrome" "$url"
    configure_log_info "In Chrome: log in if asked, then click Install in the address bar" \
      "(or ⋮ › Cast, save, and share › Install page as app). Press any key to skip."
    until configure_chrome_pwa_installed "$origin"; do
      if read -rsn1 -t 2 _; then
        configure_log_skip "$name PWA"
        continue 2
      fi
    done
    configure_log_ok "$name PWA installed"
  done
}
