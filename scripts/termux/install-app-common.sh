#!/usr/bin/env bash

termux_install_fail() {
  printf '⚠️  %s\n' "$*" >&2
  return 1
}

termux_install_log_info() { printf 'ℹ️  %s\n' "$*"; }
termux_install_log_ok() { printf '✅ %s\n' "$*"; }

termux_install_prepare() {
  local repo_dir="$1" setup_script_dir="$2" helper_path="$3" app_label="$4" setup_storage="$5"
  local primary_properties_path secondary_properties_path properties_dest properties_source properties_tmp

  if [[ -z "${TERMUX_VERSION:-}" && "${PREFIX:-}" != *com.termux* ]]; then
    termux_install_fail 'This installer must run inside native Termux.' || return 1
  fi
  command -v am >/dev/null 2>&1 \
    || { termux_install_fail 'am is unavailable; install or repair the Termux base utilities before opening the APK installer.' || return 1; }
  if ! command -v stow >/dev/null 2>&1; then
    if ! command -v pkg >/dev/null 2>&1; then
      termux_install_fail 'GNU Stow is missing and the Termux pkg command is unavailable. Install stow, then rerun this script.' || return 1
    fi
    termux_install_log_info 'Installing GNU Stow...'
    pkg install -y stow || return 1
  fi

  mkdir -p "$HOME/.termux" "$HOME/.local/bin"
  termux_install_log_info 'Stowing the Termux package (without replacing conflicting user files)...'
  # .termux contains ignored runtime state, including an absolute login-shell symlink.
  stow --no-folding --dir="$repo_dir" --target="$HOME" termux || return 1
  [[ -x "$helper_path" ]] \
    || { termux_install_fail "The helper was not stowed as an executable at $helper_path." || return 1; }

  primary_properties_path="$HOME/.termux/termux.properties"
  secondary_properties_path="$HOME/.config/termux/termux.properties"
  properties_dest="$primary_properties_path"
  properties_source=''
  if [[ -f "$primary_properties_path" && ! -L "$primary_properties_path" && -r "$primary_properties_path" ]]; then
    properties_source="$primary_properties_path"
  elif [[ -f "$secondary_properties_path" && ! -L "$secondary_properties_path" && -r "$secondary_properties_path" ]]; then
    properties_dest="$secondary_properties_path"
    properties_source="$secondary_properties_path"
  else
    if [[ -L "$primary_properties_path" ]]; then
      if [[ ! -e "$primary_properties_path" ]]; then
        termux_install_fail "The primary Termux settings path is a dangling symlink: $primary_properties_path." || return 1
      fi
      if [[ ! -f "$primary_properties_path" ]]; then
        termux_install_fail "The primary Termux settings path is not a regular file: $primary_properties_path." || return 1
      fi
      if [[ -r "$primary_properties_path" ]]; then
        properties_source="$primary_properties_path"
      else
        termux_install_fail "The primary Termux settings file is not readable: $primary_properties_path." || return 1
      fi
    elif [[ -e "$primary_properties_path" ]]; then
      if [[ ! -f "$primary_properties_path" ]]; then
        termux_install_fail "The primary Termux settings path is not a regular file: $primary_properties_path." || return 1
      fi
      termux_install_fail "The primary Termux settings file is not readable: $primary_properties_path." || return 1
    fi
    if [[ -z "$properties_source" && -f "$secondary_properties_path" && -r "$secondary_properties_path" ]]; then
      properties_source="$secondary_properties_path"
    fi
  fi

  properties_tmp="$(mktemp "${properties_dest}.XXXXXX")" || return 1
  TERMUX_INSTALL_PROPERTIES_TMP="$properties_tmp"
  trap 'if [[ -n "${TERMUX_INSTALL_PROPERTIES_TMP:-}" ]]; then rm -f -- "$TERMUX_INSTALL_PROPERTIES_TMP"; fi' EXIT
  if [[ -n "$properties_source" ]]; then
    if ! awk -v setting='allow-external-apps = true' '
      /^[[:space:]]*allow-external-apps([[:space:]]*[=:]|[[:space:]]+|$)/ {
        if (!found) {
          print setting
          found = 1
        }
        next
      }
      { print }
      END {
        if (!found) print setting
      }
    ' "$properties_source" > "$properties_tmp"; then
      rm -f -- "$properties_tmp"
      return 1
    fi
  else
    printf '%s\n' 'allow-external-apps = true' > "$properties_tmp" || {
      rm -f -- "$properties_tmp"
      return 1
    }
  fi
  if ! mv -fT -- "$properties_tmp" "$properties_dest"; then
    rm -f -- "$properties_tmp"
    return 1
  fi
  TERMUX_INSTALL_PROPERTIES_TMP=''
  trap - EXIT

  if command -v termux-reload-settings >/dev/null 2>&1; then
    am start --user "${TERMUX__USER_ID:-0}" -W \
      -n com.termux/com.termux.app.TermuxActivity
    termux-reload-settings
  fi

  if [[ "$setup_storage" == yes ]]; then
    bash "$setup_script_dir/setup-storage.sh" || return 1
  fi
  termux_install_log_ok 'Termux helper and RUN_COMMAND setting are ready.'
  printf 'Security: RUN_COMMAND allows an app to execute commands as your Termux user. Open "%s" from the launcher to approve its RUN_COMMAND permission request; grant it only to this trusted app.\n' "$app_label"
}

termux_install_find_apk() {
  local package_name="$1" installed_apk_line installed_apk_paths
  TERMUX_INSTALLED_APK_PATH=''
  if command -v pm >/dev/null 2>&1; then
    installed_apk_paths="$(pm path --user "${TERMUX__USER_ID:-0}" "$package_name" 2>/dev/null || true)"
    while IFS= read -r installed_apk_line; do
      case "$installed_apk_line" in
        package:*/base.apk)
          TERMUX_INSTALLED_APK_PATH="${installed_apk_line#package:}"
          break
          ;;
      esac
    done <<< "$installed_apk_paths"
  fi
}

termux_install_apk_matches() {
  local apk_path="$1" package_name="$2"
  termux_install_find_apk "$package_name"
  [[ -n "$TERMUX_INSTALLED_APK_PATH" && -r "$TERMUX_INSTALLED_APK_PATH" ]] \
    && command -v cmp >/dev/null 2>&1 \
    && cmp -s -- "$apk_path" "$TERMUX_INSTALLED_APK_PATH"
}

termux_install_open_apk() {
  local apk_path="$1" package_name="$2" app_label="$3" manual_hint="$4" wait_for_approval="$5"
  local encoded_path apk_uri character escaped i

  if termux_install_apk_matches "$apk_path" "$package_name"; then
    termux_install_log_ok "The installed $app_label APK is identical; skipping Android installation."
    printf 'Open "%s" from the launcher if its RUN_COMMAND permission request has not yet been approved.\n' "$app_label"
    return 0
  fi

  printf 'Approve the Android installation prompt for %s. On first launch, approve its RUN_COMMAND permission request.\n' "$app_label"
  termux_install_log_info "Opening Android package installer for $app_label; confirm installation on the device."
  encoded_path="$(realpath -- "$apk_path")"
  apk_uri='content://com.termux.files'
  LC_ALL=C
  for ((i = 0; i < ${#encoded_path}; i++)); do
    character="${encoded_path:i:1}"
    case "$character" in
      [a-zA-Z0-9.~_/-]) apk_uri+="$character" ;;
      *)
        printf -v escaped '%%%02X' "'${character}"
        apk_uri+="$escaped"
        ;;
    esac
  done
  # INSTALL_PACKAGE bypasses generic VIEW handlers, including Termux's importer.
  am start --user "${TERMUX__USER_ID:-0}" \
    -a android.intent.action.INSTALL_PACKAGE -d "$apk_uri" -f 0x10000001

  if [[ "$wait_for_approval" == 1 && -t 0 ]]; then
    printf 'Finish or cancel the Android installation, return to Termux, then press Enter. Cancellation stops this setup before the next app installer.\n'
    IFS= read -r || termux_install_fail 'Could not read installation confirmation from the Termux terminal.' || return 1
    if ! termux_install_apk_matches "$apk_path" "$package_name"; then
      termux_install_fail "Android installation of $app_label was not confirmed. Setup stops here; approve it or rerun $manual_hint."
      return 1
    fi
    termux_install_log_ok "$app_label is installed."
  else
    printf 'No installation completion or RUN_COMMAND permission grant is assumed; approve them in Android when prompted.\n'
  fi
}
