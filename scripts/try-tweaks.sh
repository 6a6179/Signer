#!/bin/bash
# Puts the test tweak and the launch fixes into Probe, the way Signer does it, and starts the result in a simulator that
# is running. Probe's own list then says what works. Changes nothing in the simulator but Probe.
# Usage: scripts/try-tweaks.sh [simulator]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require xcodegen xcodebuild xcrun swift

DEVICE="${1:-booted}"
DD="${SIGNER_DD:-build/dd-tweaks}"
PRODUCTS="$PWD/$DD/Build/Products/Release-iphonesimulator"
RESULT="$PWD/build/try-tweaks"

xcodegen generate --spec project.yml --quiet
xcb build -project Signer.xcodeproj -scheme Probe -configuration Release \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath "$DD" ARCHS=arm64 COMPILER_INDEX_STORE_ENABLE=NO
scripts/build-probe-tweak.sh iphonesimulator

SIGNER_SIMULATOR="$PRODUCTS/Probe.app:$PRODUCTS:$PWD/$OUT/ProbeTweak-simulator.deb:$RESULT" \
  swift test --package-path Packages/SignerKit --filter SimulatorTests

xcrun simctl install "$DEVICE" "$RESULT/Probe.app"
xcrun simctl launch --terminate-running-process "$DEVICE" cat.string.signer.probe
