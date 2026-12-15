#!/bin/bash
# Builds Salai.app with the Swift compiler that comes with Xcode.
#   ./build.sh            -> builds into ./build/
#   ./build.sh --install  -> builds, copies to /Applications and opens it
set -euo pipefail

APP_NAME="Salai"
BUNDLE_ID="com.local.salai"
VERSION="1.1.1"

cd "$(dirname "$0")"
ARCH="$(uname -m)"
SDK="$(xcrun --sdk macosx --show-sdk-path)"
APP="build/$APP_NAME.app"

echo "Building $APP_NAME ($ARCH)…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

xcrun swiftc -O -swift-version 5 -parse-as-library \
  -target "$ARCH-apple-macos13.0" -sdk "$SDK" \
  Sources/*.swift -o "$APP/Contents/MacOS/$APP_NAME"

# App icon: Resources/AppIcon.png -> AppIcon.icns (sips and iconutil ship with macOS)
ICONSET="build/AppIcon.iconset"
rm -rf "$ICONSET" && mkdir -p "$ICONSET"
for size in 16 32 128 256 512; do
  sips -z $size $size Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}.png" >/dev/null
  sips -z $((size*2)) $((size*2)) Resources/AppIcon.png --out "$ICONSET/icon_${size}x${size}@2x.png" >/dev/null
done
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"

cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleExecutable</key><string>$APP_NAME</string>
  <key>CFBundleIdentifier</key><string>$BUNDLE_ID</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundleName</key><string>$APP_NAME</string>
  <key>CFBundleDisplayName</key><string>$APP_NAME</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>$VERSION</string>
  <key>CFBundleVersion</key><string>$VERSION</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

# Ad-hoc signature: fine for your own Mac, no developer account needed.
codesign --force --sign - "$APP"
echo "Built: $APP"

if [[ "${1:-}" == "--install" ]]; then
  # Remove the earlier build that used the working name "ResolveBackup".
  if [[ -d "/Applications/ResolveBackup.app" ]]; then
    echo "Removing the old ResolveBackup.app (your settings are carried over)…"
    pkill -x ResolveBackup 2>/dev/null || true
    rm -rf "/Applications/ResolveBackup.app"
  fi
  pkill -x "$APP_NAME" 2>/dev/null || true
  sleep 1
  rm -rf "/Applications/$APP_NAME.app"
  cp -R "$APP" /Applications/
  open "/Applications/$APP_NAME.app"
  echo "Installed to /Applications and launched. Look for the two overlapping squares in the menu bar."
fi
