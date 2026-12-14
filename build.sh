#!/bin/bash
# Builds EarSwitch.app (Apple Silicon + Intel) and packages it for testers.
# Usage:  ./build.sh            -> build/EarSwitch.app, dist/EarSwitch-<version>.dmg and .zip
#         ./build.sh --install  -> also copies the app to /Applications and opens it
set -euo pipefail
cd "$(dirname "$0")"
trap 'echo; echo "BUILD FAILED at line $LINENO. Copy the messages above and send them over."' ERR

VERSION="0.1.1"
BUILD_NUMBER="2"

# Prefer the full Xcode toolchain when installed (the Command Line Tools alone
# can lack SwiftUI's compiler plugins).
if [ -z "${DEVELOPER_DIR:-}" ] && [ -d /Applications/Xcode.app/Contents/Developer ]; then
  if DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer xcrun swiftc --version >/dev/null 2>&1; then
    export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
    echo "Using Xcode's Swift compiler"
  else
    echo "Note: Xcode is installed but not ready (open it once, or run: sudo xcodebuild -license accept). Using the Command Line Tools."
  fi
fi

if ! xcrun --find swiftc >/dev/null 2>&1; then
  echo "Swift compiler not found. Install the Xcode Command Line Tools:  xcode-select --install"
  exit 1
fi

rm -rf build
mkdir -p build dist
SOURCES=(Sources/*.swift)

for ARCH in arm64 x86_64; do
  echo "Compiling for $ARCH..."
  xcrun swiftc -O -swift-version 5 \
    -target "$ARCH-apple-macos13.0" \
    -framework AppKit -framework SwiftUI -framework IOBluetooth -framework CoreBluetooth -framework ServiceManagement \
    "${SOURCES[@]}" -o "build/EarSwitch-$ARCH"
done

APP="build/EarSwitch.app"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
lipo -create build/EarSwitch-arm64 build/EarSwitch-x86_64 -output "$APP/Contents/MacOS/EarSwitch"
sed -e "s/__VERSION__/$VERSION/" -e "s/__BUILD__/$BUILD_NUMBER/" Resources/Info.plist > "$APP/Contents/Info.plist"

if [ -f Resources/AppIcon-1024.png ]; then
  ICONSET="build/AppIcon.iconset"
  mkdir -p "$ICONSET"
  for S in 16 32 128 256 512; do
    sips -z $S $S Resources/AppIcon-1024.png --out "$ICONSET/icon_${S}x${S}.png" >/dev/null
    sips -z $((S*2)) $((S*2)) Resources/AppIcon-1024.png --out "$ICONSET/icon_${S}x${S}@2x.png" >/dev/null
  done
  iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
fi

# Sign and package in a temporary folder: files on the Desktop (especially with
# iCloud Desktop sync) carry extended attributes that make codesign fail.
WORK=$(mktemp -d)
ditto --norsrc --noextattr --noacl "$APP" "$WORK/EarSwitch.app"
xattr -cr "$WORK/EarSwitch.app"
echo "Signing..."
# Ad-hoc signature (no Apple Developer account needed). Testers must approve it once
# in System Settings > Privacy & Security > "Open Anyway". See TESTERS.md.
codesign --force --sign - "$WORK/EarSwitch.app"
codesign --verify "$WORK/EarSwitch.app"

echo "Packaging..."
ZIP="dist/EarSwitch-mac-$VERSION.zip"
DMG="dist/EarSwitch-mac-$VERSION.dmg"
rm -f "$ZIP" "$DMG"
ditto -c -k --norsrc --keepParent "$WORK/EarSwitch.app" "$ZIP"
mkdir -p "$WORK/dmg"
ditto "$WORK/EarSwitch.app" "$WORK/dmg/EarSwitch.app"
ln -s /Applications "$WORK/dmg/Applications"
hdiutil create -volname "EarSwitch" -srcfolder "$WORK/dmg" -ov -format UDZO "$WORK/out.dmg" >/dev/null
cp "$WORK/out.dmg" "$DMG"
rm -rf "$APP"
ditto "$WORK/EarSwitch.app" "$APP"

echo
echo "Done:"
echo "  $APP"
echo "  $DMG   <- send this to testers"
echo "  $ZIP"

if [ "${1:-}" = "--install" ]; then
  pkill -x EarSwitch 2>/dev/null || true
  sleep 1
  if [ -d /Applications/EarSwitch.app ]; then
    # Keep the old copy (e.g. the prototype) in the Trash instead of deleting it.
    mv /Applications/EarSwitch.app "$HOME/.Trash/EarSwitch-old-$(date +%Y%m%d-%H%M%S).app"
    echo "Moved the previous EarSwitch.app to the Trash."
  fi
  ditto "$WORK/EarSwitch.app" /Applications/EarSwitch.app
  open /Applications/EarSwitch.app
  echo "Installed to /Applications and opened."
fi
