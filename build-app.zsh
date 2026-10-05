#!/bin/zsh
# Build "Lakelight.app", install it to ~/Applications and sync the runtime rotator script.
set -euo pipefail

project_dir="${0:A:h}"
build_dir="$project_dir/build"
app="$build_dir/Lakelight.app"
install_dir="$HOME/Applications"
runtime_dir="$HOME/Library/Application Support/wallpaper-rotator"
developer_dir="${DEVELOPER_DIR:-/Applications/Xcode.app/Contents/Developer}"
actool="$developer_dir/usr/bin/actool"

if [[ ! -x "$actool" ]]; then
  echo "The layered app icon requires Xcode (actool). Install Xcode or set DEVELOPER_DIR." >&2
  exit 1
fi

rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"

xcrun swiftc -parse-as-library -O -warnings-as-errors \
  -target "$(uname -m)-apple-macosx13.0" \
  "$project_dir/app/WallpaperControl.swift" \
  -o "$app/Contents/MacOS/WallpaperControl"

icon_tmp="$(mktemp -d)"
trap 'rm -rf "$icon_tmp"' EXIT
DEVELOPER_DIR="$developer_dir" "$actool" "$project_dir/app/AppIcon.icon" \
  --compile "$icon_tmp" --app-icon AppIcon \
  --output-partial-info-plist "$icon_tmp/icon-info.plist" \
  --minimum-deployment-target 13.0 --platform macosx --target-device mac \
  --errors --warnings --output-format human-readable-text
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
    "CFBundleVersion": "5",
    "LSMinimumSystemVersion": "13.0",
    "LSApplicationCategoryType": "public.app-category.utilities",
    "NSHighResolutionCapable": True,
    "NSLocationUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
    "NSLocationWhenInUseUsageDescription": "用于计算当地日出和日落时间，以便在合适的时刻切换壁纸。",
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

print -r -- "Installed: $install_dir/Lakelight.app"
print -r -- "Runtime script synced: $runtime_dir/tahoe-time-wallpaper.zsh"
