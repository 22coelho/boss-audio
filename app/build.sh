#!/bin/zsh
# Convenience wrapper around Xcode. Use `./app/build.sh` to build the menu-bar
# app, `./app/build.sh release` for the optimized daily-use build,
# `./app/build.sh test` to run the unit tests, and `./app/build.sh diagnose`
# for a read-only snapshot of the HAL process list.
set -euo pipefail

cd "$(dirname "$0")/.."

# Build products are not user-facing copies of the app. Keep Spotlight from
# indexing them, so searching for Boss Audio does not list every build.
mkdir -p build
touch build/.metadata_never_index

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

DERIVED="$(pwd)/build/DerivedData"
RELEASE_DERIVED="$(pwd)/build/DerivedData-Release"
ACTION="${1:-build}"

# The project uses explicit file lists, so a new Swift file is invisible until
# project.pbxproj names it. Fail before xcodebuild rather than building stale.
python3 app/check-project.py

# The IOProc is the only real-time code. Reject a logging call, a String or an
# allocation there before it can ship.
python3 app/check-realtime.py

case "$ACTION" in
    build)
        xcodebuild \
            -project BossAudio.xcodeproj \
            -scheme BossAudio \
            -configuration Debug \
            -derivedDataPath "$DERIVED" \
            build
        APP="$DERIVED/Build/Products/Debug/BossAudio.app"
        echo "built $APP"
        echo "run with: open $APP"
        ;;
    release)
        xcodebuild \
            -project BossAudio.xcodeproj \
            -scheme BossAudio \
            -configuration Release \
            -derivedDataPath "$RELEASE_DERIVED" \
            build
        APP="$RELEASE_DERIVED/Build/Products/Release/BossAudio.app"
        echo "built $APP"
        echo "run with: open $APP"
        echo "daily use: copy it to /Applications so Launch at Login can register it"
        ;;
    test)
        xcodebuild \
            -project BossAudio.xcodeproj \
            -scheme BossAudio \
            -configuration Debug \
            -derivedDataPath "$DERIVED" \
            -destination 'platform=macOS' \
            test
        ;;
    diagnose)
        xcodebuild \
            -project BossAudio.xcodeproj \
            -scheme BossAudio \
            -configuration Debug \
            -derivedDataPath "$DERIVED" \
            -quiet \
            build
        "$DERIVED/Build/Products/Debug/BossAudio.app/Contents/MacOS/BossAudio" \
            --dump-audio-processes
        ;;
    *)
        echo "usage: $0 [build|release|test|diagnose]" >&2
        exit 2
        ;;
esac
