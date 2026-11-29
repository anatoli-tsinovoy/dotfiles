#!/usr/bin/env bash
set -euo pipefail

source "$DOTFILES_ROOT/scripts/install/configure-common.sh"

configure_set_arch_default_shell() {
  local shell=/usr/bin/zsh user account
  if [[ "$EUID" -eq 0 ]]; then
    configure_log_skip "Run the Arch installer as your regular user to set the login shell"
    return 0
  fi

  user="$(id -un)"
  account="$(getent passwd "$user")"
  if [[ "${account##*:}" == "$shell" ]]; then
    configure_log_ok "Login shell already $shell for $user"
    return 0
  fi
  if [[ ! -x "$shell" ]] || ! grep -Fxq -- "$shell" /etc/shells; then
    printf 'Arch default shell: %s must be executable and listed in /etc/shells\n' "$shell" >&2
    return 1
  fi

  sudo chsh -s "$shell" "$user"
  configure_log_ok "Login shell set to $shell for $user (log out and back in to apply)"
}

configure_arch_config_root() {
  local config_root="${XDG_CONFIG_HOME:-}"
  if [[ "$config_root" != /* ]]; then
    config_root="$HOME/.config"
  fi
  printf '%s\n' "$config_root"
}

configure_arch_paths_match() {
  local target_path="$1" source_path="$2" target_resolved source_resolved
  target_resolved="$(realpath -e -- "$target_path")" || return 1
  source_resolved="$(realpath -e -- "$source_path")" || return 1
  [[ "$target_resolved" == "$source_resolved" ]]
}

configure_arch_process_stow_targets() {
  local action="$1" source_root="$2" target_root="$3" folded_ghostty="${4:-}"
  local source_file relative target_file relative_parent target_parent source_parent
  local base backup suffix

  if [[ ! -d "$source_root" ]]; then
    configure_log_warn "Missing Arch Stow package directory: $source_root"
    return 1
  fi
  if [[ -L "$target_root" ]]; then
    configure_log_warn "Refusing to Stow through a symlinked configuration root: $target_root"
    return 1
  fi
  source_root="$(cd -- "$source_root" && pwd -P)" || return 1

  while IFS= read -r -d '' source_file; do
    relative="${source_file#"$source_root"/}"
    if [[ -n "$folded_ghostty" && "$relative" == ghostty/* ]]; then
      continue
    fi
    target_file="$target_root/$relative"
    relative_parent="$(dirname -- "$relative")"
    while [[ "$relative_parent" != . ]]; do
      target_parent="$target_root/$relative_parent"
      source_parent="$source_root/$relative_parent"
      if [[ -L "$target_parent" ]]; then
        if ! configure_arch_paths_match "$target_parent" "$source_parent"; then
          configure_log_warn "Refusing to Stow through unrelated symlink: $target_parent"
          return 1
        fi
      elif [[ -e "$target_parent" && ! -d "$target_parent" ]]; then
        configure_log_warn "Refusing to Stow through non-directory target: $target_parent"
        return 1
      fi
      if [[ "$relative_parent" == */* ]]; then
        relative_parent="${relative_parent%/*}"
      else
        relative_parent=.
      fi
    done

    if [[ -e "$target_file" || -L "$target_file" ]]; then
      if configure_arch_paths_match "$target_file" "$source_file"; then
        continue
      fi
      if [[ -L "$target_file" ]]; then
        configure_log_warn "Refusing to replace unrelated symlink: $target_file"
        return 1
      fi
      if [[ ! -f "$target_file" ]]; then
        configure_log_warn "Refusing to replace non-file Stow target: $target_file"
        return 1
      fi
      if [[ "$action" == backup ]]; then
        base="$target_file.dotfiles-backup-$(date '+%Y%m%d%H%M%S')"
        backup="$base"
        suffix=0
        while [[ -e "$backup" || -L "$backup" ]]; do
          suffix=$((suffix + 1))
          backup="$base-$suffix"
        done
        mv -- "$target_file" "$backup"
        configure_log_warn "Backed up existing Arch config: $target_file -> $backup"
      fi
    fi
  done < <(find "$source_root" -type f -print0)
}

configure_stow_arch_desktop() {
  local config_root arch_config_source arch_local_source ghostty_config_source folded_ghostty=""
  local package
  config_root="$(configure_arch_config_root)"
  arch_config_source="$DOTFILES_ROOT/arch-desktop/.config"
  arch_local_source="$DOTFILES_ROOT/arch-desktop/.local"
  ghostty_config_source="$DOTFILES_ROOT/ghostty/.config"
  if [[ -L "$config_root/ghostty" ]] &&
    configure_arch_paths_match "$config_root/ghostty" "$ghostty_config_source/ghostty"; then
    folded_ghostty="$config_root/ghostty"
  fi

  configure_log_info "Checking Arch Stow targets without following unrelated symlinks..."
  configure_arch_process_stow_targets check "$arch_config_source" "$config_root" "$folded_ghostty"
  configure_arch_process_stow_targets check "$arch_local_source" "$HOME/.local"
  configure_arch_process_stow_targets check "$ghostty_config_source" "$config_root"

  if [[ -n "$folded_ghostty" ]]; then
    configure_ensure_real_dir "$folded_ghostty"
  fi

  configure_log_info "Backing up existing Arch desktop config files..."
  configure_arch_process_stow_targets backup "$arch_config_source" "$config_root"
  configure_arch_process_stow_targets backup "$arch_local_source" "$HOME/.local"
  configure_arch_process_stow_targets backup "$ghostty_config_source" "$config_root"

  mkdir -p "$config_root" "$HOME/.local"
  configure_log_info "Stowing Arch desktop config files..."
  for package in niri waybar mako fuzzel ghostty; do
    # Stow links a package's contents, not its top-level directory.
    mkdir -p "$config_root/$package"
    configure_run_stow --no-folding -d "$arch_config_source" -t "$config_root/$package" "$package"
  done
  configure_run_stow --no-folding -d "$ghostty_config_source" -t "$config_root/ghostty" ghostty
  configure_run_stow --no-folding --ignore='^\.config$' -t "$HOME" arch-desktop
}
