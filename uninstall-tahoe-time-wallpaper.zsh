#!/bin/zsh
set -euo pipefail

LABEL="com.local.tahoe-time-wallpaper"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

WAKE_PLIST="$HOME/Library/LaunchAgents/com.local.lakelight-wake.plist"

launchctl bootout "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
launchctl bootout "gui/$(id -u)" "$WAKE_PLIST" >/dev/null 2>&1 || true
rm -f "$PLIST" "$WAKE_PLIST"

echo "Tahoe time wallpaper uninstalled."
