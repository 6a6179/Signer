#!/bin/bash
# Builds build/out/ProbeTweak.deb, a package as they are made for jailbroken devices.
# Usage: scripts/build-probe-tweak.sh [iphoneos|iphonesimulator]
set -euo pipefail
cd "$(dirname "$0")/.."
source scripts/lib.sh
require xcrun tar ar

SDK="${1:-iphoneos}"
case "$SDK" in
  iphoneos) TARGET=arm64-apple-ios16.0; NAME=ProbeTweak ;;
  iphonesimulator) TARGET=arm64-apple-ios16.0-simulator; NAME=ProbeTweak-simulator ;;
  *) die "unknown SDK: $SDK" ;;
esac

# A new folder every time, because nothing from an earlier build may end up in the package.
mkdir -p build "$OUT"
WORK="$(mktemp -d build/tweak.XXXXXX)"
trap 'rm -rf "${WORK:?}"' EXIT
DATA="$WORK/data"
LOADED="$DATA/Library/MobileSubstrate/DynamicLibraries"
FRAMEWORK="$DATA/Library/Frameworks/ProbeHelp.framework"
BUNDLE="$DATA/Library/Application Support/ProbeTweak.bundle"
mkdir -p "$LOADED" "$FRAMEWORK" "$BUNDLE" "$WORK/control"

library() { # output, install name, more arguments
  local output="$1" name="$2"
  shift 2
  xcrun --sdk "$SDK" clang -target "$TARGET" -fobjc-arc -Wall -Werror -dynamiclib -install_name "$name" \
    -framework Foundation -o "$output" "$@"
}

# Only its name matters. On a device, the library that has the functions comes with the jailbreak.
echo 'void MSHookMessageEx(void) {} void MSHookFunction(void) {}' > "$WORK/substrate.c"
library "$WORK/substrate" /Library/Frameworks/CydiaSubstrate.framework/CydiaSubstrate "$WORK/substrate.c"
library "$FRAMEWORK/ProbeHelp" /Library/Frameworks/ProbeHelp.framework/ProbeHelp Probe/Tweak/ProbeHelp.m
library "$LOADED/ProbeTweak.dylib" /Library/MobileSubstrate/DynamicLibraries/ProbeTweak.dylib \
  Probe/Tweak/ProbeTweak.m "$WORK/substrate" "$FRAMEWORK/ProbeHelp"

plutil -create xml1 "$FRAMEWORK/Info.plist"
plutil -insert CFBundleIdentifier -string cat.string.signer.probehelp "$FRAMEWORK/Info.plist"
plutil -insert CFBundleExecutable -string ProbeHelp "$FRAMEWORK/Info.plist"
echo '{ Filter = { Bundles = ( "cat.string.signer.probe" ); }; }' > "$LOADED/ProbeTweak.plist"
printf found > "$BUNDLE/found.txt"
printf 'Package: cat.string.signer.probetweak\nName: Probe Tweak\nVersion: 1.0\nArchitecture: iphoneos-arm\n' \
  > "$WORK/control/control"

pack() { tar --no-mac-metadata --no-xattrs --uid 0 --gid 0 --xz -cf "$WORK/$1.tar.xz" -C "$WORK/$1" .; }
pack control
pack data
echo 2.0 > "$WORK/debian-binary"
( cd "$WORK" && ar -rcS package.deb debian-binary control.tar.xz data.tar.xz )
mv -f "$WORK/package.deb" "$OUT/$NAME.deb"
ls -l "$OUT/$NAME.deb"
