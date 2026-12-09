#!/bin/zsh
# Convenience wrapper around Xcode. Use `./app/build.sh` to build the menu-bar
# app and `./app/build.sh test` to run the unit tests.
set -euo pipefail

cd "$(dirname "$0")/.."

if [[ -z "${DEVELOPER_DIR:-}" && -d /Applications/Xcode.app/Contents/Developer ]]; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
fi

DERIVED="$(pwd)/build/DerivedData"
ACTION="${1:-build}"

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
    test)
        xcodebuild \
            -project BossAudio.xcodeproj \
            -scheme BossAudio \
            -configuration Debug \
            -derivedDataPath "$DERIVED" \
            -destination 'platform=macOS' \
            test
        ;;
    *)
        echo "usage: $0 [build|test]" >&2
        exit 2
        ;;
esac
