#!/bin/bash
# Starts Signer in a simulator and sees whether it is still there after a while. Without one that is running already, it
# makes one and deletes it afterwards.
#
# A version that closes right after it was opened can't get the next one either, and everybody who has updated to it is
# stuck. What Xcode makes of the code depends on its version, so this has to run with the one that builds the release.
# Usage: scripts/check-launch.sh [simulator]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require xcodegen xcodebuild xcrun jq

DD="${SIGNER_DD:-build/dd-launch}"
xcodegen generate --spec project.yml --quiet
xcb build -project Signer.xcodeproj -scheme Signer -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO
app="$DD/Build/Products/Release-iphonesimulator/Signer.app"

device="${1:-}"
if [ -z "$device" ]; then
  # The newest iOS there is, and any iPhone that it knows.
  newest="$(xcrun simctl list runtimes --json | jq '[.runtimes[] | select(.isAvailable and .platform == "iOS")]
    | max_by(.version | split(".") | map(tonumber))')"
  runtime="$(jq -r '.identifier // empty' <<< "$newest")"
  [ -n "$runtime" ] || die "there is no iOS simulator"
  phone="$(jq -r '[.supportedDeviceTypes[] | select(.productFamily == "iPhone")] | last | .identifier' <<< "$newest")"
  device="$(xcrun simctl create "Signer launch check" "$phone" "$runtime")"
  trap 'xcrun simctl delete "$device"' EXIT
  echo "launch: made a ${phone##*.} with ${runtime##*.}"
  xcrun simctl bootstatus "$device" -b > /dev/null
fi
xcrun simctl install "$device" "$app"
launched="$(xcrun simctl launch "$device" "$(plist_get "$app/Info.plist" CFBundleIdentifier)")"
# Programs in a simulator are programs of the Mac, and can be looked for like any other.
pid="${launched##*: }"
sleep 20
kill -0 "$pid" 2>/dev/null || die "Signer closed right after it was opened"
echo "launch: Signer runs"
