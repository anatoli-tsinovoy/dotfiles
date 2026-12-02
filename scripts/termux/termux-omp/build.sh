#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
exec bash "$SCRIPT_DIR/../build-android-app.sh" \
  --app-dir "$SCRIPT_DIR" \
  --app-name termux-omp \
  --key-alias termux-omp \
  --min-sdk 26 \
  --target-sdk 34 \
  --version-code 4 \
  --version-name 1.3 \
  --key-dname 'CN=Termux OMP' \
  --resource-dir "$SCRIPT_DIR/res" \
  --repo-apk "$SCRIPT_DIR/termux-omp.apk"
