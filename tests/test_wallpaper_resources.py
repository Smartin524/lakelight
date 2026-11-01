#!/usr/bin/env python3
"""Compile the actual model with fixture resources; never start the wallpaper app."""
from pathlib import Path
import platform
import subprocess
import tempfile


PROJECT = Path(__file__).resolve().parents[1]


def main():
    source = (PROJECT / "app/WallpaperControl.swift").read_text()
    marker = "private struct ControlView: View"
    assert source.count(marker) == 1, "Unable to isolate the model from the application entry point"
    source = source.split(marker)[0]
    checks = (PROJECT / "tests/WallpaperResourcesChecks.swift").read_text()
    with tempfile.TemporaryDirectory(prefix="lakelight-resources-") as directory:
        work = Path(directory)
        harness = work / "ResourceHarness.swift"
        harness.write_text(source + "\n" + checks)
        executable = work / "resource-checks"
        subprocess.run([
            "xcrun", "swiftc", "-parse-as-library", "-warnings-as-errors",
            "-target", platform.machine() + "-apple-macosx13.0",
            "-module-cache-path", str(work / "modules"),
            str(PROJECT / "app/ScheduleTimeline.swift"), str(PROJECT / "app/LocationService.swift"), str(harness),
            "-o", str(executable),
        ], check=True)
        subprocess.run([str(executable)], check=True)


if __name__ == "__main__":
    main()
