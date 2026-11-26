#!/bin/sh
# Builds CameraShots.app. Extra arguments go to odin, e.g. ./build.sh -define:PORT=12345
# Set CODESIGN_IDENTITY to a signing certificate to keep the Screen Recording permission between builds.
set -eu
cd "$(dirname "$0")"
app=CameraShots.app
mkdir -p build
rm -rf "$app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
clang -c -O2 -fobjc-arc -Wall -mmacosx-version-min=14.0 src/macos.m -o build/macos.o
odin build src -out:"$app/Contents/MacOS/camerashots" -o:speed -vet -vet-cast -minimum-os-version:14.0 "$@"
cp assets/Info.plist "$app/Contents/Info.plist"
sips -s format icns assets/icon-512.png --out "$app/Contents/Resources/icon.icns" >/dev/null
codesign --force --sign "${CODESIGN_IDENTITY:--}" "$app"
