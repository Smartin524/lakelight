#!/bin/zsh
set -euo pipefail

SCRIPT_DIR="${0:A:h}"
SOURCE_ROTATOR="$SCRIPT_DIR/tahoe-time-wallpaper.zsh"
RUNTIME_DIR="$HOME/Library/Application Support/wallpaper-rotator"
ROTATOR="$RUNTIME_DIR/tahoe-time-wallpaper.zsh"
LABEL="com.local.tahoe-time-wallpaper"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"
WAKE_LABEL="com.local.lakelight-wake"
WAKE_PLIST="$HOME/Library/LaunchAgents/$WAKE_LABEL.plist"
WAKE_HELPER="$HOME/Applications/Lakelight.app/Contents/MacOS/WallpaperControl"
CHECK_INTERVAL_SECONDS="${1:-600}"
MANUAL_LATITUDE="${2:-}"
MANUAL_LONGITUDE="${3:-}"

mkdir -p "$HOME/Library/LaunchAgents" "$HOME/Library/Logs" "$RUNTIME_DIR"
cp "$SOURCE_ROTATOR" "$ROTATOR"
chmod +x "$ROTATOR"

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

launchctl bootout "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$PLIST"
launchctl enable "gui/$(id -u)/$LABEL"

# Wake watcher: Lakelight's windowless --watch-wake mode re-runs the check right after the Mac wakes.
# It only runs while Lakelight.app is installed (build-app.zsh), so a missing app is not respawned.
cat > "$WAKE_PLIST" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN"
  "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>Label</key>
  <string>$WAKE_LABEL</string>

  <key>ProgramArguments</key>
  <array>
    <string>$WAKE_HELPER</string>
    <string>--watch-wake</string>
  </array>

  <key>KeepAlive</key>
  <dict>
    <key>PathState</key>
    <dict>
      <key>$WAKE_HELPER</key>
      <true/>
    </dict>
  </dict>

  <key>ProcessType</key>
  <string>Background</string>
</dict>
</plist>
PLIST

launchctl bootout "gui/$(id -u)" "$WAKE_PLIST" >/dev/null 2>&1 || true
launchctl bootstrap "gui/$(id -u)" "$WAKE_PLIST"
launchctl enable "gui/$(id -u)/$WAKE_LABEL"

echo "Tahoe time wallpaper installed."
echo "Check interval: $CHECK_INTERVAL_SECONDS seconds, plus once after every wake"
if [[ -n "$MANUAL_LATITUDE" && -n "$MANUAL_LONGITUDE" ]]; then
  echo "Manual location: $MANUAL_LATITUDE,$MANUAL_LONGITUDE"
else
  echo "Location: system location via Lakelight (open the app to authorize), saved coordinates, or fixed times; IP is opt-in"
fi
echo "Log: $HOME/Library/Logs/tahoe-time-wallpaper.log"
