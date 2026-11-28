#!/usr/bin/env bash
set -euo pipefail

source "$DOTFILES_ROOT/scripts/install/configure-common.sh"

configure_initialize_git_lfs() {
  if command -v git-lfs &>/dev/null; then
    git lfs install
  fi
}

configure_stow_linux_shims() {
  configure_log_info "Stowing Linux shims..."
  configure_run_stow -t "$HOME" -d "$DOTFILES_ROOT/shims" linux
}
