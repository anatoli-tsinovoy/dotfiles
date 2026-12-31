
IS_OMP_COMMAND_SHELL=${OMPCODE:+1}
# === Locale ===
export LANG='en_US.UTF-8'
export LANGUAGE='en_US:en'
export LC_ALL='en_US.UTF-8'

# === TERM (Linux needs this early, macOS sets it via terminal app) ===
# Only set TERM as a last-resort fallback; never override inside tmux
if [[ "$OSTYPE" == linux* && -z "${TMUX-}" ]]; then
  export TERM=xterm-256color
  export COLORTERM=truecolor
fi

# Use semantic ANSI colors so file-listing tools follow each terminal palette.
# Keep this portable: macOS and Termux do not provide GNU dircolors by default.
export LS_COLORS='di=94:ln=36:so=35:pi=33:ex=32:bd=33:cd=33:or=1;31:mi=1;31'

# === PATH setup (early, so tools are available for rest of config) ===
export PATH="$HOME/bin:$HOME/.local/bin:/usr/local/bin:$PATH"

# fzf from git (prefer over system fzf for latest features)
if [[ -d "$HOME/.fzf/bin" ]]; then
  export PATH="$HOME/.fzf/bin:$PATH"
fi

# Cargo (Linux installs tldr, dua via cargo)
if [[ -d "$HOME/.cargo/bin" ]]; then
  export PATH="$HOME/.cargo/bin:$PATH"
fi

# === History ===
HISTFILE="$HOME/.zsh_history"
# SAVEHIST must be >= HISTSIZE, otherwise the on-disk file is trimmed to
# SAVEHIST on every write and the in-memory HISTSIZE is never reachable.
HISTSIZE=200000
SAVEHIST=200000
setopt extended_history hist_expire_dups_first hist_ignore_dups hist_ignore_space hist_verify share_history
setopt hist_fcntl_lock hist_reduce_blanks
# `history` is `fc -l`, which defaults to the last 16 entries only.
# oh-my-zsh used to alias this; keep it after dropping omz.
alias history='fc -il 1'

# Define before Termux parses its startup hook. Empty strings reload .env defaults;
# a colon is a nonempty path list with no entries.
alias pomp='PI_CONFIG_FILES=: PI_MODELS_FILES=: omp'

# Termux-specific config (must be before compinit for completions)
is_termux() {
  [[ -n "${TERMUX_VERSION:-}" ]] || [[ "${PREFIX:-}" == *"com.termux"* ]]
}
if is_termux && [[ -f ~/.zshrc.termux ]]; then
  source ~/.zshrc.termux
fi

# === Completion ===
typeset -U fpath
fpath=("${(@)fpath:#${HOME}/.oh-my-zsh(|/*)}")
ZSH_SITE_FUNCTIONS="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/site-functions"
[[ -d "$ZSH_SITE_FUNCTIONS" ]] && fpath=("$ZSH_SITE_FUNCTIONS" "${fpath[@]}")
[[ "$OSTYPE" == darwin* && -d /opt/homebrew/share/zsh/site-functions ]] && fpath=(/opt/homebrew/share/zsh/site-functions "${fpath[@]}")

autoload -Uz compinit
# `compinit -C` below skips compinit's own version check, so a dump written by a
# different zsh (Apple's /bin/zsh vs Homebrew's) would be sourced as-is, with
# completion paths from the other installation. Key the cache by version.
typeset _zcompdump="${ZDOTDIR:-$HOME}/.zcompdump-$ZSH_VERSION"
typeset -a _zcompdump_old
_zcompdump_old=("$_zcompdump"(N.mh+24))
if [[ ! -s "$_zcompdump" ]] || (( ${#_zcompdump_old} )); then
  compinit -d "$_zcompdump"
else
  compinit -C -d "$_zcompdump"
fi
unset _zcompdump _zcompdump_old
zmodload -i zsh/complist
WORDCHARS=''
unsetopt menu_complete flowcontrol
setopt auto_menu complete_in_word always_to_end
zstyle ':completion:*' menu select
zstyle ':completion:*' matcher-list 'm:{[:lower:][:upper:]}={[:upper:][:lower:]}' 'r:|=*' 'l:|=* r:|=*'
zstyle ':completion:*' special-dirs true
zstyle ':completion:*' list-colors "${(s.:.)LS_COLORS}"
zstyle ':completion:*' use-cache true
zstyle ':completion:*' cache-path "${XDG_CACHE_HOME:-$HOME/.cache}/zsh"


ZSH_PLUGIN_DIR="${XDG_DATA_HOME:-$HOME/.local/share}/zsh/plugins"
if [[ -z "$IS_OMP_COMMAND_SHELL" ]]; then
  [[ -f "$ZSH_PLUGIN_DIR/zsh-autosuggestions/zsh-autosuggestions.zsh" ]] && source "$ZSH_PLUGIN_DIR/zsh-autosuggestions/zsh-autosuggestions.zsh"
  [[ -r "$ZSH_PLUGIN_DIR/zsh-async/async.zsh" ]] && source "$ZSH_PLUGIN_DIR/zsh-async/async.zsh"
  command -v starship &>/dev/null && eval "$(starship init zsh)"
  [[ -r "$HOME/.zsh/starship-async.zsh" ]] && source "$HOME/.zsh/starship-async.zsh"
fi

# === Editor ===
export EDITOR='nvim'

# === Common Aliases ===
alias vim="nvim"
alias ls="eza -la --icons --group-directories-first"
alias ..='cd ..'
alias -- -='cd -'

# PulseAudio forwarding and remote transport helpers.
_remote_exec() {
  command "$@"
}
[[ -r "$HOME/.zsh/pulse-forward.zsh" ]] && source "$HOME/.zsh/pulse-forward.zsh"
# Termux palette switching, including remote shells reached through ET and tmux.
[[ -r "$HOME/.zsh/termux-theme.zsh" ]] && source "$HOME/.zsh/termux-theme.zsh"


git-lfs-dl() {
  local input_file relative_path
  local -a include

  for input_file in "$@"; do
    relative_path="$(git ls-files --full-name -- "$input_file")" || return
    [[ -n "$relative_path" ]] || {
      print -u2 "git-lfs-dl: not a tracked file: $input_file"
      return 1
    }
    include+=("$relative_path")
  done

  (( ${#include} )) || {
    print -u2 "Usage: git-lfs-dl file [...]"
    return 2
  }
  git lfs pull --exclude="" --include="${(j:,:)include}"
}
# bat theming (ansi theme uses terminal colors, also used by git-delta)
export BAT_THEME="ansi"
# Force delta to use the stowed git config when it is called outside Git
# (for example: `gh pr diff --patch --color=never | delta`).
export GH_PAGER='delta --config "$HOME/.gitconfig"'
gh() {
  if [[ "$1" == "pr" && "$2" == "diff" ]]; then
    local arg has_color=0
    for arg in "${@:3}"; do
      [[ "$arg" == "--color" || "$arg" == --color=* ]] && has_color=1
    done

    if (( has_color )); then
      command gh "$@"
    else
      command gh pr diff --color=never "${@:3}"
    fi
  else
    command gh "$@"
  fi
}
alias bat="bat --color=always"
alias -g -- --help='--help 2>&1 | bat --language=help --style=plain'
export MANPAGER="sh -c 'sed -u -e \"s/\\x1B\[[0-9;]*m//g; s/.\\x08//g\" | bat -p -lman'"

# **<Tab> path completion: respect ignore files until Ctrl-G is pressed.
if (( $+commands[fd] )); then
  typeset -ga _fzf_fd_args=(--hidden --follow --exclude .git)

  _fzf_compgen_path() {
    if [[ $1 == . ]]; then
      command fd "${_fzf_fd_args[@]}" --strip-cwd-prefix
    else
      command fd "${_fzf_fd_args[@]}" -- . "$1"
    fi
  }

  _fzf_comprun() {
    shift # command being completed
    # fzf's zsh completion supplies compgen and dir in the calling scope.
    if [[ ${compgen-} == _fzf_compgen_path ]]; then
      local -x FZF_FD_ROOT="$dir"
      local scan="${_fzf_fd_args[*]}"
      if [[ $dir == . ]]; then
        scan+=' --strip-cwd-prefix'
      else
        scan+=' -- . "$FZF_FD_ROOT"'
      fi
      local -x FZF_FD_ALL="change-prompt(All> )+reload(fd --no-ignore $scan)"
      local -x FZF_FD_FILTERED="change-prompt(Paths> )+reload(fd $scan)"
      set -- "$@" --prompt='Paths> ' --header='Ctrl-G: toggle ignored files' \
        --bind='ctrl-g:transform:if [ "$FZF_PROMPT" = "All> " ]; then echo "$FZF_FD_FILTERED"; else echo "$FZF_FD_ALL"; fi'
    fi
    command fzf "$@"
  }
fi

# fzf with bat preview
alias fzf='fzf --preview-window=right:60%:wrap --preview "bat --color=always --style=numbers {} 2>/dev/null || printf %s "{}" | bat --color=always --wrap=auto -l zsh -p"'
# Cross-platform system clipboard helpers.
clipcopy() {
  local source="${1:-/dev/stdin}"
  if [[ "$OSTYPE" == darwin* ]] && command -v pbcopy &>/dev/null; then
    command pbcopy <"$source"
  elif is_termux && command -v termux-clipboard-set &>/dev/null; then
    command termux-clipboard-set <"$source"
  elif [[ -n "${WAYLAND_DISPLAY:-}" ]] && command -v wl-copy &>/dev/null; then
    command wl-copy <"$source"
  elif [[ -n "${DISPLAY:-}" ]] && command -v xsel &>/dev/null; then
    command xsel --clipboard --input <"$source"
  elif [[ -n "${DISPLAY:-}" ]] && command -v xclip &>/dev/null; then
    command xclip -selection clipboard -in <"$source"
  elif [[ -n "${TMUX:-}" ]] && command -v tmux &>/dev/null; then
    command tmux load-buffer -w "$source"
  else
    print -u2 'clipcopy: no supported clipboard provider found'
    return 1
  fi
}

clippaste() {
  if [[ "$OSTYPE" == darwin* ]] && command -v pbpaste &>/dev/null; then
    command pbpaste
  elif is_termux && command -v termux-clipboard-get &>/dev/null; then
    command termux-clipboard-get
  elif [[ -n "${WAYLAND_DISPLAY:-}" ]] && command -v wl-paste &>/dev/null; then
    command wl-paste --no-newline
  elif [[ -n "${DISPLAY:-}" ]] && command -v xsel &>/dev/null; then
    command xsel --clipboard --output
  elif [[ -n "${DISPLAY:-}" ]] && command -v xclip &>/dev/null; then
    command xclip -selection clipboard -out
  elif [[ -n "${TMUX:-}" ]] && command -v tmux &>/dev/null; then
    command tmux save-buffer -
  else
    print -u2 'clippaste: no supported clipboard provider found'
    return 1
  fi
}


is_inside_container() {
  [[ -f /.dockerenv || -n "${container:-}" ]] && return 0
  local cgroup
  [[ -r /proc/1/cgroup ]] || return 1
  while IFS= read -r cgroup; do
    [[ "$cgroup" == *docker* || "$cgroup" == *kubepods* ]] && return 0
  done < /proc/1/cgroup
  return 1
}

# lazydocker (only outside containers)
if ! is_inside_container && command -v lazydocker &>/dev/null; then
  alias lzd='lazydocker'
fi

# zmv (batch rename)
autoload zmv
alias zcp='zmv -C'
alias zln='zmv -L'

# bun
if [[ -d "$HOME/.bun" ]]; then
  export BUN_INSTALL="$HOME/.bun"
  export PATH="$BUN_INSTALL/bin:$PATH"
fi

# === OpenCode ===
if command -v opencode &>/dev/null; then
  export OMO_SEND_ANONYMOUS_TELEMETRY=0
  export OMO_DISABLE_POSTHOG=1
  alias oc="opencode"
fi

# uv environment (if installed via install script)
if [[ -f "$HOME/.local/bin/env" ]]; then
  . "$HOME/.local/bin/env"
fi


# glow with custom light/dark styles
if command -v glow &>/dev/null; then
  source ~/.zsh/detect-background.zsh
  glow() {
    local style_dir="${XDG_CONFIG_HOME:-$HOME/.config}/glow"
    local style="$style_dir/simply-dark.json"
    local pager=(-p)
    local arg
    [[ "$(_detect_background)" == "light" ]] && style="$style_dir/simply-light.json"
    for arg in "$@"; do
      [[ "$arg" == "-t" || "$arg" == "--tui" ]] && pager=()
    done
    command glow "${pager[@]}" -w "${GLOW_WIDTH:-0}" -s "$style" "$@"
  }
fi

# thefuck
if command -v thefuck &>/dev/null; then
  fuck() {
    unfunction fuck
    eval "$(thefuck --alias)"
    fuck "$@"
  }
fi

# zoxide (replaces cd)
if command -v zoxide &>/dev/null; then
  eval "$(zoxide init zsh --cmd cd)"
fi


# === AWS SSO Login with Profile ===
awslogin() {
  local persist=0
  local profile

  if (( $# == 2 )) && [[ "$1" == "-p" || "$1" == "--persist" ]]; then
    persist=1
    profile="$2"
  elif (( $# == 1 )); then
    profile="$1"
  else
    echo "Usage: awslogin [-p|--persist] <profile>" >&2
    return 2
  fi

  local credentials
  local -a login_args=(--profile "$profile")
  [[ "$OSTYPE" == linux* ]] && ! is_termux && login_args+=(--no-browser)

  aws sso login "${login_args[@]}" || return

  if (( persist )); then
    unset AWS_ACCESS_KEY_ID AWS_SECRET_ACCESS_KEY AWS_SESSION_TOKEN AWS_PROFILE
    return
  fi

  export AWS_DEFAULT_REGION=$(aws configure get region)
  credentials="$(aws configure export-credentials --profile "$profile" --format env)" || return

  # Logout clears the shared SSO cache; the exported session remains valid only in this shell.
  aws sso logout || return
  eval "$credentials"
  unset AWS_PROFILE
}

# === Vi-mode keybindings ===
if [[ -z "$IS_OMP_COMMAND_SHELL" && -o zle ]]; then
  # A suspended TUI can leave the terminal's Kitty keyboard protocol enabled.
  # Reset its flags before ZLE reads shifted keys as CSI-u escape sequences.
  autoload -Uz add-zsh-hook
  reset-terminal-keyboard-protocol() {
    printf '\e[=0u'
  }
  add-zsh-hook precmd reset-terminal-keyboard-protocol

  bindkey -v
  bindkey -v '^?' backward-delete-char
  bindkey '^K' kill-line
  bindkey '^Y' yank
  bindkey -M viins '^A' beginning-of-line
  bindkey -M vicmd '^A' beginning-of-line
  bindkey -M viins '^E' end-of-line
  bindkey -M vicmd '^E' end-of-line
  bindkey -M vicmd '^R' vi-redo
  bindkey -M viins '^[f' forward-word
  bindkey -M viins '^[b' backward-word
  bindkey -M viins '^[[1;5D' backward-word
  bindkey -M viins '^[[1;5C' forward-word
  autoload -Uz up-line-or-beginning-search down-line-or-beginning-search
  zle -N up-line-or-beginning-search
  zle -N down-line-or-beginning-search
  # The stock prefix-search widgets share a saved cursor. Don't reuse it
  # across prompts (for example, after Ctrl+C interrupts a search).
  autoload -Uz add-zle-hook-widget
  reset-history-prefix-search() {
    __searching=''
  }
  add-zle-hook-widget line-init reset-history-prefix-search
  zmodload -i zsh/terminfo
  # Shift-Tab walks completion candidates in the opposite direction.
  for keymap in viins menuselect; do
    bindkey -M "$keymap" '^[[Z' reverse-menu-complete
    [[ -n "${terminfo[kcbt]:-}" ]] && bindkey -M "$keymap" "${terminfo[kcbt]}" reverse-menu-complete
  done
  for keymap in viins vicmd; do
    # Terminals switch between CSI and SS3 cursor sequences depending on mode.
    bindkey -M "$keymap" '^[[A' up-line-or-beginning-search
    bindkey -M "$keymap" '^[OA' up-line-or-beginning-search
    bindkey -M "$keymap" '^[[B' down-line-or-beginning-search
    bindkey -M "$keymap" '^[OB' down-line-or-beginning-search
    [[ -n "${terminfo[kcuu1]:-}" ]] && bindkey -M "$keymap" "${terminfo[kcuu1]}" up-line-or-beginning-search
    [[ -n "${terminfo[kcud1]:-}" ]] && bindkey -M "$keymap" "${terminfo[kcud1]}" down-line-or-beginning-search
    bindkey -M "$keymap" '^[[H' beginning-of-line
    bindkey -M "$keymap" '^[OH' beginning-of-line
    bindkey -M "$keymap" '^[[1~' beginning-of-line
    bindkey -M "$keymap" '^[[F' end-of-line
    bindkey -M "$keymap" '^[OF' end-of-line
    bindkey -M "$keymap" '^[[4~' end-of-line
    bindkey -M "$keymap" '^[[3~' delete-char
    [[ -n "${terminfo[kdch1]:-}" ]] && bindkey -M "$keymap" "${terminfo[kdch1]}" delete-char
    [[ -n "${terminfo[khome]:-}" ]] && bindkey -M "$keymap" "${terminfo[khome]}" beginning-of-line
    [[ -n "${terminfo[kend]:-}" ]] && bindkey -M "$keymap" "${terminfo[kend]}" end-of-line
    bindkey -M "$keymap" '^[[5~' up-line-or-beginning-search
    bindkey -M "$keymap" '^[[6~' down-line-or-beginning-search
    [[ -n "${terminfo[kpp]:-}" ]] && bindkey -M "$keymap" "${terminfo[kpp]}" up-line-or-beginning-search
    [[ -n "${terminfo[knp]:-}" ]] && bindkey -M "$keymap" "${terminfo[knp]}" down-line-or-beginning-search
  done
  unset keymap


  # === Fancy ^Z ===
  # Source - https://superuser.com/a/378045
  # Posted by Gilles 'SO- stop being evil', modified by community. See post 'Timeline' for change history
  # Retrieved 2026-02-25, License - CC BY-SA 3.0
  #
  # Bind only in ZLE's vi insert/command maps. Foreground raw-mode TUIs (OMP,
  # opencode, nvim) own their first Ctrl+Z; once zsh has the prompt again, this
  # widget can background the stopped job with a second Ctrl+Z.
  fancy-ctrl-z () {
    if [[ $#BUFFER -eq 0 ]]; then
      bg
      zle redisplay
    else
      zle push-input
    fi
  }
  zle -N fancy-ctrl-z
  bindkey -M viins '^Z' fancy-ctrl-z
  bindkey -M vicmd '^Z' fancy-ctrl-z
fi

# === OS-specific configuration ===
# Detect OS and source appropriate config
case "$OSTYPE" in
  darwin*)
    [[ -f ~/.zshrc.macos ]] && source ~/.zshrc.macos
    ;;
  linux*)
    [[ -f ~/.zshrc.linux ]] && source ~/.zshrc.linux
    ;;
esac

# Must be sourced after every other ZLE setup.
if [[ -z "$IS_OMP_COMMAND_SHELL" && -f "$ZSH_PLUGIN_DIR/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh" ]]; then
  source "$ZSH_PLUGIN_DIR/zsh-syntax-highlighting/zsh-syntax-highlighting.zsh"
fi

setopt interactivecomments

# === Private work overlay ===
if [[ -f "$HOME/.zshrc.work" && -r "$HOME/.zshrc.work" ]]; then
  source "$HOME/.zshrc.work"
fi

