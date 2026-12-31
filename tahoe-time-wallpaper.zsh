#!/bin/zsh
set -euo pipefail

STORE="$HOME/Library/Application Support/com.apple.wallpaper/Store/Index.plist"
STATE_DIR="${XDG_STATE_HOME:-$HOME/.local/state}/wallpaper-rotator"
STATE_FILE="$STATE_DIR/tahoe-time-wallpaper-state"
SCHEDULE_FILE="$STATE_DIR/tahoe-schedule.env"
LOCATION_FILE="$STATE_DIR/location.env"
LOCATION_HELPER="$HOME/Applications/Lakelight.app/Contents/MacOS/WallpaperControl"
LOG_FILE="$HOME/Library/Logs/tahoe-time-wallpaper.log"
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

is_location() {
  is_coordinate "$1" && is_coordinate "$2" && \
    (( $1 >= -90 && $1 <= 90 && $2 >= -180 && $2 <= 180 ))
}

to_minutes() {
  local time="$1"
  [[ "$time" =~ '^([01][0-9]|2[0-3]):[0-5][0-9]$' ]] || return 1
  local hour="${time%%:*}"
  local minute="${time##*:}"
  echo $(( 10#$hour * 60 + 10#$minute ))
}

# Offsets from morning must stay in period order, even when night crosses midnight.
valid_schedule() {
  local morning day evening night
  morning="$(to_minutes "$1")" && day="$(to_minutes "$2")" && \
    evening="$(to_minutes "$3")" && night="$(to_minutes "$4")" || return 1
  day=$(( (day - morning + 1440) % 1440 ))
  evening=$(( (evening - morning + 1440) % 1440 ))
  night=$(( (night - morning + 1440) % 1440 ))
  (( 0 < day && day < evening && evening < night ))
}

period_at() {
  local now="$1" morning day evening night
  morning="$(to_minutes "$2")" && day="$(to_minutes "$3")" && \
    evening="$(to_minutes "$4")" && night="$(to_minutes "$5")" || return 1
  now=$(( (now - morning + 1440) % 1440 ))
  day=$(( (day - morning + 1440) % 1440 ))
  evening=$(( (evening - morning + 1440) % 1440 ))
  night=$(( (night - morning + 1440) % 1440 ))
  (( 0 < day && day < evening && evening < night )) || return 1
  if (( now >= night )); then
    echo night
  elif (( now >= evening )); then
    echo evening
  elif (( now >= day )); then
    echo day
  else
    echo morning
  fi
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
  LOCATION_MODE="" SAVED_LATITUDE="" SAVED_LONGITUDE="" SAVED_SOURCE=""
  local key value
  if [[ -f "$LOCATION_FILE" ]]; then
    while IFS='=' read -r key value; do
      case "$key" in
        MODE) LOCATION_MODE="$value" ;;
        LATITUDE) SAVED_LATITUDE="$value" ;;
        LONGITUDE) SAVED_LONGITUDE="$value" ;;
        SOURCE) SAVED_SOURCE="$value" ;;
      esac
    done < "$LOCATION_FILE"
  fi
  # Preserve existing manual settings. Missing or invalid preferences never opt in to IP lookup.
  if [[ -z "$LOCATION_MODE" && "$SAVED_SOURCE" == manual ]]; then
    LOCATION_MODE=manual
  fi
  case "$LOCATION_MODE" in
    system|manual|ip) ;;
    *) LOCATION_MODE=system ;;
  esac
}

refresh_system_location() {
  # The app checks permission and freshness itself; it never prompts from this background command.
  [[ "${LAKELIGHT_SKIP_LOCATION_REFRESH:-0}" != 1 ]] || return 0
  [[ -x "$LOCATION_HELPER" ]] || return 0
  # Old app versions would interpret this as a normal GUI launch and never exit.
  local helper_info="${LOCATION_HELPER:h:h}/Info.plist"
  [[ "$(/usr/libexec/PlistBuddy -c 'Print :LakelightBackgroundLocationVersion' "$helper_info" 2>/dev/null)" == 1 ]] || return 0
  "$LOCATION_HELPER" --refresh-location >/dev/null 2>&1 || true
}

# Times are stored as local clock times, so a cached schedule is only valid in the zone it was built for.
current_timezone() {
  print -r -- "${TZ:-$(readlink /etc/localtime | sed 's|.*/zoneinfo/||')}"
}

write_fallback_schedule() {
  if ! valid_schedule "$FALLBACK_MORNING" "$FALLBACK_DAY" "$FALLBACK_EVENING" "$FALLBACK_NIGHT"; then
    FALLBACK_MORNING=06:00 FALLBACK_DAY=10:00 FALLBACK_EVENING=17:00 FALLBACK_NIGHT=20:00
  fi
  {
    echo "SCHEDULE_DATE=$(date +%Y-%m-%d)"
    echo "SCHEDULE_SOURCE=fallback"
    echo "SCHEDULE_TZ=$(current_timezone)"
    echo "MORNING_START=$FALLBACK_MORNING"
    echo "DAY_START=$FALLBACK_DAY"
    echo "EVENING_START=$FALLBACK_EVENING"
    echo "NIGHT_START=$FALLBACK_NIGHT"
  } > "$SCHEDULE_FILE.$$"
  mv -f "$SCHEDULE_FILE.$$" "$SCHEDULE_FILE"
  publish_change schedule
}

# Parses the schedule file as data instead of sourcing it.
read_schedule() {
  SCHEDULE_DATE="" SCHEDULE_SOURCE="" SCHEDULE_TZ="" SCHEDULE_LOCATION_KEY="" MORNING_START="" DAY_START="" EVENING_START="" NIGHT_START=""
  [[ -f "$SCHEDULE_FILE" ]] || return 0
  local key value
  while IFS='=' read -r key value; do
    case "$key" in
      SCHEDULE_DATE|SCHEDULE_SOURCE|SCHEDULE_TZ|SCHEDULE_LOCATION_KEY|MORNING_START|DAY_START|EVENING_START|NIGHT_START)
        typeset -g "$key=$value" ;;
    esac
  done < "$SCHEDULE_FILE"
}

# Print only a Unix timestamp. The caller owns the timer, not the schedule.
next_change() {
  zmodload zsh/datetime
  local now=${1:-$EPOCHSECONDS} today tomorrow next epoch value
  strftime -s today '%Y-%m-%d' "$now"
  # Use local noon to find tomorrow across daylight saving transitions.
  strftime -s tomorrow '%Y-%m-%d' $(( $(strftime -r '%Y-%m-%d %H:%M' "$today 12:00") + 86400 ))
  next=$(strftime -r '%Y-%m-%d %H:%M' "$tomorrow 00:00")
  read_schedule
  local -a times=("$MORNING_START" "$DAY_START" "$EVENING_START" "$NIGHT_START")
  if [[ "$SCHEDULE_DATE" == "$today" ]] && valid_schedule "${times[@]}"; then
    for value in "${times[@]}"; do
      epoch=$(strftime -r '%Y-%m-%d %H:%M' "$today $value") || continue
      if (( epoch > now && epoch < next )); then next=$epoch; fi
    done
    if [[ "$SCHEDULE_SOURCE" == sun ]]; then print -r -- "$next"; return; fi
  fi
  # Recheck missing or fallback sun times within ten minutes.
  print -r -- "$(( next < now + 600 ? next : now + 600 ))"
}

refresh_schedule_if_needed() {
  local today coordinates lat="" lon="" location_source="" location_key
  today="$(date +%Y-%m-%d)"

  load_saved_location
  if [[ -n "$MANUAL_LATITUDE" || -n "$MANUAL_LONGITUDE" ]]; then
    lat="$MANUAL_LATITUDE" lon="$MANUAL_LONGITUDE" location_source=manual
    location_key="environment:$lat:$lon"
  else
    if [[ "$LOCATION_MODE" == system ]]; then
      refresh_system_location
      load_saved_location
    fi
    if [[ "$LOCATION_MODE" != ip && ( "$SAVED_SOURCE" == manual || "$SAVED_SOURCE" == corelocation ) ]]; then
      lat="$SAVED_LATITUDE" lon="$SAVED_LONGITUDE" location_source="$SAVED_SOURCE"
    fi
    location_key="$LOCATION_MODE:$location_source:$lat:$lon"
  fi

  read_schedule
  # A fallback schedule is retried on every check until sun times are available;
  # a changed location, preference, or time zone also forces a rebuild. Old IP caches have no key.
  if [[ "$SCHEDULE_DATE" == "$today" && "$SCHEDULE_SOURCE" == "sun" && "$SCHEDULE_TZ" == "$(current_timezone)" && \
      "$SCHEDULE_LOCATION_KEY" == "$location_key" ]] && \
      valid_schedule "$MORNING_START" "$DAY_START" "$EVENING_START" "$NIGHT_START"; then
    return 0
  fi

  if [[ "$LOCATION_MODE" == ip && -z "$MANUAL_LATITUDE" && -z "$MANUAL_LONGITUDE" ]]; then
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
      if is_location "$lat" "$lon"; then
        location_source="$source"
        break
      fi
    done
  fi

  if ! is_location "$lat" "$lon"; then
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

  if ! sunrise_minutes="$(to_minutes "$(iso_to_local_time "$sunrise" 2>/dev/null)")" || \
      ! sunset_minutes="$(to_minutes "$(iso_to_local_time "$sunset" 2>/dev/null)")"; then
    log "invalid sun times, using fallback schedule"
    write_fallback_schedule
    read_schedule
    return 0
  fi

  local morning day evening night
  morning="$(minutes_to_time "$sunrise_minutes")"
  day="$(minutes_to_time "$(( sunrise_minutes + 150 ))")"
  evening="$(minutes_to_time "$(( sunset_minutes - 75 ))")"
  night="$(minutes_to_time "$(( sunset_minutes + 45 ))")"
  if ! valid_schedule "$morning" "$day" "$evening" "$night"; then
    log "overlapping sun periods, using fallback schedule"
    write_fallback_schedule
    read_schedule
    return 0
  fi

  {
    echo "SCHEDULE_DATE=$today"
    echo "SCHEDULE_SOURCE=sun"
    echo "SCHEDULE_TZ=$(current_timezone)"
    echo "SCHEDULE_LOCATION_KEY=$location_key"
    echo "LOCATION_SOURCE=$location_source"
    echo "LATITUDE=$lat"
    echo "LONGITUDE=$lon"
    echo "MORNING_START=$morning"
    echo "DAY_START=$day"
    echo "EVENING_START=$evening"
    echo "NIGHT_START=$night"
  } > "$SCHEDULE_FILE.$$"
  mv -f "$SCHEDULE_FILE.$$" "$SCHEDULE_FILE"
  publish_change schedule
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
    if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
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
for name, node in walk(root):
    if name in {"Desktop", "Linked"}:
        primary_assets.append(aerial_asset(node))
    elif name == "Idle":
        idle_assets.append(aerial_asset(node))

# Match the writer's actual dictionary nodes, ignoring unconfigured $null slots.
# A single matching display does not mean all spaces and displays match.
assets = primary_assets if primary_assets else idle_assets
if assets and all(assets) and len(set(assets)) == 1:
    print(assets[0])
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
        if not isinstance(choices, list) or not choices or not isinstance(choices[0], dict):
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
        raise SystemExit("invalid wallpaper Content; store was not modified")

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

  # Lakelight fades the new scene in over the old one and restarts WallpaperAgent underneath;
  # without it (or if it fails before restarting the agent), switch directly.
  if [[ "${LAKELIGHT_NO_CROSSFADE:-}" == 1 || ! -x "$LOCATION_HELPER" ]] \
    || ! "$LOCATION_HELPER" --crossfade "$asset_id" >/dev/null 2>&1; then
    killall WallpaperAgent 2>/dev/null || true
  fi
}

main() {
  mkdir -p "$STATE_DIR"
  trim_log
  refresh_schedule_if_needed
  # A paused app still needs an up-to-date preview without applying it to the desktop.
  [[ "${1:-}" == --schedule-only ]] && return 0

  now_minutes="$(to_minutes "$(date +%H:%M)")"
  period="$(period_at "$now_minutes" "$MORNING_START" "$DAY_START" "$EVENING_START" "$NIGHT_START")"
  case "$period" in
    morning) asset_id="$TAHOE_MORNING" ;;
    day) asset_id="$TAHOE_DAY" ;;
    evening) asset_id="$TAHOE_EVENING" ;;
    night) asset_id="$TAHOE_NIGHT" ;;
  esac

  # Reconcile the actual wallpaper on every check; cached state can become stale.
  current_asset="$(current_aerial_asset)"
  if [[ "$current_asset" == "$asset_id" ]]; then
    write_state "$period" "$asset_id"
    exit 0
  fi

  if [[ "${1:-}" == --automatic && -e "$STATE_DIR/paused" ]]; then return 0; fi
  set_aerial_asset "$asset_id"

  write_state "$period" "$asset_id"

  log "set period: $period ($asset_id)"
  log "schedule: morning=$MORNING_START day=$DAY_START evening=$EVENING_START night=$NIGHT_START source=$SCHEDULE_SOURCE"
}

# Notifications carry no commands. Observers re-read the current state.
publish_change() {
  [[ "${LAKELIGHT_NO_NOTIFY:-0}" != 1 ]] || return 0
  /usr/bin/notifyutil -p "local.lakelight.$UID.$1" || true
}

set_automation() {
  mkdir -p "$STATE_DIR"
  if [[ "$1" == --enable ]]; then
    rm -f "$STATE_DIR/paused"
  else
    : > "$STATE_DIR/paused"
  fi
  publish_change automation
}

case "${1:-}" in
  --functions-only) ;;
  --enable|--disable) set_automation "$1" ;;
  --status) if [[ -e "$STATE_DIR/paused" ]]; then print paused; else print enabled; fi ;;
  --automatic)
    [[ ! -e "$STATE_DIR/paused" ]] || exit 0
    main --automatic ;;
  --next-change) next_change ;;
  --apply|"") main ;;
  --schedule-only) main "$@" ;;
  *) print -u2 -- "Usage: ${0:t} [--status|--enable|--disable|--automatic|--apply|--schedule-only|--next-change]"; exit 2 ;;
esac
