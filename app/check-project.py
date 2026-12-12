#!/usr/bin/env python3
"""Fail when a Swift file is missing from its Xcode target.

The project uses explicit file lists rather than folder-synchronized groups, so
a new file under app/Sources or app/Tests is invisible to Xcode until
project.pbxproj names it. build.sh runs this before xcodebuild.
"""

from __future__ import annotations

import json
import subprocess
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parent.parent
PROJECT = ROOT / "BossAudio.xcodeproj" / "project.pbxproj"
TARGETS = {
    "BossAudio": ROOT / "app" / "Sources",
    "BossAudioTests": ROOT / "app" / "Tests",
}

# Sources compiled into both the app and the unit-test bundle. Testable pure
# code belongs here so the test target does not need its own copy. Adding a
# shared file to only one target fails the check.
SHARED_SOURCES = {
    "AudioApp.swift",
    "AudioBackend.swift",
    "GainSmoother.swift",
    "LaunchAtLogin.swift",
    "Log.swift",
    "Mixer.swift",
    "PanelPresentation.swift",
    "PermissionState.swift",
    "RealtimeDSP.swift",
    "SystemSettings.swift",
}


def load_objects() -> dict:
    try:
        output = subprocess.run(
            ["plutil", "-convert", "json", "-o", "-", str(PROJECT)],
            check=True,
            capture_output=True,
            text=True,
        ).stdout
    except (OSError, subprocess.CalledProcessError) as error:
        sys.exit(f"check-project: could not read {PROJECT}: {error}")
    return json.loads(output)["objects"]


def source_names(objects: dict, target_name: str) -> set[str]:
    targets = [
        object_
        for object_ in objects.values()
        if object_.get("isa") == "PBXNativeTarget" and object_.get("name") == target_name
    ]
    if len(targets) != 1:
        sys.exit(f"check-project: expected exactly one target named {target_name}")

    names: set[str] = set()
    for phase_id in targets[0].get("buildPhases", []):
        phase = objects.get(phase_id, {})
        if phase.get("isa") != "PBXSourcesBuildPhase":
            continue
        for build_file_id in phase.get("files", []):
            build_file = objects.get(build_file_id, {})
            file_ref = objects.get(build_file.get("fileRef", ""), {})
            path = file_ref.get("path")
            if path and path.endswith(".swift"):
                names.add(path)
    return names


def main() -> int:
    objects = load_objects()
    known = {
        path.name
        for directory in TARGETS.values()
        for path in directory.glob("*.swift")
    }
    ok = True

    for target_name, directory in TARGETS.items():
        wanted = {path.name for path in directory.glob("*.swift")}
        present = source_names(objects, target_name)

        for name in sorted(wanted - present):
            print(
                f"check-project: {target_name} is missing {directory.name}/{name}",
                file=sys.stderr,
            )
            ok = False

        for name in sorted(present - known):
            print(
                f"check-project: {target_name} references {name}, which does not exist",
                file=sys.stderr,
            )
            ok = False

    app_sources = source_names(objects, "BossAudio")
    test_sources = source_names(objects, "BossAudioTests")

    for name in sorted(SHARED_SOURCES):
        if not (ROOT / "app" / "Sources" / name).is_file():
            print(
                f"check-project: shared source app/Sources/{name} does not exist",
                file=sys.stderr,
            )
            ok = False

    for name in sorted(SHARED_SOURCES - app_sources):
        print(
            f"check-project: BossAudio is missing shared source app/Sources/{name}",
            file=sys.stderr,
        )
        ok = False

    for name in sorted(SHARED_SOURCES - test_sources):
        print(
            f"check-project: BossAudioTests is missing shared source app/Sources/{name}",
            file=sys.stderr,
        )
        ok = False

    if not ok:
        print(
            "check-project: update BossAudio.xcodeproj; shared code also goes in the test target",
            file=sys.stderr,
        )
        return 1
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
