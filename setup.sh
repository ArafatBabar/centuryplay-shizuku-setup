#!/usr/bin/env bash
set -euo pipefail

FORCE=0
SKIP_PERMISSIONS=0

for arg in "$@"; do
  case "$arg" in
    --force|-f) FORCE=1 ;;
    --skip-permissions) SKIP_PERMISSIONS=1 ;;
    -h|--help)
      echo "Usage: $0 [--force] [--skip-permissions]"
      exit 0
      ;;
  esac
done

CACHE_DIR="${XDG_CACHE_HOME:-$HOME/.cache}/centuryplay-shizuku-setup"
SHIZUKU_PKG="moe.shizuku.privileged.api"
CENTURYPLAY_PKG="com.airplay.streamer"
SHIZUKU_REPO="RikkaApps/Shizuku"
CENTURYPLAY_REPO="g8row/centuryplay"

step() { printf "\n==> %s\n" "$1"; }
ok()   { printf "    [OK] %s\n" "$1"; }
warn() { printf "    [!] %s\n" "$1"; }

resolve_adb() {
  if command -v adb >/dev/null 2>&1; then
    command -v adb
    return
  fi

  local script_dir=""
  if [ -n "${BASH_SOURCE[0]:-}" ]; then
    script_dir="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  fi

  for candidate in \
    "./adb" "./platform-tools/adb" "../platform-tools/adb" \
    "${script_dir:+$script_dir/adb}" \
    "${script_dir:+$script_dir/platform-tools/adb}" \
    "${script_dir:+$script_dir/../platform-tools/adb}" \
    "$CACHE_DIR/platform-tools/adb"; do
    if [ -n "$candidate" ] && [ -x "$candidate" ]; then
      printf "%s\n" "$candidate"
      return
    fi
  done

  step "Downloading Android Platform Tools (ADB)"
  mkdir -p "$CACHE_DIR"
  local os_name url zip_path
  os_name="$(uname -s)"
  case "$os_name" in
    Darwin) url="https://dl.google.com/android/repository/platform-tools-latest-darwin.zip" ;;
    Linux)  url="https://dl.google.com/android/repository/platform-tools-latest-linux.zip" ;;
    *)
      echo "Unsupported OS: $os_name" >&2
      exit 1
      ;;
  esac

  zip_path="$CACHE_DIR/platform-tools.zip"
  curl -fsSL "$url" -o "$zip_path"
  if command -v unzip >/dev/null 2>&1; then
    unzip -qo "$zip_path" -d "$CACHE_DIR"
  elif command -v python3 >/dev/null 2>&1; then
    python3 -m zipfile -e "$zip_path" "$CACHE_DIR"
  else
    echo "Please install 'unzip' or 'python3' to extract Platform Tools." >&2
    exit 1
  fi
  rm -f "$zip_path"
  chmod +x "$CACHE_DIR/platform-tools/adb"
  printf "%s\n" "$CACHE_DIR/platform-tools/adb"
}

wait_for_device() {
  local adb_bin="$1"
  local timeout=90
  local elapsed=0
  local warned_wait=0
  local warned_unauth=0

  "$adb_bin" start-server >/dev/null 2>&1 || true

  while [ "$elapsed" -lt "$timeout" ]; do
    local serial unauth
    serial="$("$adb_bin" devices 2>/dev/null | awk '$2 == "device" {print $1; exit}')"
    if [ -n "$serial" ]; then
      printf "%s\n" "$serial"
      return
    fi

    unauth="$("$adb_bin" devices 2>/dev/null | awk '$2 == "unauthorized" {print $1; exit}')"
    if [ -n "$unauth" ] && [ "$warned_unauth" -eq 0 ]; then
      warn "Phone detected, waiting for authorization: unlock your phone and tap 'Allow' on the USB Debugging prompt."
      warned_unauth=1
    elif [ -z "$unauth" ] && [ "$warned_wait" -eq 0 ]; then
      warn "No phone detected yet. Plug in your phone via USB and enable Developer Options -> USB Debugging."
      warned_wait=1
    fi

    sleep 2
    elapsed=$((elapsed + 2))
  done

  echo "Timed out waiting for an authorized Android device over ADB." >&2
  exit 1
}

latest_apk_url() {
  local repo="$1"
  curl -fsSL -H "User-Agent: centuryplay-shizuku-setup" \
    "https://api.github.com/repos/$repo/releases/latest" \
    | grep -Eo '"browser_download_url":[[:space:]]*"[^"]+\.apk"' \
    | head -n 1 \
    | sed -E 's/.*"([^"]+)".*/\1/'
}

ensure_apk_installed() {
  local adb_bin="$1" serial="$2" pkg="$3" repo="$4" label="$5"

  if "$adb_bin" -s "$serial" shell pm path "$pkg" 2>/dev/null | grep -q '^package:' && [ "$FORCE" -eq 0 ]; then
    ok "$label is already installed (pass --force to update/reinstall)."
    return
  fi

  step "Fetching latest $label release from $repo"
  local url filename apk_path
  url="$(latest_apk_url "$repo")"
  if [ -z "$url" ]; then
    echo "Could not find APK release URL for $repo" >&2
    exit 1
  fi
  mkdir -p "$CACHE_DIR"
  filename="$(basename "$url")"
  apk_path="$CACHE_DIR/$filename"

  printf "    Downloading %s...\n" "$filename"
  curl -fsSL "$url" -o "$apk_path"
  printf "    Installing %s on device...\n" "$label"
  "$adb_bin" -s "$serial" install -r "$apk_path"
  ok "$label installed."
}

start_shizuku() {
  local adb_bin="$1" serial="$2"
  step "Starting Shizuku server"
  "$adb_bin" -s "$serial" shell '
    APK_PATH=$(pm path moe.shizuku.privileged.api | head -n 1 | sed "s/^package://; s/\r//")
    APP_DIR=$(dirname "$APK_PATH")
    LIB_BIN=$(ls "$APP_DIR"/lib/*/libshizuku.so 2>/dev/null | head -n 1)
    if [ -n "$LIB_BIN" ] && [ -x "$LIB_BIN" ]; then
      "$LIB_BIN"
    elif [ -f /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh ]; then
      sh /storage/emulated/0/Android/data/moe.shizuku.privileged.api/start.sh
    elif [ -f /sdcard/Android/data/moe.shizuku.privileged.api/start.sh ]; then
      sh /sdcard/Android/data/moe.shizuku.privileged.api/start.sh
    else
      echo "ERROR: Could not find libshizuku.so or start.sh" >&2
      exit 1
    fi
  '
  if ! "$adb_bin" -s "$serial" shell "ps -A | grep -q '[s]hizuku_server'"; then
    echo "Shizuku starter exited, but shizuku_server process was not found." >&2
    exit 1
  fi
  ok "Shizuku server is running."
}

configure_centuryplay() {
  local adb_bin="$1" serial="$2"
  if [ "$SKIP_PERMISSIONS" -eq 0 ]; then
    step "Granting Centuryplay permissions"
    for cmd in \
      "pm grant $CENTURYPLAY_PKG android.permission.RECORD_AUDIO" \
      "pm grant $CENTURYPLAY_PKG android.permission.POST_NOTIFICATIONS" \
      "pm grant $CENTURYPLAY_PKG android.permission.NEARBY_WIFI_DEVICES" \
      "cmd notification allow_listener $CENTURYPLAY_PKG/$CENTURYPLAY_PKG.service.NotificationListener" \
      "dumpsys deviceidle whitelist +$CENTURYPLAY_PKG"; do
      "$adb_bin" -s "$serial" shell "$cmd" >/dev/null 2>&1 || true
    done
    ok "Applied audio, notification, nearby devices, and battery optimization settings."
  fi

  step "Launching Centuryplay"
  "$adb_bin" -s "$serial" shell am start -n "$CENTURYPLAY_PKG/.MainActivity" >/dev/null
  ok "Centuryplay launched on your phone."
}

printf "===============================================\n"
printf " Centuryplay + Shizuku One-Tap Setup (Unix)    \n"
printf "===============================================\n"

ADB_BIN="$(resolve_adb)"
ok "Using ADB: $ADB_BIN"

step "Waiting for Android device"
SERIAL="$(wait_for_device "$ADB_BIN")"
ok "Connected to device: $SERIAL"

ensure_apk_installed "$ADB_BIN" "$SERIAL" "$SHIZUKU_PKG" "$SHIZUKU_REPO" "Shizuku"
ensure_apk_installed "$ADB_BIN" "$SERIAL" "$CENTURYPLAY_PKG" "$CENTURYPLAY_REPO" "Centuryplay"

start_shizuku "$ADB_BIN" "$SERIAL"
configure_centuryplay "$ADB_BIN" "$SERIAL"

printf "\nAll done! In Centuryplay, tap 'Set up' on the Shizuku card if prompted and allow access.\n"
