#!/bin/bash
# Builds "CM170 Meter.app" (menu bar only, no Dock icon) into ./build/
set -euo pipefail
cd "$(dirname "$0")/.."

# UNIVERSAL=1 builds for both Apple silicon and Intel.
ARCH_FLAGS=()
if [ "${UNIVERSAL:-0}" = "1" ]; then ARCH_FLAGS=(--arch arm64 --arch x86_64); fi

swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"}
BIN="$(swift build -c release ${ARCH_FLAGS[@]+"${ARCH_FLAGS[@]}"} --show-bin-path)/CM170Meter"

APP="build/CM170 Meter.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp "$BIN" "$APP/Contents/MacOS/CM170Meter"
cp Resources/Info.plist "$APP/Contents/Info.plist"

# Ad-hoc signature so macOS will run it and remember privacy permissions for this build.
codesign --force --deep --sign - "$APP"

echo
echo "Built: $APP"
echo "Run:   open \"$APP\""
echo "Debug: \"$APP/Contents/MacOS/CM170Meter\" --probe"
