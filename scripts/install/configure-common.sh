#!/usr/bin/env bash
set -euo pipefail

configure_log_info() { printf '%s\n' "ℹ️  $*"; }
configure_log_ok() { printf '%s\n' "✅ $*"; }
configure_log_warn() { printf '%s\n' "⚠️  $*"; }
configure_log_skip() { printf '%s\n' "⏭️  $*"; }

configure_ensure_real_dir() {
  local dir="$1" target repo
  repo="$(cd -- "$DOTFILES_ROOT" && pwd -P)"

  if [[ -L "$dir" ]]; then
    if ! target="$(cd -- "$dir" 2>/dev/null && pwd -P)"; then
      target=""
    fi
    if [[ -n "$target" && "$target" == "$repo"/* ]]; then
      configure_log_warn "Unfolding stow symlink: $dir -> $target"
      rm -f "$dir"
    else
      configure_log_warn "$dir is a symlink to ${target:-<broken>} (not this repo); stow may report a conflict — rerun with --force to replace it"
    fi
  fi

  mkdir -p "$dir"
}

configure_prepare_local() {
  configure_ensure_real_dir "$HOME/.local"
  configure_ensure_real_dir "$HOME/.local/bin"
}

configure_repo_link() {
  local path="$1" raw target target_dir repo
  [[ -L "$path" ]] || return 1
  raw="$(readlink "$path")" || return 1
  if [[ "$raw" == /* ]]; then
    target="$raw"
  else
    target="$(dirname -- "$path")/$raw"
  fi
  [[ -e "$target" ]] || return 1
  if [[ -d "$target" ]]; then
    target="$(cd -- "$target" 2>/dev/null && pwd -P)" || return 1
  else
    target_dir="$(cd -- "$(dirname -- "$target")" 2>/dev/null && pwd -P)" || return 1
    target="$target_dir/$(basename -- "$target")"
  fi
  repo="$(cd -- "$DOTFILES_ROOT" && pwd -P)" || return 1
  [[ "$target" == "$repo"/* ]]
}
configure_path_in_repo() {
  local path="$1" resolved target_dir repo
  [[ -e "$path" ]] || return 1
  if [[ -d "$path" ]]; then
    resolved="$(cd -- "$path" 2>/dev/null && pwd -P)" || return 1
  else
    target_dir="$(cd -- "$(dirname -- "$path")" 2>/dev/null && pwd -P)" || return 1
    resolved="$target_dir/$(basename -- "$path")"
  fi
  repo="$(cd -- "$DOTFILES_ROOT" && pwd -P)" || return 1
  [[ "$resolved" == "$repo"/* ]]
}


configure_remove_stow_file() {
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || return 0
  if configure_repo_link "$path" || configure_path_in_repo "$path"; then
    configure_log_skip "Keeping existing repository target $path"
    return 0
  fi
  rm -f "$path"
}

configure_remove_stow_dir() {
  local path="$1"
  [[ -e "$path" || -L "$path" ]] || return 0
  if configure_repo_link "$path" || configure_path_in_repo "$path"; then
    configure_log_skip "Keeping existing repository target $path"
    return 0
  fi
  rm -rf "$path"
}

configure_prepare_stow() {
  local path
  configure_log_info "Removing conflicting files before stow..."
  for path in \
    "$HOME/.zshenv" "$HOME/.zshenv.macos" "$HOME/.zshenv.linux" \
    "$HOME/.zprofile" "$HOME/.zshrc" "$HOME/.zshrc.macos" \
    "$HOME/.zshrc.linux" "$HOME/.zshrc.termux" "$HOME/.p10k.zsh" \
    "$HOME/.gitconfig" "$HOME/.vimrc"; do
    configure_remove_stow_file "$path"
  done

  if configure_repo_link "$HOME/.config"; then
    configure_log_skip "Keeping existing stow link $HOME/.config; leaving its contents unchanged"
  else
    for path in "$HOME/.config/nvim" "$HOME/.config/glow"; do
      configure_remove_stow_dir "$path"
    done
    if configure_repo_link "$HOME/.config/btop"; then
      configure_log_skip "Keeping existing stow link $HOME/.config/btop"
    else
      rm -rf "$HOME/.config/btop"
      mkdir -p "$HOME/.config/btop"
      printf '%s\n' 'color_theme = "TTY"' 'theme_background = False' >"$HOME/.config/btop/btop.conf"
    fi
  fi
  configure_remove_stow_file "$HOME/.omp/agent/config.yml"
}

configure_stow_force_cleanup() {
  local target="$HOME" output line conflict path parent target_dir i
  local -a args=("$@")

  for ((i = 0; i < ${#args[@]}; i++)); do
    if [[ "${args[$i]}" == "-t" || "${args[$i]}" == "--target" ]]; then
      i=$((i + 1))
      if [[ $i -lt ${#args[@]} ]]; then
        target="${args[$i]}"
      fi
    fi
  done

  target_dir="$(cd -- "$target" && pwd -P)" || return 1
  output="$(LC_ALL=C stow -n "${args[@]}" 2>&1 || true)"
  while IFS= read -r line; do
    if [[ "$line" =~ existing\ target\ is\ not\ owned\ by\ stow:\ (.+)$ ]] ||
       [[ "$line" =~ cannot\ stow\ .+\ over\ existing\ target\ (.+)\ since\ neither\ a\ link\ nor\ a\ directory\ and\ --adopt\ not\ specified$ ]]; then
      conflict="${BASH_REMATCH[1]}"
      [[ "$conflict" != /* ]] || continue
      path="$target_dir/$conflict"
      [[ -L "$path" || -f "$path" ]] || continue
      parent="$(cd -- "$(dirname -- "$path")" && pwd -P)" || continue
      [[ "$parent" == "$target_dir" || "$parent" == "$target_dir"/* ]] || continue
      configure_log_warn "Force: removing conflicting target $path"
      configure_remove_stow_file "$path"
    fi
  done <<<"$output"
}

configure_run_stow() {
  if [[ "${DOTFILES_STOW_FORCE:-0}" == "1" ]]; then
    configure_stow_force_cleanup "$@"
  fi
  stow "$@"
}

configure_setup_personal_github_ssh() (
  umask 077
  local dir="$HOME/.ssh" config="$HOME/.ssh/config"
  local include='Include ~/.ssh/config.d/dotfiles-github.conf' tmp

  if [[ -L "$dir" || -L "$dir/config.d" || -L "$config" || ( -e "$config" && ! -f "$config" ) ]]; then
    configure_log_warn "Expected real directories and a regular config under $dir; leaving SSH setup untouched."
    return 1
  fi

  mkdir -p "$dir/config.d" || return
  stow --no-folding -d "$DOTFILES_ROOT" -t "$HOME" ssh || return
  if [[ -f "$config" ]] && awk -v include_line="$include" '
    tolower($0) ~ /^[[:space:]]*(host|match)[[:space:]=]/ { exit }
    $0 == include_line { found = 1; exit }
    END { exit !found }
  ' "$config"; then
    return 0
  fi

  tmp="$(mktemp "$dir/.config.XXXXXX")" || return
  trap 'rm -f "$tmp"' EXIT
  if [[ -f "$config" ]]; then
    cp -p "$config" "$tmp" || return
    { printf '%s\n' "$include" && cat "$config"; } >"$tmp" || return
  else
    printf '%s\n' "$include" >"$tmp" || return
  fi
  mv "$tmp" "$config"
)

configure_setup_zsh_plugins() {
  local plugins_dir="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/plugins"
  local plugin_spec plugin plugin_dir repo
  local -a plugins=(
    "zsh-autosuggestions|https://github.com/zsh-users/zsh-autosuggestions.git"
    "zsh-syntax-highlighting|https://github.com/zsh-users/zsh-syntax-highlighting.git"
    "zsh-async|https://github.com/mafredri/zsh-async.git"
  )

  mkdir -p "$plugins_dir"
  for plugin_spec in "${plugins[@]}"; do
    plugin="${plugin_spec%%|*}"
    repo="${plugin_spec#*|}"
    plugin_dir="$plugins_dir/$plugin"
    if [[ -d "$plugin_dir/.git" ]] && git -C "$plugin_dir" rev-parse --is-inside-work-tree &>/dev/null; then
      configure_log_ok "$plugin already installed"
      continue
    fi

    rm -rf "$plugin_dir"
    configure_log_info "Installing $plugin..."
    git clone --depth=1 "$repo" "$plugin_dir"
  done
}

configure_setup_zsh_completions() {
  local completions_dir="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions"
  mkdir -p "$completions_dir"
  if command -v uv &>/dev/null; then
    uv generate-shell-completion zsh >"$completions_dir/_uv"
  fi
  if command -v omp &>/dev/null; then
    omp completions zsh >"$completions_dir/_omp"
  fi
  if command -v glow &>/dev/null; then
    glow completion zsh >"$completions_dir/_glow"
  fi
  if command -v starship &>/dev/null; then
    starship completions zsh >"$completions_dir/_starship"
  fi
  if [[ -s "$HOME/.bun/_bun" ]]; then
    cp "$HOME/.bun/_bun" "$completions_dir/_bun"
  fi
}

configure_noninteractive_git() {
  local ssh_command="${GIT_SSH_COMMAND:-}"
  if [[ -z "$ssh_command" ]]; then
    ssh_command=$(git config --get core.sshCommand) || ssh_command=
    if [[ -z "$ssh_command" && -n "${GIT_SSH:-}" ]]; then
      printf -v ssh_command '%q' "$GIT_SSH"
    fi
  fi

  GIT_SSH_COMMAND="${ssh_command:-ssh} -o BatchMode=yes" GIT_TERMINAL_PROMPT=0 "$@"
}

configure_setup_omp_plugins() {
  local plugin
  local -a remote_plugins=(
    "github:anatoli-tsinovoy/omp-seance"
    "github:anatoli-tsinovoy/omp-prompt-stash"
    "github:anatoli-tsinovoy/omp-cache-miss-oof"
    "github:anatoli-tsinovoy/omp-slack"
    "github:anatoli-tsinovoy/omp-gdrive"
    "github:anatoli-tsinovoy/omp-phone"
    "ssh://git@github.com/anatoli-tsinovoy/omp-obsidian.git"
    "ssh://git@github.com/anatoli-tsinovoy/omp-notion.git"
  )
  if ! command -v omp &>/dev/null; then
    configure_log_skip "oh-my-pi not available; skipping OMP plugins"
    return 0
  fi

  configure_log_info "Installing OMP plugins..."
  for plugin in "${remote_plugins[@]}"; do
    if ! configure_noninteractive_git omp plugin install "$plugin"; then
      configure_log_warn "Could not install OMP plugin $plugin; continuing." >&2
    fi
  done
}

configure_apply_tern_settings() {
  local repo_settings="$DOTFILES_ROOT/tern/settings.json"
  local plugins dir live merged target="${DOTFILES_TARGET:-}"

  if ! command -v tern &>/dev/null; then
    configure_log_skip "tern not on PATH; skipping Tern settings"
    return 0
  fi
  if ! command -v jq &>/dev/null; then
    configure_log_warn "jq not found; skipping Tern settings"
    return 0
  fi
  plugins="$(tern plugin dir)"
  dir="$(dirname -- "$plugins")"
  live="$dir/settings.json"
  mkdir -p "$dir"
  [[ -f "$live" ]] || echo '{}' >"$live"

  merged="$(jq -s --arg target "$target" '.[0] * .[1] * (if $target == "arch" then {shell: "/usr/bin/zsh"} else {} end)' "$live" "$repo_settings")"
  printf '%s\n' "$merged" >"$live"
  configure_log_ok "Tern settings merged from tern/settings.json"

  mkdir -p "$dir/themes"
  ln -sfn "$DOTFILES_ROOT"/tern/themes/*.css "$dir/themes/"
  configure_log_ok "Tern CSS themes linked from tern/themes"
}

configure_stow_common() {
  configure_log_info "Stowing common dotfiles..."
  configure_run_stow -t "$HOME" nvim git claude glow tmux
  # Keep existing folded trees intact: they may contain live databases and keys.
  if [[ "$HOME/.omp/agent" -ef "$DOTFILES_ROOT/omp/.omp/agent" ]]; then
    configure_log_skip "Keeping existing folded OMP configuration"
  else
    configure_run_stow --no-folding -t "$HOME" omp
  fi
  configure_setup_personal_github_ssh
}

configure_stow_zsh() {
  configure_log_info "Stowing zsh configuration..."
  configure_ensure_real_dir "$HOME/.local"
  configure_ensure_real_dir "$HOME/.local/bin"
  configure_run_stow -t "$HOME" zsh
}
configure_touch_gitconfig_local() {
  touch "$HOME/.gitconfig.local"
}

configure_setup_tailscale_et() {
  configure_log_info "Optional: Tailscale + Eternal Terminal setup (requires confirmation)..."
  bash "$DOTFILES_ROOT/scripts/tailscale-et.sh" || true
}
