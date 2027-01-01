#!/bin/bash
# Builds what the phone test needs, into build/out:
#   Probe-test.ipa   an app from somebody who had an app group, a keychain group and iCloud. It loses all of that when
#                    it is signed again, and says how it copes.
#   ProbeTweak.deb   a tweak for it
# On the phone, open the IPA in Signer, add the tweak to it, sign it and install it. Its list should be all green.
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require codesign plutil zip ditto

scripts/build-ipa.sh Probe
scripts/build-probe-tweak.sh iphoneos

# A new folder every time, because nothing from an earlier build may end up in the package.
WORK="$(mktemp -d build/phone-test.XXXXXX)"
trap 'rm -rf "${WORK:?}"' EXIT
ditto build/ipa-Probe/Payload "$WORK/Payload"
APP="$WORK/Payload/Probe.app"

# Signs without a certificate, with what the first developer was allowed to do. Nobody has that team.
sign() { # bundle, bundle ID
  local plist="$WORK/$2.plist"
  plutil -create xml1 "$plist"
  plutil -insert application-identifier -string "OLDTEAM123.$2" "$plist"
  plutil -insert 'com\.apple\.developer\.team-identifier' -string OLDTEAM123 "$plist"
  plutil -insert 'com\.apple\.security\.application-groups' -json '["group.cat.string.signer.probe"]' "$plist"
  plutil -insert keychain-access-groups -json '["OLDTEAM123.cat.string.signer.shared"]' "$plist"
  plutil -insert 'com\.apple\.developer\.icloud-services' -json '["CloudKit"]' "$plist"
  plutil -insert 'com\.apple\.developer\.icloud-container-identifiers' -json '["iCloud.cat.string.signer.probe"]' "$plist"
  codesign --force --sign - --entitlements "$plist" --generate-entitlement-der "$1"
}
sign "$APP/PlugIns/ProbeWidget.appex" cat.string.signer.probe.widget
sign "$APP" cat.string.signer.probe
codesign --verify --strict --deep "$APP"

( cd "$WORK" && zip -qry -X Probe-test.ipa Payload )
mv -f "$WORK/Probe-test.ipa" "$OUT/Probe-test.ipa"
ls -l "$OUT/Probe-test.ipa" "$OUT/ProbeTweak.deb"
