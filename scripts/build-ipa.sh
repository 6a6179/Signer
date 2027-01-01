#!/bin/bash
# Builds build/out/<App>-<version>-unsigned.ipa and lints it. No signing identity or profile is involved.
# Usage: scripts/build-ipa.sh [Signer|Probe]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require xcodegen xcodebuild zip ditto lipo

NAME="${1:-Signer}"
case "$NAME" in Signer|Probe) ;; *) die "unknown app: $NAME (expected Signer or Probe)" ;; esac

CONFIG="${CONFIG:-Release}"
STAGE="build/ipa-$NAME"
APP="$DD/Build/Products/$CONFIG-iphoneos/$NAME.app"
IPA="$OUT/$NAME-$SIGNER_VERSION-unsigned.ipa"

# Two builds at once would generate the same project over each other, so `make ipas` does it for both beforehand.
[ -n "${SIGNER_GENERATED:-}" ] || xcodegen generate --spec project.yml --quiet
rm -rf "$STAGE" "$APP"
mkdir -p "$STAGE/Payload" "$OUT"
rm -f "$IPA"

xcb build -project Signer.xcodeproj -scheme "$NAME" -configuration "$CONFIG" \
  -destination 'generic/platform=iOS' -derivedDataPath "$DD" \
  ARCHS=arm64 ONLY_ACTIVE_ARCH=NO \
  CODE_SIGNING_ALLOWED=NO CODE_SIGNING_REQUIRED=NO CODE_SIGN_IDENTITY="" CODE_SIGN_ENTITLEMENTS="" \
  MARKETING_VERSION="$SIGNER_VERSION" CURRENT_PROJECT_VERSION="$SIGNER_BUILD" SIGNER_GIT_SHA="$SIGNER_SHA" \
  COMPILER_INDEX_STORE_ENABLE=NO

[ -d "$APP" ] || die "build produced no $APP"

ditto "$APP" "$STAGE/Payload/$NAME.app"
find "$STAGE" -name .DS_Store -delete
# -y keeps symlinks, -X drops extra file attributes so the archive is reproducible enough to diff.
( cd "$STAGE" && zip -qry -X "../../$IPA" Payload )

scripts/lint-ipa.sh "$IPA"

if [ -d "$APP.dSYM" ]; then
  ditto -c -k --keepParent "$APP.dSYM" "$OUT/$NAME-$SIGNER_VERSION-iOS.dSYM.zip"
fi
ls -l "$IPA"
shasum -a 256 "$IPA"
