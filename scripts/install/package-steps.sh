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

# Private releases require authenticated API access, unlike the public tarball provider.
termux_latest_release() {
  gh api "repos/$1/releases/latest" --jq "$2" || {
    printf 'Cannot read %s releases. Run gh auth login or set GH_TOKEN with Contents:read access.\n' "$1" >&2
    return 1
  }
}

install_termux_tern() {
  local repo="anatoli-tsinovoy/tern"
  local bin="${TERN_BIN_DIR:-$PREFIX/bin}"
  local tag installer version

  tag="$(termux_latest_release "$repo" '.tag_name')"
  version="${tag#v}"
  if [[ -L "$bin/tern" && -x "$bin/tern" ]] &&
    [[ "$("$bin/tern" --version)" == "tern $version ("* ]]; then
    printf 'Tern %s already installed\n' "$version"
    return 0
  fi
  if [[ -e "$bin/tern" && ! -L "$bin/tern" ]]; then
    printf 'Cannot install Tern: move the existing non-link %s/tern first.\n' "$bin" >&2
    return 1
  fi

  # The matching installer verifies the signed manifest and installs libc++ beside tern.
  installer="$(gh api -H 'Accept: application/vnd.github.raw+json' \
    "repos/$repo/contents/install.sh?ref=$tag")"
  TERN_BIN_DIR="$bin" sh -c "$installer" sh --version "$version"
  "$bin/tern" local status >/dev/null
}

install_termux_omp_binary() (
  local repo="anatoli-tsinovoy/oh-my-pi"
  local asset="omp-android-arm64"
  local destination="$PREFIX/bin/omp"
  local release id digest downloaded_digest tmp_file

  release="$(termux_latest_release "$repo" \
    ".assets[] | select(.name == \"$asset\") | [.id, .digest] | @tsv")"
  read -r id digest <<<"$release"
  if [[ ! "$id" =~ ^[0-9]+$ || ! "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]]; then
    printf 'Cannot install omp: latest stable release has no valid SHA-256 digest for %s.\n' "$asset" >&2
    return 1
  fi

  mkdir -p -- "$PREFIX/bin"
  if [[ -f "$destination" && ! -L "$destination" ]]; then
    read -r downloaded_digest _ < <(sha256sum -- "$destination")
    if [[ "sha256:$downloaded_digest" == "$digest" ]]; then
      chmod 0755 -- "$destination"
      printf 'omp already matches the latest stable release\n'
      return 0
    fi
  fi

  tmp_file="$(mktemp "$PREFIX/bin/.omp.XXXXXX")"
  trap 'rm -f -- "$tmp_file"' EXIT
  if ! gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" >"$tmp_file"; then
    printf 'Could not download %s from the latest stable release.\n' "$asset" >&2
    return 1
  fi
  read -r downloaded_digest _ < <(sha256sum -- "$tmp_file")
  if [[ "sha256:$downloaded_digest" != "$digest" ]]; then
    printf 'SHA-256 verification failed for %s; omp was not installed.\n' "$asset" >&2
    return 1
  fi

  chmod 0755 -- "$tmp_file"
  mv -fT -- "$tmp_file" "$destination"
  trap - EXIT
  printf 'Installed omp from the latest stable release\n'
)
