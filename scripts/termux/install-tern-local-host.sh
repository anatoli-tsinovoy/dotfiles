#!/usr/bin/env bash

install_tern_local_host() (
  set -euo pipefail
  if [[ $# -ne 0 ]]; then
    printf 'Usage: install_tern_local_host (no arguments)\n' >&2
    return 2
  fi
  if [[ "${PREFIX:-}" != /data/data/com.termux/files/usr || "$(uname -m)" != aarch64 ]]; then
    printf 'This installer must run inside native Termux.\n' >&2
    return 1
  fi
  if ! command -v gh >/dev/null 2>&1; then
    printf 'GitHub CLI is required; install it with: pkg install gh\n' >&2
    return 1
  fi

  # Fetch the fork's installer through authenticated GitHub API access. The
  # installer independently verifies its signed release manifest and archive.
  local installer
  installer=$(gh api -H 'Accept: application/vnd.github.raw+json' \
    repos/anatoli-tsinovoy/tern/contents/install.sh)
  TERN_BIN_DIR="$PREFIX/bin" sh -c "$installer"
  if ! "$PREFIX/bin/tern" local status >/dev/null; then
    printf 'The installed tern does not support local hosting. Check the release and %s/bin/tern.\n' "$PREFIX" >&2
    return 1
  fi
  printf 'In the Tern Android app, open Hosts → This device to enroll.\n'
)

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  install_tern_local_host "$@"
fi
