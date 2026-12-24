#!/usr/bin/env bash
set -euo pipefail

usage() {
  cat <<'EOF'
Usage: ./install.sh [--scope system|user] [--force]
       ./install.sh --plan [--scope system|user] [--target FLAVOR] [--arch ARCH] [--container | --host]

Flavors: macos, debian, ubuntu, termux, fedora, amzn, arch
  --scope   system (default), or user for an unprivileged Ubuntu install
  --force   Remove conflicts reported by Stow before linking
  --plan    Print the selected package and configuration order; change nothing
EOF
}

detect_target() {
  if [[ -n "${TERMUX_VERSION:-}" ]] || [[ "${PREFIX:-}" == *com.termux* ]]; then
    echo termux
    return
  fi

  case "$(uname -s)" in
    Darwin) echo macos ;;
    Linux)
      local ID='' VERSION_ID=''
      if [[ -r /etc/os-release ]]; then
        source /etc/os-release
      elif [[ -r /usr/lib/os-release ]]; then
        source /usr/lib/os-release
      fi
      if [[ "$ID" == amzn && "$VERSION_ID" != 2023 ]]; then
        echo unknown
      else
        echo "${ID:-unknown}"
      fi
      ;;
    *) echo unknown ;;
  esac
}

run_privileged() {
  if [[ "$EUID" -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Called by run.py after validating the apply plan when Python already exists.
ensure_homebrew() {
  if command -v brew >/dev/null; then
    return
  fi
  if ! xcode-select -p >/dev/null 2>&1; then
    echo "Install the Xcode Command Line Tools, then rerun ./install.sh." >&2
    xcode-select --install
    return 1
  fi

  local installer
  installer="$(curl -fsSL https://raw.githubusercontent.com/Homebrew/install/HEAD/install.sh)"
  /usr/bin/env bash -c "$installer"
}

bootstrap_cache_dir() {
  printf '%s/.cache/dotfiles-package-catalog\n' "$HOME"
}

find_python() {
  local name interpreter cache_dir
  for name in python3 python3.14 python3.13 python3.12 python3.11 python; do
    interpreter="$(command -v "$name")" || continue
    # Apple's placeholder interpreter can open an installer dialog.
    if [[ "$interpreter" == /usr/bin/python3 && "$(uname -s)" == Darwin ]] &&
      ! xcode-select -p >/dev/null 2>&1; then
      continue
    fi
    if "$interpreter" -E -S -B -c 'import graphlib, tomllib' >/dev/null 2>&1; then
      printf '%s\n' "$interpreter"
      return
    fi
  done

  cache_dir="$(bootstrap_cache_dir)"
  for interpreter in "$HOME/.local/bin/python3.11" "$cache_dir/python/bin/python3.11"; do
    [[ -x "$interpreter" ]] || continue
    if "$interpreter" -E -S -B -c 'import graphlib, tomllib' >/dev/null 2>&1; then
      printf '%s\n' "$interpreter"
      return
    fi
  done
  return 1
}

install_python() {
  case "$1" in
    macos) ensure_homebrew && brew install python3 ;;
    debian | ubuntu) run_privileged apt-get update && run_privileged apt-get install -y python3 ;;
    termux) pkg upgrade -y && pkg install -y python ;;
    fedora) run_privileged dnf install -y python3 ;;
    amzn) run_privileged dnf install -y python3.11 ;;
    arch) run_privileged pacman -Syu --needed --noconfirm python ;;
  esac
}

install_uv_python() {
  local scope="$1" cache_dir uv
  cache_dir="$(bootstrap_cache_dir)"
  if [[ "$scope" == system ]]; then
    run_privileged apt-get install -y curl ca-certificates
  fi

  uv="$(command -v uv || true)"
  if [[ -z "$uv" ]]; then uv="$HOME/.local/bin/uv"; fi
  if [[ ! -x "$uv" ]]; then uv="$cache_dir/uv/bin/uv"; fi
  if [[ ! -x "$uv" ]]; then
    if [[ "$scope" == user ]] && ! command -v curl >/dev/null; then
      echo "install: bootstrapping Python requires curl with working HTTPS or an existing uv; provide either, or put Python 3.11+ on PATH" >&2
      return 1
    fi
    printf '%s\n' "install: downloading uv for Python bootstrap" >&2
    curl -fsSL https://astral.sh/uv/install.sh |
      env UV_UNMANAGED_INSTALL="${uv%/*}" sh || {
      echo "install: could not download uv; check HTTPS connectivity and trusted certificates, or put uv on PATH" >&2
      return 1
    }
  fi

  printf '%s\n' "install: installing managed Python 3.11 with uv" >&2
  UV_PYTHON_INSTALL_DIR="$cache_dir/python" \
    UV_PYTHON_BIN_DIR="$cache_dir/python/bin" \
    "$uv" python install 3.11 || {
    echo "install: uv could not install Python 3.11; repair the uv bootstrap or put Python 3.11+ on PATH" >&2
    return 1
  }
}

main() {
  local root target="" arch="" machine="" scope=system interpreter plan=0 force=0 termux_upgraded=0 arch_upgraded=0
  root="$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)"
  while [[ $# -gt 0 ]]; do
    case "$1" in
      --plan) plan=1 ;;
      --force) force=1 ;;
      --target | --arch | --scope)
        if [[ $# -lt 2 || -z "$2" || "$2" == -* ]]; then
          echo "install: $1 requires a value" >&2
          return 2
        fi
        case "$1" in
          --target) target="$2" ;;
          --arch) arch="$2" ;;
          --scope) scope="$2" ;;
        esac
        shift
        ;;
      --container | --host)
        if [[ -n "$machine" && "$machine" != "$1" ]]; then
          echo "install: --container and --host are mutually exclusive" >&2
          return 2
        fi
        machine="$1"
        ;;
      -h | --help) usage; return ;;
      *) echo "install: unknown argument: $1" >&2; usage >&2; return 2 ;;
    esac
    shift
  done

  if [[ "$plan" -eq 0 && ( -n "$target" || -n "$arch" || -n "$machine" ) ]]; then
    echo "install: --target, --arch, --container, and --host require --plan" >&2
    return 2
  fi
  target="${target:-$(detect_target)}"
  case "$target" in
    macos | debian | ubuntu | termux | fedora | amzn | arch) ;;
    *) echo "install: unsupported flavor: $target" >&2; return 2 ;;
  esac

  case "$scope" in
    system | user) ;;
    *) echo "install: unsupported scope: $scope (expected system or user)" >&2; return 2 ;;
  esac
  if [[ "$scope" == user ]]; then
    if [[ "$target" != ubuntu ]]; then
      echo "install: --scope user is only available on Ubuntu" >&2
      return 2
    fi
    if [[ "$plan" -eq 0 ]]; then
      if [[ "$EUID" -eq 0 ]]; then
        echo "install: --scope user must not run as root; rerun as your regular user" >&2
        return 2
      fi
      case "$(uname -m)" in
        aarch64 | arm64 | amd64 | x86_64) ;;
        *) echo "install: --scope user supports only arm64 and x86_64" >&2; return 2 ;;
      esac
    fi
  fi

  if [[ "$(uname -s)" == Darwin ]]; then
    case "$(uname -m)" in
      arm64) export PATH="/opt/homebrew/bin:/opt/homebrew/sbin:$PATH" ;;
      x86_64) export PATH="/usr/local/bin:/usr/local/sbin:$PATH" ;;
    esac
  fi

  if ! interpreter="$(find_python)"; then
    if [[ "$plan" -eq 1 ]]; then
      echo "install: --plan requires Python 3.11 or newer; nothing was changed" >&2
      if [[ "$target" == amzn ]]; then
        echo "install: Amazon Linux 2023 hint: sudo dnf install -y python3.11" >&2
      fi
      return 1
    fi
    if [[ "$scope" == user ]]; then
      install_uv_python "$scope"
      interpreter="$(find_python)" || interpreter=
    else
      install_python "$target"
      if [[ "$target" == arch ]]; then
        arch_upgraded=1
      fi
      if [[ "$target" == termux ]]; then
        termux_upgraded=1
      fi
      if ! interpreter="$(find_python)" && [[ "$target" == debian || "$target" == ubuntu ]]; then
        install_uv_python "$scope"
        interpreter="$(find_python)" || interpreter=
      fi
    fi
    if [[ -z "$interpreter" ]]; then
      echo "install: Python 3.11 or newer is required; install it and rerun" >&2
      return 1
    fi
  fi

  local args=(--target "$target" --scope "$scope")
  if [[ "$plan" -eq 1 ]]; then args+=(--plan); fi
  if [[ "$force" -eq 1 ]]; then args+=(--force); fi
  if [[ -n "$arch" ]]; then args+=(--arch "$arch"); fi
  if [[ -n "$machine" ]]; then args+=("$machine"); fi
  if [[ "$arch_upgraded" -eq 1 ]]; then args+=(--arch-upgraded); fi
  if [[ "$termux_upgraded" -eq 1 ]]; then args+=(--termux-upgraded); fi
  "$interpreter" -E -S -B "$root/scripts/install/run.py" "${args[@]}" || return

  # The optional checkout owns its own packages and links. Never forward --force.
  local work="$HOME/dotfiles-work/install.sh"
  if [[ -x "$work" ]]; then
    if [[ "$plan" -eq 1 ]]; then
      printf 'work: %s (optional, after public setup)\n' "$work"
    else
      "$work"
    fi
  fi
}

if [[ "${BASH_SOURCE[0]}" == "$0" ]]; then
  main "$@"
fi
