#!/bin/zsh
set -euo pipefail
cd "${0:A:h}"

VERSION="$(<VERSION)"
if [[ -n ${MACEQ_BUILD_NUMBER:-} ]]; then
  NUMBER=$MACEQ_BUILD_NUMBER
else
  NUMBER="$(git rev-list --count HEAD)"
fi
IDENTITY=${MACEQ_SIGN_ID:--}
OUT=${MACEQ_OUT:-build}
KEYCHAIN=()
[[ -n ${MACEQ_KEYCHAIN:-} ]] && KEYCHAIN=(--keychain "$MACEQ_KEYCHAIN")
SIGN=(--force --sign "$IDENTITY" $KEYCHAIN)
[[ $IDENTITY != - ]] && SIGN+=(--options runtime --timestamp)
SWIFTFLAGS=()
[[ -n ${MACEQ_TEST_FEED:-} ]] && SWIFTFLAGS=(-Xswiftc -DTEST_FEED)

FLAGS=(-c release --arch arm64 --arch x86_64 $SWIFTFLAGS)
swift build $FLAGS
BIN="$(swift build $FLAGS --show-bin-path)"
APP="$OUT/mac-eq.app"
mkdir -p "$OUT"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources" "$APP/Contents/Frameworks"
cp "$BIN/MacEQ" "$APP/Contents/MacOS/MacEQ"
cp Info.plist "$APP/Contents/Info.plist"
cp THIRD_PARTY_NOTICES.md LICENSE "$APP/Contents/Resources/"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleVersion $NUMBER" "$APP/Contents/Info.plist"
ditto "$BIN/Sparkle.framework" "$APP/Contents/Frameworks/Sparkle.framework"
install_name_tool -add_rpath @executable_path/../Frameworks "$APP/Contents/MacOS/MacEQ"

T="$(mktemp -d)"
swift tools/icon.swift "$T/icon.png"
mkdir "$T/AppIcon.iconset"
for s in 16 32 128 256 512; do
  sips -z $s $s "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
  sips -z $((s*2)) $((s*2)) "$T/icon.png" --out "$T/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
done
iconutil -c icns "$T/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns"
cp "$T/icon.png" "$OUT/icon.png"
rm -rf "$T"

cp "$BIN/mac-eq" "$OUT/mac-eq"
codesign $SIGN "$OUT/mac-eq"

FRAMEWORK="$APP/Contents/Frameworks/Sparkle.framework"
HELPERS="$FRAMEWORK/Versions/B"
for code in "$HELPERS/XPCServices/Installer.xpc" "$HELPERS/XPCServices/Downloader.xpc" \
  "$HELPERS/Autoupdate" "$HELPERS/Updater.app" "$FRAMEWORK" "$APP"; do
  [[ -e $code ]] && codesign $SIGN "$code"
done
codesign --verify --deep --strict "$APP"

if [[ -z ${MACEQ_NO_DMG:-} ]]; then
  DMG="$OUT/mac-eq-$VERSION.dmg"
  STAGE="$(mktemp -d)"
  cp -R "$APP" "$STAGE/"
  ln -s /Applications "$STAGE/Applications"
  rm -f "$DMG"
  hdiutil create -quiet -volname "mac-eq" -srcfolder "$STAGE" -fs HFS+ -format UDZO -ov "$DMG"
  rm -rf "$STAGE"
  echo "built $APP, $OUT/mac-eq and $DMG"
else
  echo "built $APP and $OUT/mac-eq"
fi
