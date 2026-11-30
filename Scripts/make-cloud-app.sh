#!/bin/sh
# Build Latch.app signed for iCloud, which iPhone alerts need. Sign in to your
# Apple developer account in Xcode > Settings > Accounts first. Xcode may
# create the app identifier, iCloud container and profile in that account.
# Usage: sh Scripts/make-cloud-app.sh
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcodebuild -quiet -project Latch.xcodeproj -scheme Latch -configuration Release \
  -destination platform=macOS -derivedDataPath "$OUT" -allowProvisioningUpdates build
# Only replace the old app once the new one is complete.
BUILT="$OUT/Build/Products/Release/Latch.app"
codesign --verify --strict "$BUILT"
rm -rf Latch.app
ditto "$BUILT" Latch.app
echo "Built Latch.app with iCloud - move it to /Applications, then open it."
