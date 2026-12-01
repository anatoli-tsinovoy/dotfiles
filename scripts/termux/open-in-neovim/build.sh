#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec bash "$SCRIPT_DIR/../build-android-app.sh" \
  --app-dir "$SCRIPT_DIR" \
  --app-name open-in-neovim \
  --key-alias open-in-neovim \
  --min-sdk 26 \
  --target-sdk 28 \
  --version-code 1 \
  --version-name 1.0 \
  --key-dname 'CN=Open in Neovim' \
  --repo-apk "$SCRIPT_DIR/open-in-neovim.apk"
