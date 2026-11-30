#!/bin/sh
# Build Release/Latch.app signed with Developer ID, for sharing. It still has
# to be notarized, and uses iCloud's production environment (see README).
# Usage: sh Scripts/make-release-app.sh
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcodebuild -quiet -project Latch.xcodeproj -scheme Latch -configuration Release \
  -destination generic/platform=macOS -archivePath "$OUT/Latch.xcarchive" archive
xcodebuild -quiet -exportArchive -archivePath "$OUT/Latch.xcarchive" \
  -exportOptionsPlist Scripts/DeveloperID.plist -exportPath "$OUT/export" -allowProvisioningUpdates
codesign --verify --strict --deep "$OUT/export/Latch.app"
mkdir -p Release
rm -rf Release/Latch.app
ditto "$OUT/export/Latch.app" Release/Latch.app
echo "Built Release/Latch.app. Not notarized yet."
