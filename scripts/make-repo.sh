#!/bin/bash
# Prints a repo in AltStore's format with one app in it: the version of Signer that gets released. It lies next to the
# IPA in every release. Signer looks there for a newer version of itself, and other signers can use it as well.
# Usage: scripts/make-repo.sh <ipa> <tag>
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require unzip shasum jq

ipa="${1:?usage: scripts/make-repo.sh <ipa> <tag>}"
tag="${2:?usage: scripts/make-repo.sh <ipa> <tag>}"
home="https://github.com/6a6179/Signer"
icon="https://raw.githubusercontent.com/6a6179/Signer/main/.github/icon.png"

work="$(mktemp -d "${TMPDIR:-/tmp}/signer-repo.XXXXXX")"
trap 'rm -rf "$work"' EXIT
unzip -p "$ipa" Payload/Signer.app/Info.plist > "$work/Info.plist"

# What the release is called and what is in it can only differ by mistake, and then nobody could ever update to it.
version="$(plist_get "$work/Info.plist" CFBundleShortVersionString)"
named="${tag#v}"
[ "$version" = "${named%%-*}" ] || die "the IPA is version $version, and the tag is $tag"

# The notes are written for a web page. Apps show them as they are.
scripts/release-notes.sh "$tag" | sed -e 's/`//g' -e 's/\*\*//g' -e 's/^- /• /' > "$work/notes"

jq --null-input \
  --arg home "$home" --arg icon "$icon" --arg version "$version" --rawfile notes "$work/notes" \
  --arg build "$(plist_get "$work/Info.plist" CFBundleVersion)" \
  --arg bundleID "$(plist_get "$work/Info.plist" CFBundleIdentifier)" \
  --arg system "$(plist_get "$work/Info.plist" MinimumOSVersion)" \
  --arg date "$(date -u +%Y-%m-%dT%H:%M:%SZ)" \
  --arg url "$home/releases/download/$tag/$(basename "$ipa")" \
  --arg sha256 "$(shasum -a 256 "$ipa" | cut -d ' ' -f 1)" \
  --argjson size "$(wc -c < "$ipa")" \
  '{
    name: "Signer",
    identifier: "\($bundleID).repo",
    subtitle: "New versions of Signer",
    website: $home,
    iconURL: $icon,
    apps: [{
      name: "Signer",
      bundleIdentifier: $bundleID,
      developerName: "6a6179",
      subtitle: "Signs apps on your iPhone or iPad",
      localizedDescription: "Signs iOS apps on the device itself with your own certificate, adds tweaks, and installs them without a computer.",
      iconURL: $icon,
      category: "utilities",
      versions: [{
        version: $version,
        buildVersion: $build,
        date: $date,
        localizedDescription: ($notes | rtrimstr("\n")),
        downloadURL: $url,
        size: $size,
        sha256: $sha256,
        minOSVersion: $system
      }],
      appPermissions: { entitlements: [], privacy: {} }
    }],
    news: []
  }'
