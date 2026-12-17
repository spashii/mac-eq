#!/bin/sh
# Builds mac-eq.app and the mac-eq CLI (universal) into ./build
set -e
cd "$(dirname "$0")"
FLAGS="-c release --arch arm64 --arch x86_64"
swift build $FLAGS
BIN="$(swift build $FLAGS --show-bin-path)"
APP="build/mac-eq.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/MacEQ" "$APP/Contents/MacOS/MacEQ"
cp Info.plist "$APP/Contents/Info.plist"

# Icon
T="$(mktemp -d)"
swift tools/icon.swift "$T/icon.png"
mkdir "$T/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$T/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$T/icon.png" build/icon.png
rm -rf "$T"

cp "$BIN/mac-eq" build/mac-eq
codesign --force -s - build/mac-eq
codesign --force --deep -s - "$APP"
echo "built $APP and build/mac-eq"
