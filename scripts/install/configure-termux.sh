#!/usr/bin/env bash
set -euo pipefail

source "$DOTFILES_ROOT/scripts/install/configure-common.sh"

configure_stow_termux() {
  mkdir -p "$HOME/.termux" "$HOME/.local/bin"
  configure_log_info "Stowing Termux configuration..."
  configure_run_stow --no-folding -t "$HOME" termux
}

configure_initialize_termux_theme() {
  if [[ ! -f "$HOME/.termux/colors.properties" ]]; then
    cp "$HOME/.zsh/termux-themes/dark.properties" "$HOME/.termux/colors.properties"
    echo "dark" >"$HOME/.termux/.current-theme"
    configure_log_ok "Initialized Termux theme to dark"
  fi
}

configure_set_termux_default_shell() {
  if [[ "$(basename "$SHELL")" != "zsh" ]]; then
    configure_log_info "Setting zsh as default shell..."
    chsh -s zsh
    configure_log_ok "Default shell set to zsh (restart Termux to apply)"
  fi
}

configure_setup_termux_storage() {
  bash "$DOTFILES_ROOT/scripts/termux/setup-storage.sh"
}

configure_install_termux_open_in_neovim() {
  local wait_for_approval=0
  configure_log_info "Installing Open in Neovim Android app..."
  if [[ -t 0 ]]; then
    wait_for_approval=1
  fi
  TERMUX_INSTALL_WAIT_FOR_APPROVAL="$wait_for_approval" \
    bash "$DOTFILES_ROOT/scripts/termux/install-open-in-neovim.sh"
}

configure_install_termux_omp() {
  if [[ ! -t 0 ]]; then
    configure_log_warn "Skipping the omp Android installer in non-interactive setup; run scripts/termux/install-termux-omp.sh from an interactive Termux session."
    return 0
  fi
  configure_log_info "Installing omp Android app..."
  bash "$DOTFILES_ROOT/scripts/termux/install-termux-omp.sh"
}
