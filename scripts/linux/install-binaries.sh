#!/usr/bin/env bash
# Source-only Linux package installation functions for packages.toml.
set -euo pipefail

# === Helper functions ===
log_info() { echo "ℹ️  $*"; }
log_ok() { echo "✅ $*"; }
log_skip() { echo "⏭️  $*"; }
log_warn() { echo "⚠️  $*"; }

command_exists() { command -v "$1" &>/dev/null; }

run_privileged() {
  if [[ "${DOTFILES_SCOPE:-system}" == "user" ]]; then
    log_warn "Refusing privileged command in user scope: $*" >&2
    return 1
  fi
  if [[ $EUID -eq 0 ]]; then
    "$@"
  else
    sudo "$@"
  fi
}

get_arch() {
  local arch="${DOTFILES_ARCH:-$(uname -m)}"
  case "$arch" in
  x86_64 | amd64) echo "x86_64" ;;
  aarch64 | arm64) echo "aarch64" ;;
  *) echo "$arch" ;;
  esac
}

verify_user_download() (
  cd -- "$1"
  if [[ ! "$3" =~ ^[[:xdigit:]]{64}$ ]] ||
    ! printf '%s  %s\n' "$3" "$2" | sha256sum --check --status; then
    log_warn "SHA-256 verification failed for $2" >&2
    return 1
  fi
)

check_user_bin_link() {
  local target="$1" link="$2"
  if [[ -e "$link" || -L "$link" ]]; then
    if [[ ! -L "$link" || "$(readlink -- "$link")" != "$target" ]]; then
      log_warn "Refusing to replace existing $link" >&2
      return 1
    fi
  fi
}

publish_user_bin_link() {
  local target="$1" link="$2"
  if [[ ! -L "$link" || "$(readlink -- "$link")" != "$target" ]]; then
    ln -sT -- "$target" "$link"
  fi
}

get_arch_deb() {
  local arch
  arch="$(dpkg --print-architecture 2>/dev/null || echo "amd64")"
  echo "$arch"
}

is_inside_container() {
  [[ "${DOTFILES_CONTAINER:-0}" == "1" ]] ||
    [[ -f /.dockerenv ]] ||
    [[ -n "${container:-}" ]] ||
    grep -q docker /proc/1/cgroup 2>/dev/null
}

# Fetch latest GitHub release version with rate limit detection
# Usage: get_github_release_version "owner/repo"
# Returns: version string (without 'v' prefix) or exits with error message
get_github_release_version() {
  local repo="$1"
  local response
  local version

  response=$(curl -sSf "https://api.github.com/repos/${repo}/releases/latest" 2>&1) || {
    if echo "$response" | grep -qi "rate limit\|API rate limit"; then
      log_warn "GitHub API rate limit exceeded!"
      log_warn "Wait a bit, then run: ./install.sh"
      log_warn "Or set GITHUB_TOKEN env var for higher limits"
      return 2
    fi
    log_warn "Failed to fetch release info for $repo: $response"
    return 1
  }

  version=$(echo "$response" | grep -Po '"tag_name": "v?\K[^"]+' | head -1)
  if [[ -z "$version" ]]; then
    log_warn "Could not parse version from GitHub response for $repo"
    return 1
  fi

  echo "$version"
}

# === Installation functions ===

install_bat() {
  local version
  version=$(get_github_release_version "sharkdp/bat") || return 1

  if dpkg-query -W -f='${Version}' bat >/dev/null 2>&1; then
    local current_version
    current_version=$(dpkg-query -W -f='${Version}' bat 2>/dev/null)
    if dpkg --compare-versions "$current_version" ge "$version"; then
      log_skip "bat already installed (v${current_version})"
      return 0
    fi
  fi

  log_info "Installing bat from GitHub release .deb..."

  local deb_arch
  deb_arch=$(get_arch_deb)

  case "$deb_arch" in
  amd64 | arm64) ;;
  *)
    log_warn "Unsupported architecture for bat .deb: $deb_arch"
    return 1
    ;;
  esac

  local asset_name="bat_${version}_${deb_arch}.deb"
  local url="https://github.com/sharkdp/bat/releases/download/v${version}/${asset_name}"
  local tmpdir
  local bat_version_output
  tmpdir=$(mktemp -d)

  curl -LSsf "$url" -o "$tmpdir/$asset_name"
  run_privileged apt-get install -y "$tmpdir/$asset_name"

  rm -rf "$tmpdir"

  if [[ -x /usr/bin/bat ]]; then
    bat_version_output=$(/usr/bin/bat --version | head -1)
  else
    bat_version_output=$(dpkg-query -W -f='${Version}' bat 2>/dev/null || echo "$version")
  fi

  log_ok "bat installed (${bat_version_output})"
}

# === Installation functions ===

install_neovim() {
  if command_exists nvim; then
    local current_version
    current_version=$(nvim --version | head -1 | grep -oP 'v\K[0-9.]+')
    log_skip "neovim already installed (v${current_version})"
    return 0
  fi

  log_info "Installing neovim from GitHub releases..."
  local arch
  arch=$(get_arch)

  local arch_name
  case "$arch" in
  x86_64) arch_name="x86_64" ;;
  aarch64) arch_name="arm64" ;;
  *)
    log_warn "Unsupported architecture for neovim: $arch"
    return 1
    ;;
  esac

  local url="https://github.com/neovim/neovim/releases/latest/download/nvim-linux-${arch_name}.tar.gz"
  local install_dir="/opt/nvim"

  local tmpdir
  tmpdir=$(mktemp -d)
  curl -LSsf "$url" -o "$tmpdir/nvim.tar.gz"

  run_privileged rm -rf "$install_dir"
  run_privileged mkdir -p "$install_dir"
  run_privileged tar -xzf "$tmpdir/nvim.tar.gz" -C "$install_dir" --strip-components=1

  run_privileged ln -sf "$install_dir/bin/nvim" /usr/local/bin/nvim

  rm -rf "$tmpdir"
  log_ok "neovim installed to $install_dir"
}

install_neovim_user() (
  local install_dir="$HOME/.local/share/dotfiles/neovim"
  local bindir="$HOME/.local/bin"
  local arch tmpdir payload

  check_user_bin_link "$install_dir/bin/nvim" "$bindir/nvim"
  if [[ ! -e "$install_dir" && ! -L "$install_dir" ]]; then
    arch="$(get_arch)"
    case "$arch" in
    x86_64) ;;
    aarch64) arch="arm64" ;;
    *)
      log_warn "Unsupported architecture for Neovim: $arch" >&2
      return 1
      ;;
    esac

    log_info "Installing Neovim from its official release..."
    mkdir -p -- "${install_dir%/*}"
    tmpdir="$(mktemp -d "${install_dir}.XXXXXX")"
    trap 'rm -rf -- "$tmpdir"' EXIT
    payload="$tmpdir/neovim"
    mkdir -- "$payload"
    curl -fsSL "https://github.com/neovim/neovim/releases/latest/download/nvim-linux-${arch}.tar.gz" -o "$tmpdir/nvim.tar.gz"
    tar -xzf "$tmpdir/nvim.tar.gz" -C "$payload" --strip-components=1
  else
    payload="$install_dir"
  fi

  if [[ ! -x "$payload/bin/nvim" || ! -d "$payload/share/nvim/runtime" ]]; then
    log_warn "Neovim distribution is incomplete at $payload" >&2
    return 1
  fi
  if [[ "$payload" != "$install_dir" ]]; then
    mv -T -- "$payload" "$install_dir"
  fi
  mkdir -p -- "$bindir"
  publish_user_bin_link "$install_dir/bin/nvim" "$bindir/nvim"
  log_ok "Neovim available at $bindir/nvim"
)

install_tmux() {
  local bindir="$HOME/.local/bin"
  local target_tmux="$bindir/tmux"

  if [[ -x "$target_tmux" ]]; then
    local current_version
    current_version=$("$target_tmux" -V | grep -oP 'tmux \K.+' || true)
    if [[ -n "$current_version" ]]; then
      log_skip "tmux already installed in ~/.local/bin (v${current_version})"
    else
      log_skip "tmux already installed in ~/.local/bin"
    fi
    return 0
  fi

  if command_exists tmux; then
    log_info "Found tmux outside ~/.local/bin at $(command -v tmux); installing user-local copy..."
  fi

  log_info "Installing tmux from GitHub releases..."
  local version arch arch_name
  version=$(get_github_release_version "tmux/tmux-builds") || return 1
  arch=$(get_arch)

  case "$arch" in
  x86_64) arch_name="x86_64" ;;
  aarch64) arch_name="arm64" ;;
  *)
    log_warn "Unsupported architecture for tmux-builds: $arch"
    log_warn "tmux custom install currently supports Linux x86_64 and aarch64 only"
    return 1
    ;;
  esac

  local tmpdir
  tmpdir=$(mktemp -d)
  curl -LSsf "https://github.com/tmux/tmux-builds/releases/download/v${version}/tmux-${version}-linux-${arch_name}.tar.gz" -o "$tmpdir/tmux.tar.gz"
  tar -xzf "$tmpdir/tmux.tar.gz" -C "$tmpdir"

  local binary_path=""
  for candidate in "$tmpdir/tmux" "$tmpdir"/tmux*/tmux; do
    if [[ -f "$candidate" ]]; then
      binary_path="$candidate"
      break
    fi
  done

  if [[ -z "$binary_path" ]]; then
    log_warn "Could not find tmux binary in downloaded archive"
    rm -rf "$tmpdir"
    return 1
  fi

  mkdir -p "$bindir"
  mv "$binary_path" "$bindir/tmux"
  chmod +x "$bindir/tmux"
  rm -rf "$tmpdir"
  log_ok "tmux installed to $bindir/tmux"
}

install_uv() {
  if command_exists uv; then
    log_skip "uv already installed ($(uv --version))"
    return 0
  fi
  log_info "Installing uv..."
  curl -LsSf https://astral.sh/uv/install.sh | sh
  # Source the env for this session
  export PATH="$HOME/.local/bin:$PATH"
  log_ok "uv installed"
}

install_node() {
  log_info "Installing current Node.js LTS from NodeSource..."
  curl -fsSL https://deb.nodesource.com/setup_lts.x | run_privileged bash -
  run_privileged apt-get install -y nodejs
  log_ok "Node.js installed ($(/usr/bin/node --version), npm $(/usr/bin/npm --version))"
}

install_node_user() (
  local install_dir="$HOME/.local/share/dotfiles/node"
  local bindir="$HOME/.local/bin"
  local dist_url="https://nodejs.org/dist"
  local arch cmd version archive sha256 tmpdir payload
  local commands=(node npm npx)

  for cmd in "${commands[@]}"; do
    check_user_bin_link "$install_dir/bin/$cmd" "$bindir/$cmd"
  done
  if [[ ! -e "$install_dir" && ! -L "$install_dir" ]]; then
    arch="$(get_arch)"
    case "$arch" in
    x86_64) arch="x64" ;;
    aarch64) arch="arm64" ;;
    *)
      log_warn "Unsupported architecture for Node.js: $arch" >&2
      return 1
      ;;
    esac

    version="$(curl -fsSL "$dist_url/index.tab" |
      awk -F '\t' '$1 ~ /^v[0-9]+\.[0-9]+\.[0-9]+$/ && $10 != "-" && !found { print $1; found=1 }')"
    if [[ -z "$version" ]]; then
      log_warn "Could not find the current Node.js LTS in the official release index" >&2
      return 1
    fi
    archive="node-${version}-linux-${arch}.tar.gz"
    log_info "Installing Node.js LTS $version from its official distribution..."
    mkdir -p -- "${install_dir%/*}"
    tmpdir="$(mktemp -d "${install_dir}.XXXXXX")"
    trap 'rm -rf -- "$tmpdir"' EXIT
    sha256="$(curl -fsSL "$dist_url/$version/SHASUMS256.txt" |
      awk -v archive="$archive" '$2 == archive { print $1 }')"
    curl -fsSL "$dist_url/$version/$archive" -o "$tmpdir/$archive"
    verify_user_download "$tmpdir" "$archive" "$sha256"
    payload="$tmpdir/node"
    mkdir -- "$payload"
    tar -xzf "$tmpdir/$archive" -C "$payload" --strip-components=1
  else
    payload="$install_dir"
  fi

  if [[ -e "$payload/bin/corepack" || -L "$payload/bin/corepack" ]]; then
    check_user_bin_link "$install_dir/bin/corepack" "$bindir/corepack"
    commands+=(corepack)
  fi
  for cmd in "${commands[@]}"; do
    if [[ ! -x "$payload/bin/$cmd" ]]; then
      log_warn "Node.js distribution is missing executable $payload/bin/$cmd" >&2
      return 1
    fi
  done
  if [[ "$payload" != "$install_dir" ]]; then
    mv -T -- "$payload" "$install_dir"
  fi
  mkdir -p -- "$bindir"
  for cmd in "${commands[@]}"; do
    publish_user_bin_link "$install_dir/bin/$cmd" "$bindir/$cmd"
  done
  log_ok "Node.js available at $bindir/node"
)

install_bun() {
  if command_exists bun; then
    log_skip "bun already installed ($(bun --version))"
    return 0
  fi
  log_info "Installing bun..."
  export BUN_INSTALL="${BUN_INSTALL:-$HOME/.bun}"
  curl -fsSL https://bun.sh/install | bash
  export PATH="$BUN_INSTALL/bin:$PATH"
  log_ok "bun installed"
}

install_stow() (
  if command_exists stow; then
    log_skip "stow already installed ($(stow --version | head -1))"
    return 0
  fi

  local version="2.4.1"
  local archive="stow-${version}.tar.gz"
  local sha256="2a671e75fc207303bfe86a9a7223169c7669df0a8108ebdf1a7fe8cd2b88780b"
  local tmpdir
  tmpdir="$(mktemp -d)"
  trap 'rm -rf -- "$tmpdir"' EXIT

  log_info "Installing GNU Stow ${version} from its official source archive..."
  curl -fsSL "https://ftp.gnu.org/gnu/stow/${archive}" -o "$tmpdir/$archive"
  if ! printf '%s  %s\n' "$sha256" "$tmpdir/$archive" | sha256sum --check --status; then
    log_warn "GNU Stow source archive failed SHA-256 verification"
    return 1
  fi

  tar -xzf "$tmpdir/$archive" -C "$tmpdir"
  (
    cd "$tmpdir/stow-${version}"
    ./configure --prefix="$HOME/.local"
    make install
  )
  log_ok "GNU Stow ${version} installed to ~/.local"
)

install_gh() {
  if command_exists gh; then
    log_skip "gh already installed ($(gh --version | sed -n '1p'))"
    return 0
  fi

  log_info "Installing gh from GitHub's official apt repo..."
  local keyring="/etc/apt/keyrings/githubcli-archive-keyring.gpg"
  local source_list="/etc/apt/sources.list.d/github-cli.list"
  local tmp_key
  tmp_key="$(mktemp)"

  curl -fsSL https://cli.github.com/packages/githubcli-archive-keyring.gpg -o "$tmp_key"
  run_privileged install -d -m 755 /etc/apt/keyrings /etc/apt/sources.list.d
  run_privileged install -m 644 "$tmp_key" "$keyring"
  rm -f "$tmp_key"
  printf 'deb [arch=%s signed-by=%s] https://cli.github.com/packages stable main\n' "$(dpkg --print-architecture)" "$keyring" |
    run_privileged tee "$source_list" >/dev/null
  run_privileged apt-get update
  run_privileged apt-get install -y gh
  log_ok "gh installed"
}

install_aws_cli() {
  if command_exists aws && [[ "$(aws --version 2>&1)" == aws-cli/2.* ]]; then
    log_skip "aws cli already installed ($(aws --version 2>&1))"
    return 0
  fi

  local arch
  arch="$(get_arch)"
  case "$arch" in
  x86_64 | aarch64) ;;
  *)
    log_warn "Unsupported AWS CLI architecture: $arch"
    return 1
    ;;
  esac

  log_info "Installing AWS CLI v2 from AWS official installer..."
  local tmp_dir
  tmp_dir="$(mktemp -d)"
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}.zip" -o "$tmp_dir/awscliv2.zip"
  unzip -q "$tmp_dir/awscliv2.zip" -d "$tmp_dir"
  run_privileged "$tmp_dir/aws/install" --bin-dir /usr/local/bin --install-dir /usr/local/aws-cli --update
  rm -rf "$tmp_dir"
  log_ok "AWS CLI installed ($(aws --version 2>&1))"
}

install_aws_cli_user() (
  local install_dir="$HOME/.local/share/dotfiles/aws-cli"
  local bindir="$HOME/.local/bin"
  local arch tmpdir

  if command_exists aws || [[ -x "$bindir/aws" ]]; then
    log_skip "AWS CLI already available"
    return 0
  fi
  arch="$(get_arch)"
  case "$arch" in
  x86_64 | aarch64) ;;
  *)
    log_warn "Unsupported AWS CLI architecture: $arch" >&2
    return 1
    ;;
  esac
  if ! command_exists unzip; then
    log_warn "AWS CLI user install needs unzip on PATH; load it or ask your system administrator." >&2
    return 1
  fi
  check_user_bin_link "$install_dir/v2/current/bin/aws" "$bindir/aws"
  check_user_bin_link "$install_dir/v2/current/bin/aws_completer" "$bindir/aws_completer"
  if [[ -e "$install_dir" || -L "$install_dir" ]]; then
    log_warn "Refusing to replace existing $install_dir" >&2
    return 1
  fi

  log_info "Installing AWS CLI v2 from the official installer..."
  tmpdir="$(mktemp -d)"
  trap 'rm -rf -- "$tmpdir"' EXIT
  curl -fsSL "https://awscli.amazonaws.com/awscli-exe-linux-${arch}.zip" -o "$tmpdir/awscliv2.zip"
  unzip -q "$tmpdir/awscliv2.zip" -d "$tmpdir"
  mkdir -p -- "$bindir" "${install_dir%/*}"
  "$tmpdir/aws/install" --bin-dir "$bindir" --install-dir "$install_dir"
  log_ok "AWS CLI installed ($( "$bindir/aws" --version 2>&1))"
)

install_jq_user() (
  local bindir="$HOME/.local/bin"
  local version="1.8.2"
  local arch asset sha256 tmpdir

  if command_exists jq || [[ -x "$bindir/jq" ]]; then
    log_skip "jq already available"
    return 0
  fi
  if [[ -e "$bindir/jq" || -L "$bindir/jq" ]]; then
    log_warn "Refusing to replace existing $bindir/jq" >&2
    return 1
  fi
  arch="$(get_arch)"
  case "$arch" in
  x86_64)
    asset="jq-linux-amd64"
    sha256="b1c22172dd303f3be49e935aa56aa48a8b7a46e0bc838b4997d3bb451495870f"
    ;;
  aarch64)
    asset="jq-linux-arm64"
    sha256="8b85c817833814ddca00a144c33705546355afccf0cf39b188f3cdb48b852309"
    ;;
  *)
    log_warn "Unsupported architecture for jq: $arch" >&2
    return 1
    ;;
  esac

  log_info "Installing jq $version from its official release..."
  mkdir -p -- "$bindir"
  tmpdir="$(mktemp -d "$bindir/.jq.XXXXXX")"
  trap 'rm -rf -- "$tmpdir"' EXIT
  curl -fsSL "https://github.com/jqlang/jq/releases/download/jq-${version}/${asset}" -o "$tmpdir/$asset"
  verify_user_download "$tmpdir" "$asset" "$sha256"
  chmod 755 "$tmpdir/$asset"
  ln -T -- "$tmpdir/$asset" "$bindir/jq"
  log_ok "jq installed to $bindir/jq"
)

install_zsh_user() (
  local install_dir="$HOME/.local/share/dotfiles/zsh"
  local bindir="$HOME/.local/bin"
  local version="5.9.2"
  local sha256="36fa734374b44783582cec09bcd67822e2f992c779ec1624ab5596df078d2f81"
  local archive="zsh-${version}.tar.xz"
  local ncurses_version="6.6"
  local ncurses_sha256="355b4cbbed880b0381a04c46617b7656e362585d52e9cf84a67e2009b749ff11"
  local ncurses_archive="ncurses-${ncurses_version}.tar.gz"
  local ncurses_src ncurses_prefix
  local tool tmpdir

  if command_exists zsh || [[ -x "$bindir/zsh" ]]; then
    log_skip "Zsh already available"
    return 0
  fi
  check_user_bin_link "$install_dir/bin/zsh" "$bindir/zsh"
  if [[ ! -x "$install_dir/bin/zsh" ]]; then
    if [[ -e "$install_dir" || -L "$install_dir" ]]; then
      log_warn "Refusing to replace existing $install_dir" >&2
      return 1
    fi
    for tool in curl tar gzip xz sha256sum make; do
      if ! command_exists "$tool"; then
        log_warn "Zsh user build needs $tool on PATH; load your build environment or provide an existing zsh." >&2
        return 1
      fi
    done
    if [[ -z "${CC:-}" ]] && ! command_exists cc && ! command_exists gcc && ! command_exists clang; then
      log_warn "Zsh user build needs a native C compiler; load your build environment or provide an existing zsh." >&2
      return 1
    fi

    mkdir -p -- "${install_dir%/*}"
    tmpdir="$(mktemp -d "${install_dir}.XXXXXX")"
    trap 'rm -rf -- "$tmpdir"' EXIT

    log_info "Building ncurses $ncurses_version privately for Zsh..."
    ncurses_src="$tmpdir/ncurses-$ncurses_version"
    ncurses_prefix="$tmpdir/ncurses"
    curl -fsSL "https://ftp.gnu.org/pub/gnu/ncurses/$ncurses_archive" -o "$tmpdir/$ncurses_archive"
    verify_user_download "$tmpdir" "$ncurses_archive" "$ncurses_sha256"
    tar -xzf "$tmpdir/$ncurses_archive" -C "$tmpdir"
    (
      cd -- "$ncurses_src"
      # Static PIC lets the executable and its loadable modules use the same archive.
      CFLAGS="${CFLAGS--O2} -fPIC" ./configure --prefix="$ncurses_prefix" \
        --enable-widec --disable-overwrite --without-shared --without-debug \
        --without-ada --without-cxx --without-cxx-binding --without-gpm --without-pkg-config \
        --without-progs --without-tests --without-manpages --disable-db-install \
        --with-default-terminfo-dir=/usr/share/terminfo \
        --with-terminfo-dirs=/etc/terminfo:/lib/terminfo:/usr/share/terminfo
      make -C include install.includes
      make -C ncurses libs
    )

    log_info "Building Zsh $version from its official source archive..."
    curl -fsSL "https://www.zsh.org/pub/$archive" -o "$tmpdir/$archive"
    verify_user_download "$tmpdir" "$archive" "$sha256"
    tar -xJf "$tmpdir/$archive" -C "$tmpdir"
    (
      cd -- "$tmpdir/zsh-$version"
      if ! CPPFLAGS="-I$ncurses_prefix/include${CPPFLAGS:+ $CPPFLAGS}" \
        LDFLAGS="-L$ncurses_src/lib${LDFLAGS:+ $LDFLAGS}" \
        ./configure --prefix="$install_dir" --with-term-lib=ncursesw; then
        log_warn "Zsh configure failed; ensure a working native C toolchain is available." >&2
        return 1
      fi
      make
      make DESTDIR="$tmpdir/stage" install
    )
    mv -T -- "$tmpdir/stage$install_dir" "$install_dir"
  fi
  mkdir -p -- "$bindir"
  publish_user_bin_link "$install_dir/bin/zsh" "$bindir/zsh"
  log_ok "Zsh available at $bindir/zsh"
)


install_glow() {
  if command_exists glow; then
    log_skip "glow already installed ($(glow --version 2>&1 | head -1))"
    return 0
  fi

  log_info "Installing glow from GitHub releases..."
  local version arch arch_name
  version=$(get_github_release_version "charmbracelet/glow") || return 1
  arch=$(get_arch)

  case "$arch" in
  x86_64) arch_name="x86_64" ;;
  aarch64) arch_name="arm64" ;;
  *)
    log_warn "Unsupported architecture for glow: $arch"
    return 1
    ;;
  esac

  local tmpdir
  tmpdir=$(mktemp -d)
  curl -LSsf "https://github.com/charmbracelet/glow/releases/download/v${version}/glow_${version}_Linux_${arch_name}.tar.gz" -o "$tmpdir/glow.tar.gz"
  tar -xzf "$tmpdir/glow.tar.gz" -C "$tmpdir" --strip-components=1

  local bindir="$HOME/.local/bin"
  mkdir -p "$bindir"
  mv "$tmpdir/glow" "$bindir/"
  chmod +x "$bindir/glow"
  rm -rf "$tmpdir"
  log_ok "glow installed to $bindir/glow"
}

install_dua() {
  if command_exists dua; then
    log_skip "dua already installed ($(dua --version 2>&1 | head -1))"
    return 0
  fi
  log_info "Installing dua-cli..."
  local version arch
  version=$(get_github_release_version "Byron/dua-cli") || return 1
  arch=$(get_arch)

  curl -LSfs https://raw.githubusercontent.com/Byron/dua-cli/master/ci/install.sh |
    sh -s -- --git Byron/dua-cli --target "${arch}-unknown-linux-musl" --crate dua --tag "v${version}" --to "$HOME/.local/bin"
  log_ok "dua installed"
}

install_tlrc() {
  if command_exists tldr; then
    log_skip "tlrc already installed ($(tldr --version))"
    return 0
  fi

  local arch
  arch=$(get_arch)

  if [[ "$arch" == "x86_64" ]]; then
    log_info "Installing tlrc from prebuilt binary..."
    local version
    version=$(get_github_release_version "tldr-pages/tlrc") || return 1

    local target="x86_64-unknown-linux-musl"
    local tmpdir
    tmpdir=$(mktemp -d)
    curl -LSsf "https://github.com/tldr-pages/tlrc/releases/download/v${version}/tlrc-v${version}-${target}.tar.gz" -o "$tmpdir/tlrc.tar.gz"
    tar -xzf "$tmpdir/tlrc.tar.gz" -C "$tmpdir"

    local bindir="$HOME/.local/bin"
    mkdir -p "$bindir"
    mv "$tmpdir/tldr" "$bindir/"
    chmod +x "$bindir/tldr"
    rm -rf "$tmpdir"
    log_ok "tlrc installed to $bindir/tldr"
  else
    log_info "Installing tlrc via cargo (no ARM64 prebuilt available)..."
    if ! command_exists cargo; then
      log_info "Installing rustup/cargo..."
      curl --proto '=https' --tlsv1.2 -sSf https://sh.rustup.rs | sh -s -- -y --no-modify-path
      export PATH="${CARGO_HOME:-$HOME/.cargo}/bin:$PATH"
    fi
    cargo install tlrc
    log_ok "tlrc installed via cargo"
  fi
}





install_emojify() {
  if command_exists emojify; then
    log_skip "emojify already installed"
    return 0
  fi
  log_info "Installing emojify (shell emoji converter)..."
  local install_dir="${HOME}/.local/bin"
  mkdir -p "$install_dir"
  curl -fsSL https://raw.githubusercontent.com/mrowa44/emojify/master/emojify -o "${install_dir}/emojify"
  chmod +x "${install_dir}/emojify"
  log_ok "emojify installed to ${install_dir}/emojify"
}








install_lazydocker() {
  # Only install if NOT inside a container
  if is_inside_container; then
    log_skip "Inside container, skipping lazydocker"
    return 0
  fi

  if command_exists lazydocker; then
    log_skip "lazydocker already installed ($(lazydocker --version 2>&1 | head -1))"
    return 0
  fi

  log_info "Installing lazydocker..."
  local version arch
  version=$(get_github_release_version "jesseduffield/lazydocker") || return 1
  arch=$(get_arch)

  local arch_name
  case "$arch" in
  x86_64) arch_name="x86_64" ;;
  aarch64) arch_name="arm64" ;;
  *)
    log_warn "Unsupported architecture for lazydocker: $arch"
    return 1
    ;;
  esac

  local tmpdir
  tmpdir=$(mktemp -d)
  curl -LSsf "https://github.com/jesseduffield/lazydocker/releases/latest/download/lazydocker_${version}_Linux_${arch_name}.tar.gz" -o "$tmpdir/lazydocker.tar.gz"
  tar -xzf "$tmpdir/lazydocker.tar.gz" -C "$tmpdir"

  local bindir="$HOME/.local/bin"
  mkdir -p "$bindir"
  mv "$tmpdir/lazydocker" "$bindir/"
  chmod +x "$bindir/lazydocker"
  rm -rf "$tmpdir"
  log_ok "lazydocker installed to $bindir/lazydocker"
}


install_fzf() {
  local fzf_dir="$HOME/.fzf"
  if [[ -d "$fzf_dir" ]]; then
    log_info "Updating fzf..."
    git -C "$fzf_dir" pull --quiet
    "$fzf_dir/install" --bin --no-bash --no-fish --no-update-rc
    log_ok "fzf updated"
  else
    log_info "Installing fzf from git..."
    git clone --depth 1 https://github.com/junegunn/fzf.git "$fzf_dir"
    "$fzf_dir/install" --all --no-bash --no-fish
    log_ok "fzf installed to $fzf_dir"
  fi
}

install_starship() {
  if command_exists starship; then
    log_skip "starship already installed ($(starship --version))"
    return 0
  fi

  log_info "Installing Starship..."
  curl -sS https://starship.rs/install.sh | sh -s -- -y -b "$HOME/.local/bin"
  log_ok "starship installed"
}
