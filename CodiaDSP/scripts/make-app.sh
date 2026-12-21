#!/bin/bash
# Builds CodiaDSP.app (Apple Silicon + Intel) next to this script's package and signs it ad hoc for local use.
set -euo pipefail
cd "$(dirname "$0")/.."
ARCHS=(--arch arm64 --arch x86_64)
swift build -c release "${ARCHS[@]}" --product CodiaDSP
swift build -c release "${ARCHS[@]}" --product codia-probe
BIN="$(swift build -c release "${ARCHS[@]}" --show-bin-path)"
APP="build/CodiaDSP.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
cp "$BIN/CodiaDSP" "$APP/Contents/MacOS/CodiaDSP"
cp -R "$BIN/CodiaDSP_CodiaKit.bundle" "$APP/Contents/Resources/"
cp "$BIN/codia-probe" build/codia-probe
cp -R "$BIN/CodiaDSP_CodiaKit.bundle" build/ 2>/dev/null || true
ICON=""
# High-resolution icon drawn by scripts/make-icon.swift (redraw: swift scripts/make-icon.swift assets/AppIcon-1024.png).
if [ -f assets/AppIcon-1024.png ]; then
  TMP="$(mktemp -d)"
  mkdir -p "$TMP/AppIcon.iconset"
  for s in 16 32 128 256 512; do
    sips -z $s $s assets/AppIcon-1024.png --out "$TMP/AppIcon.iconset/icon_${s}x${s}.png" >/dev/null
    sips -z $((s*2)) $((s*2)) assets/AppIcon-1024.png --out "$TMP/AppIcon.iconset/icon_${s}x${s}@2x.png" >/dev/null
  done
  iconutil -c icns "$TMP/AppIcon.iconset" -o "$APP/Contents/Resources/AppIcon.icns" && ICON="AppIcon"
  rm -rf "$TMP"
fi
cat > "$APP/Contents/Info.plist" <<PLIST
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0"><dict>
  <key>CFBundleName</key><string>Codia DSP</string>
  <key>CFBundleDisplayName</key><string>Codia DSP</string>
  <key>CFBundleIdentifier</key><string>local.codia-dsp.mac</string>
  <key>CFBundleExecutable</key><string>CodiaDSP</string>
  <key>CFBundlePackageType</key><string>APPL</string>
  <key>CFBundleShortVersionString</key><string>0.1.0</string>
  <key>CFBundleVersion</key><string>1</string>
  <key>LSMinimumSystemVersion</key><string>14.0</string>
  <key>NSHighResolutionCapable</key><true/>
  <key>CFBundleIconFile</key><string>${ICON}</string>
</dict></plist>
PLIST
codesign --force --deep --sign - "$APP"
echo "Built $(pwd)/$APP"
lipo -info "$APP/Contents/MacOS/CodiaDSP"
