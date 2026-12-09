#!/bin/zsh
# Builds an ad-hoc-signed .app so TCC can give the harness a real identity.
# Xcode is not required: Command Line Tools + the macOS SDK are enough.
set -euo pipefail

cd "$(dirname "$0")/.."

INFO="spike/Info.plist"
APP_NAME="$(/usr/libexec/PlistBuddy -c "Print :CFBundleExecutable" "$INFO")"
BUNDLE_ID="$(/usr/libexec/PlistBuddy -c "Print :CFBundleIdentifier" "$INFO")"
APP="build/$APP_NAME.app"
SDK="$(xcrun --show-sdk-path)"
TARGET="arm64-apple-macosx26.0"

mkdir -p build

swiftc \
    -O \
    -sdk "$SDK" \
    -target "$TARGET" \
    spike/Sources/DSP.swift \
    spike/Tests/main.swift \
    -o build/dsp-tests
./build/dsp-tests

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$INFO" "$APP/Contents/Info.plist"

swiftc \
    -O \
    -sdk "$SDK" \
    -target "$TARGET" \
    spike/Sources/SpikeLog.swift \
    spike/Sources/DSP.swift \
    spike/Sources/AudioSpike.swift \
    spike/Sources/main.swift \
    -o "$APP/Contents/MacOS/$APP_NAME"

codesign --force --sign - --identifier "$BUNDLE_ID" "$APP"
codesign --verify --deep --strict "$APP"

echo "built $APP"
echo "run with: open $APP"
