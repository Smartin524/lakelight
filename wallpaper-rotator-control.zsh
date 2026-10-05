#!/bin/zsh
set -euo pipefail

LABEL="com.local.tahoe-time-wallpaper"
SCRIPT_DIR="${0:A:h}"
INSTALLER="$SCRIPT_DIR/install-tahoe-time-wallpaper.zsh"
SOURCE_ROTATOR="$SCRIPT_DIR/tahoe-time-wallpaper.zsh"
RUNTIME_DIR="$HOME/Library/Application Support/wallpaper-rotator"
RUNTIME_ROTATOR="$RUNTIME_DIR/tahoe-time-wallpaper.zsh"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
DOMAIN="gui/$(id -u)"

notify() {
  local message="$1"
  /usr/bin/osascript -e "display notification \"$message\" with title \"Wallpaper Rotator\"" >/dev/null 2>&1 || true
}

service_loaded() {
  launchctl print "$DOMAIN/$LABEL" >/dev/null 2>&1
}

ensure_runtime_script() {
  if [[ -x "$RUNTIME_ROTATOR" ]]; then
    return 0
  fi

  if [[ ! -f "$SOURCE_ROTATOR" ]]; then
    echo "Missing source rotator script: $SOURCE_ROTATOR" >&2
    exit 1
  fi

  mkdir -p "$RUNTIME_DIR"
  cp "$SOURCE_ROTATOR" "$RUNTIME_ROTATOR"
  chmod +x "$RUNTIME_ROTATOR"
}

turn_on() {
  if [[ ! -f "$PLIST" ]]; then
    if [[ ! -x "$INSTALLER" ]]; then
      echo "Missing installer: $INSTALLER" >&2
      exit 1
    fi

    "$INSTALLER"
  else
    ensure_runtime_script
    launchctl enable "$DOMAIN/$LABEL" 2>/dev/null || true

    if ! service_loaded; then
      launchctl bootstrap "$DOMAIN" "$PLIST" 2>/dev/null || true
    fi

    if ! service_loaded; then
      echo "Could not load $LABEL from $PLIST" >&2
      exit 1
    fi

    launchctl kickstart -k "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
  fi

  echo "Wallpaper rotator is ON."
  notify "Wallpaper rotator is on."
}

turn_off() {
  launchctl disable "$DOMAIN/$LABEL" 2>/dev/null || true

  if [[ -f "$PLIST" ]]; then
    launchctl bootout "$DOMAIN" "$PLIST" >/dev/null 2>&1 || true
  elif service_loaded; then
    launchctl bootout "$DOMAIN/$LABEL" >/dev/null 2>&1 || true
  fi

  echo "Wallpaper rotator is OFF."
  notify "Wallpaper rotator is off."
}

case "${1:-}" in
  on|start|enable)
    turn_on
    ;;
  off|stop|disable|pause)
    turn_off
    ;;
  *)
    echo "Usage: $0 on|off" >&2
    exit 64
    ;;
esac
