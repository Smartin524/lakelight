"""Regression tests use only temporary stores and stubbed sun responses."""
import datetime
import json
import os
from pathlib import Path
import plistlib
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
            ["/bin/zsh", "-c", 'source "$1" --functions-only\n' + body,
             "test", str(SCRIPT), *map(str, args)],
            env={**os.environ, "TZ": "UTC", "XDG_STATE_HOME": str(self.directory / "unused-state")},
            text=True, capture_output=True, check=True,
        )
        self.assertFalse((self.directory / "unused-state").exists(), "Loading functions must not create runtime state")
        return result.stdout.strip()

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


if __name__ == "__main__":
    unittest.main()
