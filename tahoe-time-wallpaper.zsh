#!/bin/zsh
set -euo pipefail

STORE="$HOME/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/wallpaper-rotator"
STATE_FILE="$STATE_DIR/tahoe-time-wallpaper-state"
SCHEDULE_FILE="$STATE_DIR/tahoe-schedule.env"
LOCATION_FILE="$STATE_DIR/location.env"
LOG_FILE="$HOME/Library/Logs/tahoe-time-wallpaper.log"
APP="$HOME/Applications/Lakelight.app"
LOG_PREFIX="[tahoe-time-wallpaper]"
BACKUPS_TO_KEEP=10
LOG_MAX_BYTES=262144

FALLBACK_MORNING="${FALLBACK_MORNING:-06:00}"
FALLBACK_DAY="${FALLBACK_DAY:-10:00}"
FALLBACK_EVENING="${FALLBACK_EVENING:-17:00}"
FALLBACK_NIGHT="${FALLBACK_NIGHT:-20:00}"
MANUAL_LATITUDE="${MANUAL_LATITUDE:-}"
MANUAL_LONGITUDE="${MANUAL_LONGITUDE:-}"

TAHOE_MORNING="B2FC91ED-6891-4DEB-85A1-268B2B4160B6"
TAHOE_DAY="4C108785-A7BA-422E-9C79-B0129F1D5550"
TAHOE_EVENING="52ACB9B8-75FC-4516-BC60-4550CFF3B661"
TAHOE_NIGHT="CF6347E2-4F81-4410-8892-4830991B6C5A"

mkdir -p "$STATE_DIR"

log() {
  echo "$LOG_PREFIX $(date '+%Y-%m-%d %H:%M') $*"
}

# launchd keeps the log open in append mode, so truncating in place is safe.
trim_log() {
  [[ -f "$LOG_FILE" ]] || return 0
  local size
  size="$(stat -f %z "$LOG_FILE")"
  if (( size > LOG_MAX_BYTES )); then
    local tail_content
    tail_content="$(tail -n 200 "$LOG_FILE")"
    print -r -- "$tail_content" > "$LOG_FILE"
  fi
}

is_coordinate() {
  [[ "$1" =~ '^-?[0-9]{1,3}(\.[0-9]+)?$' ]]
}

to_minutes() {
  local time="$1"
  local hour="${time%%:*}"
  local minute="${time##*:}"
  echo $(( 10#$hour * 60 + 10#$minute ))
}

minutes_to_time() {
  local minutes="$1"
  while (( minutes < 0 )); do minutes=$(( minutes + 1440 )); done
  minutes=$(( minutes % 1440 ))
  printf "%02d:%02d\n" $(( minutes / 60 )) $(( minutes % 60 ))
}

# Reads JSON from stdin and prints a dotted field path; network data is never evaluated as code.
json_field() {
  /usr/bin/python3 -c '
import json, sys
try:
    value = json.load(sys.stdin)
    for key in sys.argv[1].split("."):
        value = value[int(key)] if isinstance(value, list) else value[key]
except Exception:
    sys.exit(0)
if value is not None:
    print(value)
' "$1"
}

iso_to_local_time() {
  /usr/bin/python3 -c '
import datetime, sys
print(datetime.datetime.fromisoformat(sys.argv[1]).astimezone().strftime("%H:%M"))
' "$1"
}

urlencode() {
  /usr/bin/python3 -c 'import sys, urllib.parse; print(urllib.parse.quote(sys.argv[1]))' "$1"
}

fetch() {
  curl -fsS --max-time 8 "$1" 2>/dev/null || true
}

geocode_name_coordinates() {
  local json
  json="$(fetch "https://geocoding-api.open-meteo.com/v1/search?name=$(urlencode "$1")&count=1&language=zh&format=json")"
  print -r -- "$(json_field results.0.latitude <<< "$json") $(json_field results.0.longitude <<< "$json")"
}

china_ip_coordinates() {
  local line location query
  line="$(fetch https://myip.ipip.net)"
  [[ "$line" == *"来自于：中国"* ]] || return 0

  location="${line#*来自于：中国}"
  location="$(print -r -- "$location" | sed -E 's/^[[:space:]]+//; s/[[:space:]]+(电信|联通|移动|广电|铁通|教育网|鹏博士|科技网|阿里云|腾讯云|华为云|百度云).*//; s/[[:space:]]+$//')"
  [[ -n "$location" ]] || return 0

  query="$(print -r -- "$location" | awk '{print $NF}')"
  geocode_name_coordinates "$query"
}

ip_api_coordinates() {
  local json
  json="$(fetch "$1")"
  print -r -- "$(json_field latitude <<< "$json") $(json_field longitude <<< "$json")"
}

load_saved_location() {
  [[ -z "$MANUAL_LATITUDE" && -z "$MANUAL_LONGITUDE" && -f "$LOCATION_FILE" ]] || return 0
  local key value
  while IFS='=' read -r key value; do
    case "$key" in
      LATITUDE) MANUAL_LATITUDE="$value" ;;
      LONGITUDE) MANUAL_LONGITUDE="$value" ;;
      SOURCE) MANUAL_SOURCE="$value" ;;
    esac
  done < "$LOCATION_FILE"
}

write_fallback_schedule() {
  {
    echo "SCHEDULE_DATE=$(date +%Y-%m-%d)"
    echo "SCHEDULE_SOURCE=fallback"
    echo "MORNING_START=$FALLBACK_MORNING"
    echo "DAY_START=$FALLBACK_DAY"
    echo "EVENING_START=$FALLBACK_EVENING"
    echo "NIGHT_START=$FALLBACK_NIGHT"
  } > "$SCHEDULE_FILE"
}

# Parses the schedule file as data instead of sourcing it.
read_schedule() {
  SCHEDULE_DATE="" SCHEDULE_SOURCE="" MORNING_START="" DAY_START="" EVENING_START="" NIGHT_START=""
  [[ -f "$SCHEDULE_FILE" ]] || return 0
  local key value
  while IFS='=' read -r key value; do
    case "$key" in
      SCHEDULE_DATE|SCHEDULE_SOURCE|MORNING_START|DAY_START|EVENING_START|NIGHT_START)
        typeset -g "$key=$value" ;;
    esac
  done < "$SCHEDULE_FILE"
}

refresh_schedule_if_needed() {
  local today
  today="$(date +%Y-%m-%d)"

  read_schedule
  # A fallback schedule is retried on every check until sun times are available.
  if [[ "$SCHEDULE_DATE" == "$today" && "$SCHEDULE_SOURCE" == "sun" ]]; then
    return 0
  fi

  local coordinates lat="" lon="" location_source=""
  MANUAL_SOURCE="manual"
  load_saved_location

  if [[ -n "$MANUAL_LATITUDE" && -n "$MANUAL_LONGITUDE" ]]; then
    lat="$MANUAL_LATITUDE" lon="$MANUAL_LONGITUDE" location_source="$MANUAL_SOURCE"
  else
    local source url
    for source url in \
      china-ip "" \
      ipwho.is https://ipwho.is/ \
      ipapi.co https://ipapi.co/json/; do
      if [[ "$source" == china-ip ]]; then
        coordinates="$(china_ip_coordinates)"
      else
        coordinates="$(ip_api_coordinates "$url")"
      fi
      lat="${coordinates%% *}" lon="${coordinates##* }"
      if is_coordinate "$lat" && is_coordinate "$lon"; then
        location_source="$source"
        break
      fi
    done
  fi

  if ! is_coordinate "$lat" || ! is_coordinate "$lon"; then
    log "location unavailable, using fallback schedule"
    write_fallback_schedule
    read_schedule
    return 0
  fi

  local sun_json sunrise sunset sunrise_minutes sunset_minutes
  sun_json="$(fetch "https://api.sunrise-sunset.org/json?lat=$lat&lng=$lon&formatted=0&date=$today")"
  sunrise="$(json_field results.sunrise <<< "$sun_json")"
  sunset="$(json_field results.sunset <<< "$sun_json")"

  if [[ -z "$sunrise" || -z "$sunset" ]]; then
    log "sun times unavailable, using fallback schedule"
    write_fallback_schedule
    read_schedule
    return 0
  fi

  sunrise_minutes="$(to_minutes "$(iso_to_local_time "$sunrise")")"
  sunset_minutes="$(to_minutes "$(iso_to_local_time "$sunset")")"

  {
    echo "SCHEDULE_DATE=$today"
    echo "SCHEDULE_SOURCE=sun"
    echo "LOCATION_SOURCE=$location_source"
    echo "LATITUDE=$lat"
    echo "LONGITUDE=$lon"
    echo "MORNING_START=$(minutes_to_time "$sunrise_minutes")"
    echo "DAY_START=$(minutes_to_time "$(( sunrise_minutes + 150 ))")"
    echo "EVENING_START=$(minutes_to_time "$(( sunset_minutes - 75 ))")"
    echo "NIGHT_START=$(minutes_to_time "$(( sunset_minutes + 45 ))")"
  } > "$SCHEDULE_FILE"
  read_schedule
  log "schedule refreshed from $location_source ($lat,$lon)"
}

current_aerial_asset() {
  /usr/bin/python3 - "$STORE" <<'PY'
import plistlib
import sys
from pathlib import Path

store = Path(sys.argv[1])
if not store.exists():
    sys.exit(0)

root = plistlib.loads(store.read_bytes())


def walk(value, name=None):
    if isinstance(value, dict):
        yield name, value
        for child_name, child in value.items():
            yield from walk(child, child_name)
    elif isinstance(value, list):
        for child in value:
            yield from walk(child)


def aerial_asset(node):
    if not isinstance(node, dict):
        return None

    content = node.get("Content")
    if not isinstance(content, dict):
        return None

    choices = content.get("Choices")
    if not choices or not isinstance(choices[0], dict):
        return None

    choice = choices[0]
    if choice.get("Provider") != "com.apple.wallpaper.choice.aerials":
        return None

    config = choice.get("Configuration")
    if not isinstance(config, bytes):
        return None

    try:
        asset = plistlib.loads(config).get("assetID")
    except Exception:
        return None

    return asset if isinstance(asset, str) else None


primary_assets = []
idle_assets = []
saw_primary = False

for name, node in walk(root):
    if name in {"Desktop", "Linked"}:
        saw_primary = True
        asset = aerial_asset(node)
        if asset:
            primary_assets.append(asset)
    elif name == "Idle":
        asset = aerial_asset(node)
        if asset:
            idle_assets.append(asset)

# A single matching display does not mean all spaces and displays match.
if primary_assets and len(set(primary_assets)) == 1:
    print(primary_assets[0])
elif not saw_primary and idle_assets and len(set(idle_assets)) == 1:
    print(idle_assets[0])
PY
}

write_state() {
  local period="$1"
  local asset_id="$2"
  {
    print -r -- "$period"
    print -r -- "$asset_id"
    date +%Y-%m-%d
  } > "$STATE_FILE"
}

prune_backups() {
  local backups=("$STATE_DIR"/Index.*.plist(N.On))
  if (( ${#backups} > BACKUPS_TO_KEEP )); then
    rm -f -- "${backups[@]:$BACKUPS_TO_KEEP}"
  fi
}

set_aerial_asset() {
  local asset_id="$1"
  local backup now
  backup="$STATE_DIR/Index.$(date +%Y%m%d-%H%M%S).plist"
  now="$(date -u +"%Y-%m-%dT%H:%M:%SZ")"

  if [[ ! -f "$STORE" ]]; then
    echo "$LOG_PREFIX wallpaper store not found: $STORE" >&2
    exit 1
  fi

  cp "$STORE" "$backup"
  prune_backups

  /usr/bin/python3 - "$STORE" "$asset_id" "$now" <<'PY'
import datetime
import plistlib
import sys
from pathlib import Path

store = Path(sys.argv[1])
asset_id = sys.argv[2]
updated_at = datetime.datetime.strptime(sys.argv[3], "%Y-%m-%dT%H:%M:%SZ")

root = plistlib.loads(store.read_bytes())
asset_config = plistlib.dumps({"assetID": asset_id}, fmt=plistlib.FMT_BINARY)
dynamic_options = plistlib.dumps(
    {"values": {"style": {"picker": {"_0": {"id": "dynamic"}}}}},
    fmt=plistlib.FMT_BINARY,
)
target_names = {"Desktop", "Idle", "Linked"}


def walk(value, name=None):
    if isinstance(value, dict):
        yield name, value
        for child_name, child in value.items():
            yield from walk(child, child_name)
    elif isinstance(value, list):
        for child in value:
            yield from walk(child)


def first_aerial_options():
    for _, node in walk(root):
        if not isinstance(node, dict):
            continue

        content = node.get("Content")
        if not isinstance(content, dict):
            continue

        choices = content.get("Choices")
        if not choices or not isinstance(choices[0], dict):
            continue

        if choices[0].get("Provider") != "com.apple.wallpaper.choice.aerials":
            continue

        options = content.get("EncodedOptionValues")
        if isinstance(options, bytes):
            return options

    return dynamic_options


encoded_options = first_aerial_options()
updated = 0

for name, node in walk(root):
    if name not in target_names or not isinstance(node, dict):
        continue

    content = node.setdefault("Content", {})
    if not isinstance(content, dict):
        continue

    choices = content.get("Choices")
    if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
        choices = [{}]
        content["Choices"] = choices

    choice = choices[0]
    choice["Provider"] = "com.apple.wallpaper.choice.aerials"
    choice["Configuration"] = asset_config
    choice["Files"] = []

    content["EncodedOptionValues"] = encoded_options
    content.setdefault("Shuffle", "$null")

    node["LastSet"] = updated_at
    node["LastUse"] = updated_at
    updated += 1

if updated == 0:
    raise SystemExit("no compatible wallpaper nodes found")

with store.open("wb") as file:
    plistlib.dump(root, file, fmt=plistlib.FMT_BINARY, sort_keys=False)
PY

  killall WallpaperAgent 2>/dev/null || true
}

# Shows the moon icon at night and the sun icon otherwise.
update_app_icon() {
  local resources="$APP/Contents/Resources"
  local variant="day"
  [[ "$1" == night ]] && variant="night"
  [[ -f "$resources/AppIcon-$variant.icns" ]] || return 0
  cmp -s "$resources/AppIcon-$variant.icns" "$resources/AppIcon.icns" && return 0
  cp "$resources/AppIcon-$variant.icns" "$resources/AppIcon.icns"
  touch "$APP"
  /System/Library/Frameworks/CoreServices.framework/Frameworks/LaunchServices.framework/Support/lsregister -f "$APP" >/dev/null 2>&1 || true
}

trim_log
refresh_schedule_if_needed

now_minutes="$(to_minutes "$(date +%H:%M)")"
morning_minutes="$(to_minutes "$MORNING_START")"
day_minutes="$(to_minutes "$DAY_START")"
evening_minutes="$(to_minutes "$EVENING_START")"
night_minutes="$(to_minutes "$NIGHT_START")"

if (( now_minutes >= night_minutes || now_minutes < morning_minutes )); then
  period="night"
  asset_id="$TAHOE_NIGHT"
elif (( now_minutes >= evening_minutes )); then
  period="evening"
  asset_id="$TAHOE_EVENING"
elif (( now_minutes >= day_minutes )); then
  period="day"
  asset_id="$TAHOE_DAY"
else
  period="morning"
  asset_id="$TAHOE_MORNING"
fi

update_app_icon "$period"

# Reconcile the actual wallpaper on every check; cached state can become stale.
current_asset="$(current_aerial_asset)"
if [[ "$current_asset" == "$asset_id" ]]; then
  write_state "$period" "$asset_id"
  exit 0
fi

set_aerial_asset "$asset_id"

write_state "$period" "$asset_id"

log "set period: $period ($asset_id)"
log "schedule: morning=$MORNING_START day=$DAY_START evening=$EVENING_START night=$NIGHT_START source=$SCHEDULE_SOURCE"
