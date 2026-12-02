#!/bin/sh
# Build Release/LatchRemote.ipa, an Ad Hoc build for the iPhones registered in
# the developer account. It uses iCloud's production environment (see README).
# Usage: sh Scripts/make-adhoc-remote.sh
set -e
cd "$(dirname "$0")/.."
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
xcodebuild -quiet -project Latch.xcodeproj -scheme LatchRemote -configuration Release \
  -destination generic/platform=iOS -archivePath "$OUT/LatchRemote.xcarchive" -allowProvisioningUpdates archive
xcodebuild -quiet -exportArchive -archivePath "$OUT/LatchRemote.xcarchive" \
  -exportOptionsPlist Scripts/AdHoc.plist -exportPath "$OUT/export" -allowProvisioningUpdates
mkdir -p Release
rm -f Release/LatchRemote.ipa
ditto "$OUT/export/LatchRemote.ipa" Release/LatchRemote.ipa
echo "Built Release/LatchRemote.ipa."
