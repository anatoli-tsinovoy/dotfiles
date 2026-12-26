#!/usr/bin/env bash
set -euo pipefail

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
fork_latest_release() {
  gh api "repos/$1/releases/latest" --jq "$2" || {
    printf 'Cannot read %s releases. Run gh auth login or set GH_TOKEN with Contents:read access.\n' "$1" >&2
    return 1
  }
}

install_fork_tern() {
  local repo="anatoli-tsinovoy/tern"
  local bin="$HOME/.local/bin" dir="${TERN_INSTALL_DIR:-}" exe tag installer version backup
  if [[ "$DOTFILES_TARGET" == macos ]]; then
    # The bundle installer normally creates the CLI link only on first GUI launch.
    # Use its destination policy so the settings step can use the CLI immediately.
    if [[ -z "$dir" ]]; then
      if [[ -d /Applications/Tern.app || ( ! -d "$HOME/Applications/Tern.app" && -w /Applications ) ]]; then
        dir=/Applications
      else
        dir="$HOME/Applications"
      fi
    fi
    exe="$dir/Tern.app/Contents/MacOS/tern"
  else
    if [[ "$DOTFILES_TARGET" == termux ]]; then
      bin="$PREFIX/bin"
    fi
    bin="${TERN_BIN_DIR:-$bin}"
    dir="${dir:-$HOME/.local/share/tern/build}"
    exe="$dir/tern"
  fi

  if [[ -d "$bin/tern" ]]; then
    printf 'Cannot install Tern: %s/tern is a directory.\n' "$bin" >&2
    return 1
  fi
  tag="$(fork_latest_release "$repo" '.tag_name')"
  version="${tag#v}"
  if [[ -x "$exe" && "$("$exe" --version)" == "tern $version ("* ]]; then
    printf 'Tern %s already installed\n' "$version"
  else
    # The matching installer verifies the signed manifest and installs the complete bundle.
    installer="$(gh api -H 'Accept: application/vnd.github.raw+json' \
      "repos/$repo/contents/install.sh?ref=$tag")"
    TERN_INSTALL_DIR="$dir" TERN_BIN_DIR="$bin" sh -c "$installer" sh --version "$version"
  fi
  [[ -x "$exe" ]] || { printf 'Missing Tern executable: %s\n' "$exe" >&2; return 1; }
  if [[ "$DOTFILES_TARGET" == termux ]]; then
    "$exe" local status >/dev/null
  fi

  # Older Linux installs put a standalone executable here instead of a link.
  mkdir -p "$bin"
  if [[ -e "$bin/tern" && ! -L "$bin/tern" ]]; then
    backup="$bin/tern.dotfiles-backup-$(date +%Y%m%d%H%M%S)-$$"
    mv "$bin/tern" "$backup"
    printf 'Backed up existing Tern CLI to %s\n' "$backup"
  fi
  if [[ ! "$bin/tern" -ef "$exe" ]]; then
    ln -sfn "$exe" "$bin/tern"
  fi
}

fork_sha256() {
  local sum
  if command -v sha256sum >/dev/null 2>&1; then
    sum="$(sha256sum <"$1")" || return 1
  else
    sum="$(shasum -a 256 <"$1")" || return 1
  fi
  printf 'sha256:%s\n' "${sum%% *}"
}

install_fork_omp() (
  local repo="anatoli-tsinovoy/oh-my-pi"
  local bin="$HOME/.local/bin" asset destination release id digest tmp_file
  case "$DOTFILES_TARGET" in
    termux) asset=omp-android-arm64; bin="$PREFIX/bin" ;;
    macos) asset=omp-darwin-arm64 ;;
    *) asset=omp-linux-x64 ;;
  esac
  destination="$bin/omp"
  if [[ -d "$destination" ]]; then
    printf 'Cannot install omp: %s is a directory.\n' "$destination" >&2
    return 1
  fi
  release="$(fork_latest_release "$repo" \
    ".assets[] | select(.name == \"$asset\") | [.id, .digest] | @tsv")"
  read -r id digest <<<"$release"
  if [[ ! "$id" =~ ^[0-9]+$ || ! "$digest" =~ ^sha256:[[:xdigit:]]{64}$ ]]; then
    printf 'Cannot install omp: latest stable release has no valid SHA-256 digest for %s.\n' "$asset" >&2
    return 1
  fi

  mkdir -p "$bin"
  if [[ -f "$destination" && ! -L "$destination" && "$(fork_sha256 "$destination")" == "$digest" ]]; then
    chmod 0755 "$destination"
    printf 'omp already matches the latest stable release\n'
    return 0
  fi

  tmp_file="$(mktemp "$bin/.omp.XXXXXX")"
  trap 'rm -f -- "$tmp_file"' EXIT
  if ! gh api -H 'Accept: application/octet-stream' "repos/$repo/releases/assets/$id" >"$tmp_file"; then
    printf 'Could not download %s from the latest stable release.\n' "$asset" >&2
    return 1
  fi
  if [[ "$(fork_sha256 "$tmp_file")" != "$digest" ]]; then
    printf 'SHA-256 verification failed for %s; omp was not installed.\n' "$asset" >&2
    return 1
  fi

  chmod 0755 "$tmp_file"
  mv -f "$tmp_file" "$destination"
  trap - EXIT
  printf 'Installed omp from the latest stable release\n'
)
