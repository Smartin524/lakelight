#!/bin/zsh
set -euo pipefail

LABEL="com.local.tahoe-time-wallpaper"
PLIST="$HOME/Library/LaunchAgents/$LABEL.plist"

launchctl bootout "gui/$(id -u)" "$PLIST" >/dev/null 2>&1 || true
rm -f "$PLIST"

echo "Tahoe time wallpaper uninstalled."
