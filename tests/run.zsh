#!/bin/zsh
# All checks use temporary data; no wallpaper changes, installation, or launchd calls.
set -euo pipefail
project_dir="${0:A:h:h}"
test_dir="$(mktemp -d)"
trap 'rm -rf "$test_dir"' EXIT

zsh -n "$project_dir/tahoe-time-wallpaper.zsh"
zsh -n "$project_dir/build-app.zsh"
python3 "$project_dir/tests/test_runtime.py" -v
xcrun swiftc -warnings-as-errors \
  -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$test_dir/modules" \
  "$project_dir/app/ScheduleTimeline.swift" \
  "$project_dir/tests/ScheduleTimelineTests.swift" \
  -o "$test_dir/schedule-checks"
"$test_dir/schedule-checks"
xcrun swiftc -warnings-as-errors \
  -target "$(uname -m)-apple-macosx13.0" \
  -module-cache-path "$test_dir/modules" \
  "$project_dir/app/LocationService.swift" \
  "$project_dir/tests/LocationServiceTests.swift" \
  -o "$test_dir/location-checks"
"$test_dir/location-checks"
python3 "$project_dir/tests/test_wallpaper_resources.py"
