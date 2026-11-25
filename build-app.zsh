#!/bin/zsh
# Build "Lakelight.app", install it to ~/Applications and sync the runtime rotator script.
set -euo pipefail

project_dir="${0:A:h}"
build_dir="$(mktemp -d)"
trap 'rm -rf "$build_dir"' EXIT
app="$build_dir/Lakelight.app"
install_dir="$HOME/Applications"
actool="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}/usr/bin/actool"
runtime_dir="$HOME/Library/Application Support/wallpaper-rotator"
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

xcrun swiftc -parse-as-library -O -warnings-as-errors \
  -target "$(uname -m)-apple-macosx13.0" \
  "$project_dir"/app/*.swift \
  -o "$app/Contents/MacOS/WallpaperControl"

# Day.svg in light appearance, Night.svg in dark; requires Xcode's actool.
icon_tmp="$build_dir/icon"
mkdir -p "$icon_tmp"
"$actool" "$project_dir/app/AppIcon.icon" --compile "$icon_tmp" --app-icon AppIcon \
  --output-partial-info-plist "$icon_tmp/icon-info.plist" \
  --minimum-deployment-target 13.0 --platform macosx --target-device mac \
  --errors --warnings --output-format human-readable-text >/dev/null
cp "$icon_tmp/Assets.car" "$icon_tmp/AppIcon.icns" "$app/Contents/Resources/"

/usr/bin/python3 - "$app/Contents/Info.plist" "$icon_tmp/icon-info.plist" <<'PY'
import plistlib
import sys
from pathlib import Path

metadata = {
    "CFBundleExecutable": "WallpaperControl",
    "CFBundleIdentifier": "local.smartin.wallpaper-control",
    "CFBundleName": "Lakelight",
    "CFBundleDisplayName": "Lakelight",
    "CFBundlePackageType": "APPL",
    "CFBundleShortVersionString": "2.0",
    "CFBundleVersion": "13",
    "LSMinimumSystemVersion": "13.0",
    "LSApplicationCategoryType": "public.app-category.utilities",
    "NSHighResolutionCapable": True,
    "NSLocationUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
    "NSLocationWhenInUseUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
    "LakelightBackgroundLocationVersion": 1,
}
metadata.update(plistlib.loads(Path(sys.argv[2]).read_bytes()))
Path(sys.argv[1]).write_bytes(plistlib.dumps(metadata))
PY

codesign --force --sign - "$app"
codesign --verify --deep --strict "$app"

mkdir -p "$install_dir" "$runtime_dir"
rm -rf "$install_dir/Lakelight.app"
ditto "$app" "$install_dir/Lakelight.app"
install -m 755 "$project_dir/tahoe-time-wallpaper.zsh" "$runtime_dir/tahoe-time-wallpaper.zsh"
# Refresh Finder/Dock icon caches for the reinstalled bundle.
touch "$install_dir/Lakelight.app"
/System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$install_dir/Lakelight.app" >/dev/null 2>&1 || true
# Restart the wake watcher (if installed) so it runs the new binary.
launchctl kickstart -k "gui/$(id -u)/com.local.lakelight-wake" >/dev/null 2>&1 || true

print -r -- "Installed: $install_dir/Lakelight.app"
print -r -- "Runtime script synced: $runtime_dir/tahoe-time-wallpaper.zsh"
