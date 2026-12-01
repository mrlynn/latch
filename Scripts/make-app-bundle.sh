#!/bin/sh
# Build Latch and wrap it in a Latch.app bundle you can keep in /Applications.
# Usage: sh Scripts/make-app-bundle.sh
set -e
cd "$(dirname "$0")/.."
swift build -c release
APP="Latch.app"
rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS"
cp ".build/release/Latch" "$APP/Contents/MacOS/Latch"
mkdir -p "$APP/Contents/Library/LaunchAgents"
cp LaunchAgents/com.mlynn.latch.agent.plist "$APP/Contents/Library/LaunchAgents/"
mkdir -p "$APP/Contents/Resources"
cp Assets/macOS/Latch.icns "$APP/Contents/Resources/"
cat > "$APP/Contents/Info.plist" <<'EOF'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
    <key>CFBundleExecutable</key><string>Latch</string>
    <key>CFBundleIconFile</key><string>Latch</string>
    <key>CFBundleIdentifier</key><string>com.mlynn.latch</string>
    <key>CFBundleName</key><string>Latch</string>
    <key>CFBundlePackageType</key><string>APPL</string>
    <key>CFBundleShortVersionString</key><string>0.1.1</string>
    <key>CFBundleVersion</key><string>2</string>
    <key>LSUIElement</key><true/>
    <key>LSMinimumSystemVersion</key><string>13.0</string>
    <key>NSCameraUsageDescription</key><string>Latch takes a photo when someone fails to unlock an app, or opens one, as you choose. Photos stay on this Mac unless you turn on sending them in alerts.</string>
    <key>NSLocalNetworkUsageDescription</key><string>Latch listens for your paired iPhone while an unlock code is on screen.</string>
    <key>NSBonjourServices</key><array><string>_latchunlock._tcp</string></array>
    <key>NSPrincipalClass</key><string>NSApplication</string>
</dict>
</plist>
EOF
# A stable signature keeps Accessibility and Keychain grants across rebuilds.
# Override with LATCH_SIGN_IDENTITY. The default is the first Apple Development
# certificate, by hash because several can share a name.
IDENTITY="${LATCH_SIGN_IDENTITY:-$(security find-identity -v -p codesigning | awk '/"Apple Development: / { print $2; exit }')}"
if [ -z "$IDENTITY" ]; then
  echo "No Apple Development certificate found; signing ad hoc." >&2
  IDENTITY="-"
fi
codesign --force --options runtime --entitlements Latch.entitlements --sign "$IDENTITY" "$APP"

echo "Built $APP - drag it to /Applications, then open it."
