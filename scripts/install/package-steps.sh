#!/usr/bin/env bash
set -euo pipefail

install_omp() {
  curl -fsSL https://omp.sh/install | sh -s -- --binary
}

install_clipssh() {
  curl -fsSL https://raw.githubusercontent.com/samuellawrentz/clipssh/main/install.sh | bash
}

install_termux_font() {
  local font_file="$HOME/.termux/font.ttf"
  local font_marker="$HOME/.termux/.hack-nerd-font-installed"
  local hack_url="https://github.com/ryanoasis/nerd-fonts/releases/latest/download/Hack.zip"
  local tmp_dir cleanup_command

  if [[ -f "$font_file" && -f "$font_marker" ]]; then
    printf 'Termux font already installed\n'
    return 0
  fi

  printf 'Installing Hack Nerd Font for Termux...\n'
  mkdir -p "$HOME/.termux"

  tmp_dir="$(mktemp -d)"
  printf -v cleanup_command 'rm -rf -- %q' "$tmp_dir"
  # shellcheck disable=SC2064 # cleanup_command is safely pre-escaped with %q.
  trap "$cleanup_command" EXIT

  curl -fsSL "$hack_url" -o "$tmp_dir/hack.zip"
  unzip -qp "$tmp_dir/hack.zip" "HackNerdFont-Regular.ttf" >"$tmp_dir/font.ttf"

  # Use the regular, non-mono Nerd Font for the terminal font.
  cp "$tmp_dir/font.ttf" "$font_file"
  touch "$font_marker"

  if command -v termux-reload-settings &>/dev/null; then
    termux-reload-settings
  fi

  printf 'Hack Nerd Font installed\n'
}
