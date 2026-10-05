#!/bin/zsh
# Build "Lakelight.app", install it to ~/Applications and sync the runtime rotator script.
set -euo pipefail

project_dir="${0:A:h}"
build_dir="$project_dir/build"
app="$build_dir/Lakelight.app"
install_dir="$HOME/Applications"
runtime_dir="$HOME/Library/Application Support/wallpaper-rotator"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

xcrun swiftc -parse-as-library -O -warnings-as-errors \
  -target "$(uname -m)-apple-macosx13.0" \
  "$project_dir/app/WallpaperControl.swift" \
  -o "$app/Contents/MacOS/WallpaperControl"

# Transparent glyphs only; macOS draws the light/dark/tinted container around them.
# The rotator copies the day or night variant over AppIcon.icns when the period changes.
for variant in day night; do
  swift "$project_dir/app/make-icon.swift" "$project_dir/app/icon-$variant.svg" "$app/Contents/Resources/AppIcon-$variant.icns"
done
cp "$app/Contents/Resources/AppIcon-day.icns" "$app/Contents/Resources/AppIcon.icns"

/usr/bin/python3 - "$app/Contents/Info.plist" <<'PY'
import plistlib
import sys
from pathlib import Path

metadata = {
    "CFBundleExecutable": "WallpaperControl",
    "CFBundleIdentifier": "local.smartin.wallpaper-control",
    "CFBundleName": "Lakelight",
    "CFBundleDisplayName": "Lakelight",
    "CFBundleIconFile": "AppIcon",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "2.0",
    "CFBundleVersion": "7",
    "LSMinimumSystemVersion": "13.0",
    "LSApplicationCategoryType": "public.app-category.utilities",
    "NSHighResolutionCapable": True,
    "NSLocationUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
    "NSLocationWhenInUseUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
}
Path(sys.argv[1]).write_bytes(plistlib.dumps(metadata))
PY

# Sign the executable only: a sealed bundle would break each time the icon is swapped.
codesign --force --sign - "$app/Contents/MacOS/WallpaperControl"
codesign --verify --strict "$app/Contents/MacOS/WallpaperControl"

mkdir -p "$install_dir" "$runtime_dir"
rm -rf "$install_dir/Lakelight.app"
ditto "$app" "$install_dir/Lakelight.app"
install -m 755 "$project_dir/tahoe-time-wallpaper.zsh" "$runtime_dir/tahoe-time-wallpaper.zsh"
# Refresh Finder/Dock icon caches for the reinstalled bundle.
touch "$install_dir/Lakelight.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$install_dir/Lakelight.app" >/dev/null 2>&1 || true

# Let the rotator pick the icon for the current period right away.
launchctl kickstart "gui/$(id -u)/com.local.tahoe-time-wallpaper" 2>/dev/null || true

print -r -- "Installed: $install_dir/Lakelight.app"
print -r -- "Runtime script synced: $runtime_dir/tahoe-time-wallpaper.zsh"
