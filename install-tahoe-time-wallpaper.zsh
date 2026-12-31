#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
SOURCE_ROTATOR="$SCRIPT_DIR/tahoe-time-wallpaper.zsh"
RUNTIME_DIR="$HOME/Library/Application Support/wallpaper-rotator"
ROTATOR="$RUNTIME_DIR/tahoe-time-wallpaper.zsh"
LABEL="com.local.tahoe-time-wallpaper"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
# The default installation expects an external scheduler.
standalone=0
if [[ "${1:-}" == --standalone || "${1:-}" == <-> ]]; then
  standalone=1
  if [[ "$1" == --standalone ]]; then shift; fi
elif (( $# )); then
  print -u2 "Usage: ${0:t} [--standalone [seconds [latitude longitude]]]"
  exit 2
fi
CHECK_INTERVAL_SECONDS="${1:-600}"
MANUAL_LATITUDE="${2:-}"
MANUAL_LONGITUDE="${3:-}"

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs" "$RUNTIME_DIR"
cp "$SOURCE_ROTATOR" "$ROTATOR"
chmod +x "$ROTATOR"

# Retire legacy agents when switching to external scheduling.
"$SCRIPT_DIR/uninstall-tahoe-time-wallpaper.zsh"
if (( ! standalone )); then
  print "Lakelight runtime installed for external scheduling."
  exit 0
fi

cat > "$PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$LABEL</string>

  <key>ProgramArguments</key>
  <array>
    <string>$ROTATOR</string>
    <string>--automatic</string>
  </array>

  <key>EnvironmentVariables</key>
  <dict>
    <key>MANUAL_LATITUDE</key>
    <string>$MANUAL_LATITUDE</string>
    <key>MANUAL_LONGITUDE</key>
    <string>$MANUAL_LONGITUDE</string>
  </dict>

  <key>StartInterval</key>
  <integer>$CHECK_INTERVAL_SECONDS</integer>

  <key>RunAtLoad</key>
  <true/>

  <key>StandardOutPath</key>
  <string>$HOME/Library/Logs/tahoe-time-wallpaper.log</string>

  <key>StandardErrorPath</key>
  <string>$HOME/Library/Logs/tahoe-time-wallpaper.error.log</string>
</dict>
</plist>
PLIST

launchctl enable "gui/$(id -u)/$LABEL"
launchctl bootstrap "gui/$(id -u)" "$PLIST"

echo "Tahoe time wallpaper installed."
echo "Check interval: $CHECK_INTERVAL_SECONDS seconds"
if [[ -n "$MANUAL_LATITUDE" && -n "$MANUAL_LONGITUDE" ]]; then
  echo "Manual location: $MANUAL_LATITUDE,$MANUAL_LONGITUDE"
else
  echo "Location: system location via Lakelight (open the app to authorize), saved coordinates, or fixed times; IP is opt-in"
fi
echo "Log: $HOME/Library/Logs/tahoe-time-wallpaper.log"
