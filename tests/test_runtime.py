"""Regression tests use only temporary stores and stubbed sun responses."""
import datetime
import json
import os
from pathlib import Path
import plistlib
import shlex
import subprocess
import tempfile
import unittest

SCRIPT = Path(__file__).resolve().parents[1] / "tahoe-time-wallpaper.zsh"


def aerial(asset="expected"):
    return {"Content": {"Choices": [{
        "Provider": "com.apple.wallpaper.choice.aerials",
        "Configuration": plistlib.dumps({"assetID": asset}),
    }]}}


class RuntimeTests(unittest.TestCase):
    def setUp(self):
        self.temporary = tempfile.TemporaryDirectory()
        self.addCleanup(self.temporary.cleanup)
        self.directory = Path(self.temporary.name)

    def shell(self, body, *args):
        result = subprocess.run(
            ["/bin/zsh", "-c", 'source "$1" --functions-only\n'
             'LOCATION_HELPER=/nonexistent-lakelight-test-helper\n'
             'MANUAL_LATITUDE="" MANUAL_LONGITUDE=""\n' + body,
             "test", str(SCRIPT), *map(str, args)],
            env={**os.environ, "LAKELIGHT_NO_NOTIFY": "1", "TZ": "UTC", "XDG_STATE_HOME": str(self.directory / "unused-state")},
            text=True, capture_output=True, check=True,
        )
        self.assertFalse((self.directory / "unused-state").exists(), "Loading functions must not create runtime state")
        return result.stdout.strip()

    def test_automation_without_external_scheduler(self):
        def run(mode):
            return subprocess.run(
                ["/bin/zsh", "-f", str(SCRIPT), mode], check=True, text=True,
                capture_output=True, env={"HOME": str(self.directory), "LAKELIGHT_NO_NOTIFY": "1",
                                          "XDG_STATE_HOME": str(self.directory)}).stdout.strip()

        self.assertEqual(run("--status"), "enabled")
        run("--disable")
        self.assertEqual(run("--status"), "paused")
        run("--automatic")
        self.assertEqual([p.name for p in (self.directory / "wallpaper-rotator").iterdir()], ["paused"])
        run("--enable")
        self.assertEqual(run("--status"), "enabled")

    def test_next_change(self):
        schedule = self.directory / "schedule"
        body = 'SCHEDULE_FILE="$2"; next_change "$3"'
        midnight = 1704067200  # 2024-01-01 UTC
        def check(offset, expected):
            self.assertEqual(int(self.shell(body, schedule, midnight + offset)), midnight + expected)
        check(0, 600)
        data = ("SCHEDULE_DATE=2024-01-01\nSCHEDULE_SOURCE=sun\n"
                "MORNING_START=06:00\nDAY_START=10:00\nEVENING_START=17:00\nNIGHT_START=20:00\n")
        schedule.write_text(data)
        check(0, 6 * 3600)
        check(6 * 3600, 10 * 3600)
        check(20 * 3600, 86400)
        schedule.write_text(data.replace("sun", "fallback"))
        check(0, 600)
        check(6 * 3600 - 1, 6 * 3600)
        schedule.write_text(data.replace("06:00", "bad"))
        check(0, 600)

    def asset(self, root):
        store = self.directory / "Index.plist"
        store.write_bytes(plistlib.dumps(root))
        return self.shell('STORE="$2"\ncurrent_aerial_asset', store)

    def test_all_primary_nodes_must_match(self):
        self.assertEqual(self.asset({"Desktop": aerial(), "nested": {"Linked": aerial()}}), "expected")
        invalid_nodes = [
            {"Content": {"Choices": [{"Provider": "com.apple.wallpaper.choice.image"}]}},
            {"Content": {"Choices": [{"Provider": "com.apple.wallpaper.choice.aerials", "Configuration": b"broken"}]}},
            {"Content": {"Choices": "invalid"}}, {}, aerial("other"),
        ]
        for node in invalid_nodes:
            with self.subTest(node=node):
                self.assertEqual(self.asset({"Desktop": aerial(), "other": {"Linked": node}, "Idle": aerial()}), "")

    def test_unconfigured_slots_are_ignored_like_the_writer(self):
        self.assertEqual(self.asset({"Idle": aerial()}), "expected")
        self.assertEqual(self.asset({"Desktop": "$null", "Idle": aerial()}), "expected")
        self.assertEqual(self.asset({"Desktop": "$null", "Linked": aerial()}), "expected")
        self.assertEqual(self.asset({"Desktop": [], "Linked": aerial()}), "expected")
        self.assertEqual(self.asset({"Idle": aerial(), "other": {"Idle": {}}}), "")
        self.assertEqual(self.asset({}), "")

    def test_mixed_wallpaper_converges_after_write(self):
        store = self.directory / "Index.plist"
        store.write_bytes(plistlib.dumps({
            "one": {"Desktop": aerial()},
            "two": {"Desktop": {"Content": {"Choices": [{"Provider": "com.apple.wallpaper.choice.image"}]}}},
            "three": {"Desktop": {}},
            "four": {"Linked": {"Content": {"Choices": "invalid"}}},
            "unused": {"Linked": "$null"},
        }))
        result = self.shell('''STORE="$2"
STATE_DIR="$3"
killall() { :; }
set_aerial_asset expected
current_aerial_asset''', store, self.directory)
        self.assertEqual(result, "expected")
        self.assertEqual(plistlib.loads(store.read_bytes())["unused"]["Linked"], "$null")

    def test_unknown_content_shape_is_not_partially_written(self):
        store = self.directory / "Index.plist"
        original = plistlib.dumps({"Desktop": aerial(), "other": {"Desktop": {"Content": "invalid"}}})
        store.write_bytes(original)
        with self.assertRaises(subprocess.CalledProcessError):
            self.shell('''STORE="$2"
STATE_DIR="$3"
killall() { :; }
set_aerial_asset replacement''', store, self.directory)
        self.assertEqual(store.read_bytes(), original)

    def test_schedule_boundaries(self):
        # Named expected transitions, with samples throughout every period.
        cases = [
            (["06:00", "10:00", "17:00", "20:00"],
             [(0, "night"), (359, "night"), (360, "morning"), (599, "morning"),
              (600, "day"), (900, "day"), (1019, "day"), (1020, "evening"), (1199, "evening"), (1200, "night"), (1439, "night")]),
            (["05:00", "07:30", "22:45", "00:30"],
             [(0, "evening"), (29, "evening"), (30, "night"), (299, "night"),
              (300, "morning"), (449, "morning"), (450, "day"), (900, "day"), (1364, "day"), (1365, "evening"), (1439, "evening")]),
            (["23:00", "01:30", "10:00", "12:00"],
             [(0, "morning"), (89, "morning"), (90, "day"), (599, "day"), (600, "evening"),
              (719, "evening"), (720, "night"), (1379, "night"), (1380, "morning"), (1439, "morning")]),
        ]
        for times, expectations in cases:
            for minute, expected in expectations:
                with self.subTest(times=times, minute=minute):
                    self.assertEqual(self.shell('period_at "$2" "$3" "$4" "$5" "$6"', minute, *times), expected)

    def test_invalid_schedules_are_rejected(self):
        for times in [
            ["06:00", "06:00", "17:00", "20:00"], ["10:00", "12:30", "10:45", "12:45"],
            ["06:00", "10:00", "17:00", "06:00"], ["6:00", "10:00", "17:00", "20:00"],
            ["24:00", "10:00", "17:00", "20:00"], ["06:60", "10:00", "17:00", "20:00"],
            ["06:00", "", "17:00", "20:00"],
        ]:
            with self.subTest(times=times):
                self.assertEqual(self.shell('if valid_schedule "$2" "$3" "$4" "$5"; then echo valid; else echo invalid; fi', *times), "invalid")

    def test_invalid_fallback_configuration_uses_safe_defaults(self):
        schedule = self.directory / "schedule.env"
        self.shell('''SCHEDULE_FILE="$2"
FALLBACK_MORNING=invalid
write_fallback_schedule''', schedule)
        values = dict(line.split("=", 1) for line in schedule.read_text().splitlines())
        self.assertEqual([values[key + "_START"] for key in ["MORNING", "DAY", "EVENING", "NIGHT"]], ["06:00", "10:00", "17:00", "20:00"])

    def refresh(self, sunrise, sunset, cached=None):
        schedule = self.directory / "schedule.env"
        if cached:
            schedule.write_text(cached)
        fixture = self.directory / "sun.json"
        fixture.write_text(json.dumps({"results": {"sunrise": sunrise, "sunset": sunset}}))
        self.shell('''SCHEDULE_FILE="$2"
LOCATION_FILE="$2.missing"
SUN_FIXTURE="$3"
MANUAL_LATITUDE=1 MANUAL_LONGITUDE=1
fetch() { cat "$SUN_FIXTURE"; }
refresh_schedule_if_needed''', schedule, fixture)
        return dict(line.split("=", 1) for line in schedule.read_text().splitlines())

    def test_sun_schedule_wraps_and_replaces_invalid_cache(self):
        today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        invalid = f"SCHEDULE_DATE={today}\nSCHEDULE_SOURCE=sun\nMORNING_START=05:00\nDAY_START=05:00\nEVENING_START=17:00\nNIGHT_START=20:00\n"
        values = self.refresh(today + "T05:00:00+00:00", today + "T23:45:00+00:00", invalid)
        self.assertEqual(values["SCHEDULE_SOURCE"], "sun")
        self.assertEqual([values[key + "_START"] for key in ["MORNING", "DAY", "EVENING", "NIGHT"]], ["05:00", "07:30", "22:30", "00:30"])

    def test_cache_from_another_time_zone_is_rebuilt(self):
        today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        cached = f"SCHEDULE_DATE={today}\nSCHEDULE_SOURCE=sun\nSCHEDULE_TZ=Asia/Ho_Chi_Minh\nMORNING_START=05:51\nDAY_START=08:21\nEVENING_START=16:17\nNIGHT_START=18:17\n"
        values = self.refresh(today + "T06:00:00+00:00", today + "T18:00:00+00:00", cached)
        self.assertEqual(values["SCHEDULE_TZ"], "UTC")
        self.assertEqual(values["MORNING_START"], "06:00")

    def test_overlapping_or_invalid_sun_times_use_fallback(self):
        for sunrise, sunset in [("2026-10-06T10:00:00Z", "2026-10-06T12:00:00Z"), ("broken", "broken")]:
            values = self.refresh(sunrise, sunset)
            self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")
            self.assertEqual(values["MORNING_START"], "06:00")
            self.assertEqual(values["NIGHT_START"], "20:00")

    def refresh_location(self, location=None, cached=None, setup=""):
        schedule = self.directory / "location-schedule.env"
        location_file = self.directory / "location.env"
        requests = self.directory / "requests.txt"
        for path, content in [(schedule, cached), (location_file, location)]:
            if content is None:
                path.unlink(missing_ok=True)
            else:
                path.write_text(content)
        requests.write_text("")
        today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        fixture = self.directory / "location-sun.json"
        fixture.write_text(json.dumps({"results": {
            "sunrise": today + "T06:00:00+00:00", "sunset": today + "T18:00:00+00:00",
        }}))
        self.shell('''SCHEDULE_FILE="$2"
LOCATION_FILE="$3"
REQUESTS="$4"
SUN_FIXTURE="$5"
fetch() {
  print -r -- "$1" >> "$REQUESTS"
  case "$1" in
    https://api.sunrise-sunset.org/*) cat "$SUN_FIXTURE" ;;
    https://ipwho.is/) print -r -- '{"latitude":39.96,"longitude":-83.00}' ;;
  esac
}
''' + setup + '\nrefresh_schedule_if_needed', schedule, location_file, requests, fixture)
        return (dict(line.split("=", 1) for line in schedule.read_text().splitlines()),
                requests.read_text().splitlines(), schedule.read_text())

    def make_location_helper(self, script, supported=True):
        contents = self.directory / "Helper.app/Contents"
        helper = contents / "MacOS/WallpaperControl"
        helper.parent.mkdir(parents=True, exist_ok=True)
        helper.write_text("#!/bin/sh\n" + script)
        helper.chmod(0o755)
        (contents / "Info.plist").write_bytes(plistlib.dumps(
            {"LakelightBackgroundLocationVersion": 1} if supported else {}))
        return 'LOCATION_HELPER="${LOCATION_FILE:h}/Helper.app/Contents/MacOS/WallpaperControl"'

    def test_default_and_invalid_modes_never_request_ip(self):
        for location in [None, "MODE=invalid\n", "SOURCE=ipwho.is\nLATITUDE=39.96\nLONGITUDE=-83\n"]:
            with self.subTest(location=location):
                values, requests, _ = self.refresh_location(location)
                self.assertEqual(requests, [])
                self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")
                self.assertEqual(values["NIGHT_START"], "20:00")

    def test_legacy_ip_schedule_is_invalidated_immediately(self):
        today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        cached = (f"SCHEDULE_DATE={today}\nSCHEDULE_SOURCE=sun\nSCHEDULE_TZ=UTC\n"
                  "LOCATION_SOURCE=ipwho.is\nLATITUDE=39.96\nLONGITUDE=-83\n"
                  "MORNING_START=19:53\nDAY_START=22:23\nEVENING_START=05:23\nNIGHT_START=07:23\n")
        values, requests, _ = self.refresh_location(cached=cached)
        self.assertEqual(requests, [])
        self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")
        self.assertEqual(values["DAY_START"], "10:00")

    def test_schedule_only_cli_refreshes_without_wallpaper_files(self):
        state_root = self.directory / "state"
        state = state_root / "wallpaper-rotator"
        state.mkdir(parents=True)
        schedule = state / "tahoe-schedule.env"
        today = datetime.datetime.now(datetime.timezone.utc).date().isoformat()
        schedule.write_text(
            f"SCHEDULE_DATE={today}\nSCHEDULE_SOURCE=sun\nSCHEDULE_TZ=UTC\n"
            "LOCATION_SOURCE=ipwho.is\nLATITUDE=39.96\nLONGITUDE=-83\n"
            "MORNING_START=19:53\nDAY_START=22:23\nEVENING_START=05:23\nNIGHT_START=07:23\n")
        subprocess.run(["/bin/zsh", str(SCRIPT), "--schedule-only"],
            env={**os.environ, "HOME": str(self.directory / "empty-home"),
                 "XDG_STATE_HOME": str(state_root), "TZ": "UTC",
                 "MANUAL_LATITUDE": "", "MANUAL_LONGITUDE": ""},
            text=True, capture_output=True, check=True)
        values = dict(line.split("=", 1) for line in schedule.read_text().splitlines())
        self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")
        self.assertEqual(values["NIGHT_START"], "20:00")
        self.assertEqual(list(state.iterdir()), [schedule], "Preview refresh must not create wallpaper state or backups")
        self.assertFalse((self.directory / "empty-home").exists())

    def test_schedule_only_never_calls_wallpaper_operations(self):
        output = self.shell('''STATE_DIR="$2"
trim_log() { :; }
refresh_schedule_if_needed() { print refreshed; }
current_aerial_asset() { print unexpected-read; return 1; }
set_aerial_asset() { print unexpected-write; return 1; }
write_state() { print unexpected-state; return 1; }
killall() { print unexpected-kill; return 1; }
main --schedule-only''', self.directory)
        self.assertEqual(output, "refreshed")

    def test_saved_system_or_legacy_manual_location_survives_helper_failure(self):
        for location in [
            "MODE=system\nSOURCE=corelocation\nLATITUDE=1.29\nLONGITUDE=103.85\n",
            "SOURCE=manual\nLATITUDE=1.29\nLONGITUDE=103.85\n",
        ]:
            with self.subTest(location=location):
                setup = self.make_location_helper("exit 1\n")
                values, requests, _ = self.refresh_location(location, setup=setup)
                self.assertEqual(values["LATITUDE"], "1.29")
                self.assertEqual(values["SCHEDULE_SOURCE"], "sun")
                self.assertEqual(len(requests), 1)
                self.assertIn("api.sunrise-sunset.org", requests[0])

    def test_system_helper_result_is_loaded_before_schedule_selection(self):
        setup = self.make_location_helper('[ "$1" = --refresh-location ] || exit 1\n'
            'printf "MODE=system\\nSOURCE=corelocation\\nLATITUDE=1.29\\nLONGITUDE=103.85\\n" > '
            + shlex.quote(str(self.directory / "location.env")) + '\n')
        values, requests, _ = self.refresh_location(setup=setup)
        self.assertEqual(values["LOCATION_SOURCE"], "corelocation")
        self.assertEqual(values["LATITUDE"], "1.29")
        self.assertEqual(len(requests), 1)

        values, requests, _ = self.refresh_location(setup=setup + '\nLAKELIGHT_SKIP_LOCATION_REFRESH=1')
        self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")
        self.assertEqual(requests, [], "Foreground checks must not repeat their completed location attempt")

    def test_old_app_without_background_support_is_not_launched(self):
        marker = self.directory / "unexpected-launch"
        setup = self.make_location_helper('touch ' + shlex.quote(str(marker)), supported=False)
        values, requests, _ = self.refresh_location(setup=setup)
        self.assertFalse(marker.exists())
        self.assertEqual(requests, [])
        self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")

    def test_ip_lookup_requires_explicit_mode_and_ignores_saved_coordinates(self):
        values, requests, cache = self.refresh_location(
            "MODE=ip\nSOURCE=corelocation\nLATITUDE=1.29\nLONGITUDE=103.85\n")
        self.assertEqual(values["LOCATION_SOURCE"], "ipwho.is")
        self.assertEqual(values["LATITUDE"], "39.96")
        self.assertIn("https://ipwho.is/", requests)
        _, requests, _ = self.refresh_location("MODE=ip\n", cache)
        self.assertEqual(requests, [], "An unchanged IP preference keeps the daily cache")
        values, requests, _ = self.refresh_location("MODE=system\n", cache)
        self.assertEqual(requests, [], "Leaving IP mode must not retain or refresh its coordinates")
        self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")

    def test_changed_saved_location_invalidates_same_day_cache(self):
        location = "MODE=system\nSOURCE=corelocation\nLATITUDE=1.29\nLONGITUDE=103.85\n"
        _, _, cache = self.refresh_location(location)
        _, requests, _ = self.refresh_location(location, cache)
        self.assertEqual(requests, [], "An unchanged saved location keeps the daily cache")
        values, requests, _ = self.refresh_location(location.replace("103.85", "104.85"), cache)
        self.assertEqual(len(requests), 1)
        self.assertEqual(values["LONGITUDE"], "104.85")

    def test_out_of_range_saved_coordinates_use_fallback_without_network(self):
        for latitude, longitude in [(91, 103), (1, -181), ("nan", 1), (1, "$(touch nope)")]:
            with self.subTest(latitude=latitude, longitude=longitude):
                values, requests, _ = self.refresh_location(
                    f"MODE=system\nSOURCE=corelocation\nLATITUDE={latitude}\nLONGITUDE={longitude}\n")
                self.assertEqual(requests, [])
                self.assertEqual(values["SCHEDULE_SOURCE"], "fallback")

    def test_environment_coordinates_override_ip_preference(self):
        values, requests, _ = self.refresh_location("MODE=ip\n", setup="MANUAL_LATITUDE=1 MANUAL_LONGITUDE=103")
        self.assertEqual(values["LOCATION_SOURCE"], "manual")
        self.assertEqual(values["LATITUDE"], "1")
        self.assertEqual(len(requests), 1)
        self.assertIn("api.sunrise-sunset.org", requests[0])


if __name__ == "__main__":
    unittest.main()
