#!/bin/bash
# Builds "Agent Ring.app" into dist/ (and a zip for releases).
# Needs Xcode or the Xcode Command Line Tools (xcode-select --install).
set -euo pipefail
cd "$(dirname "$0")/.."

VERSION="0.1.0"
APP="dist/Agent Ring.app"

echo "→ Building (release)…"
if swift build -c release --arch arm64 --arch x86_64 >/dev/null 2>&1; then
  BIN="$(swift build -c release --arch arm64 --arch x86_64 --show-bin-path)"
  echo "  universal (Apple silicon + Intel)"
else
  swift build -c release
  BIN="$(swift build -c release --show-bin-path)"
  echo "  this Mac's architecture only"
fi

echo "→ Making icon…"
ICONSET="$(mktemp -d)/AppIcon.iconset"
mkdir -p "$ICONSET"
swift scripts/make-icon.swift "$ICONSET/icon_512x512@2x.png" >/dev/null
for s in 16 32 128 256 512; do
  sips -z $s $s "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}.png" >/dev/null
  d=$((s * 2))
  [ $s -ne 512 ] && sips -z $d $d "$ICONSET/icon_512x512@2x.png" --out "$ICONSET/icon_${s}x${s}@2x.png" >/dev/null
done

echo "→ Assembling app…"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/AgentRing" "$APP/Contents/MacOS/AgentRing"
cp "$BIN/ring" "$APP/Contents/MacOS/ring"
cp Resources/ring.html "$APP/Contents/Resources/ring.html"
iconutil -c icns "$ICONSET" -o "$APP/Contents/Resources/AppIcon.icns"
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
  <key>CFBundleName</key><string>Agent Ring</string>
  <key>CFBundleDisplayName</key><string>Agent Ring</string>
  <key>CFBundleIdentifier</key><string>dev.agentring.app</string>
  <key>CFBundleExecutable</key><string>AgentRing</string>
  <key>CFBundleIconFile</key><string>AppIcon</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>${VERSION}</string>
  <key>CFBundleVersion</key><string>${VERSION}</string>
  <key>LSMinimumSystemVersion</key><string>13.0</string>
  <key>LSUIElement</key><true/>
  <key>NSHighResolutionCapable</key><true/>
</dict>
</plist>
PLIST

echo "→ Signing (ad-hoc)…"
codesign --force --deep --sign - "$APP" >/dev/null 2>&1

( cd dist && rm -f "Agent-Ring-${VERSION}.zip" && ditto -c -k --keepParent "Agent Ring.app" "Agent-Ring-${VERSION}.zip" )
echo "✓ $APP"
echo "✓ dist/Agent-Ring-${VERSION}.zip"
