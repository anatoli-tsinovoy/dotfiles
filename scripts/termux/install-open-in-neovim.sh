#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
REPO_DIR="$(cd -- "$SCRIPT_DIR/../.." && pwd -P)"
APK_PATH="${1:-$SCRIPT_DIR/open-in-neovim/open-in-neovim.apk}"
PACKAGE_NAME='com.dotfiles.openinneovim'
APP_LABEL='Open in Neovim'

fail() {
  printf '⚠️  %s\n' "$*" >&2
  exit 1
}

if [[ $# -gt 1 ]]; then
  fail 'Usage: scripts/termux/install-open-in-neovim.sh [prebuilt-apk-path]'
fi
if [[ -z "${TERMUX_VERSION:-}" && "${PREFIX:-}" != *com.termux* ]]; then
  fail 'This installer must run inside native Termux.'
fi
if [[ ! -f "$APK_PATH" || ! -r "$APK_PATH" ]]; then
  fail "APK not found or unreadable: $APK_PATH. The bundled APK is expected at $SCRIPT_DIR/open-in-neovim/open-in-neovim.apk; provide an APK path explicitly to use a different APK."
fi
if ! command -v am >/dev/null 2>&1; then
  fail 'am is unavailable; install or repair the Termux base utilities before opening the APK installer.'
fi

source "$SCRIPT_DIR/install-app-common.sh"
termux_install_prepare "$REPO_DIR" "$SCRIPT_DIR" "$HOME/.local/bin/termux-open-in-neovim" "$APP_LABEL" yes
termux_install_open_apk \
  "$APK_PATH" \
  "$PACKAGE_NAME" \
  "$APP_LABEL" \
  'bash scripts/termux/install-open-in-neovim.sh' \
  "${TERMUX_INSTALL_WAIT_FOR_APPROVAL:-0}"
