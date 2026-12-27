#!/bin/sh
# Build Release/LatchRemote-AppStore.ipa for TestFlight and the App Store. It
# uses iCloud's production environment (see README). With --upload, sends it to
# App Store Connect instead, with the account signed in to Xcode. Each upload
# needs a new CURRENT_PROJECT_VERSION, and an app record for the bundle id.
# Usage: sh Scripts/make-testflight-remote.sh [--upload]
set -e
cd "$(dirname "$0")/.."
case "${1:-}" in
  ""|--upload) ;;
  *) echo "Usage: sh Scripts/make-testflight-remote.sh [--upload]" >&2; exit 2 ;;
esac
OUT="$(mktemp -d)"
trap 'rm -rf "$OUT"' EXIT
cp Scripts/AppStore.plist "$OUT/options.plist"
if [ "${1:-}" = "--upload" ]; then
  plutil -insert destination -string upload "$OUT/options.plist"
fi
xcodebuild -quiet -project Latch.xcodeproj -scheme LatchRemote -configuration Release \
  -destination generic/platform=iOS -archivePath "$OUT/LatchRemote.xcarchive" -allowProvisioningUpdates archive
xcodebuild -quiet -exportArchive -archivePath "$OUT/LatchRemote.xcarchive" \
  -exportOptionsPlist "$OUT/options.plist" -exportPath "$OUT/export" -allowProvisioningUpdates
if [ "${1:-}" = "--upload" ]; then
  echo "Uploaded to App Store Connect."
  exit 0
fi
mkdir -p Release
rm -f Release/LatchRemote-AppStore.ipa
ditto "$OUT/export/LatchRemote.ipa" Release/LatchRemote-AppStore.ipa
echo "Built Release/LatchRemote-AppStore.ipa. Not uploaded."
