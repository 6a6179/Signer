#!/bin/bash
# Usage: scripts/lint-ipa.sh path/to/App.ipa
# Checks that an IPA is what a re-signer expects: unsigned, arm64, and with the Info.plist keys the app needs at
# runtime. Reports every violation, then exits 1 if there was at least one.
set -euo pipefail

[ "$#" -eq 1 ] || { echo "usage: $0 <ipa>" >&2; exit 2; }
IPA="$1"
[ -f "$IPA" ] || { echo "lint: no such file: $IPA" >&2; exit 2; }

WORK="$(mktemp -d "${TMPDIR:-/tmp}/signer-lint.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT

FAILS=0
fail() { echo "LINT FAIL: $*" >&2; FAILS=$((FAILS + 1)); }
finish() {
  if [ "$FAILS" -ne 0 ]; then echo "lint: $FAILS violation(s) in $IPA" >&2; exit 1; fi
  echo "lint: $IPA is clean"
  exit 0
}

if ! unzip -tq "$IPA" >/dev/null 2>&1; then
  echo "LINT FAIL: $IPA is not a valid zip archive" >&2
  exit 1
fi
unzip -q "$IPA" -d "$WORK"

# Top level must be exactly Payload/ (no __MACOSX, no stray files) holding exactly one .app.
TOP="$(ls -A "$WORK")"
if [ "$TOP" != "Payload" ]; then fail "top level of the archive must be only Payload/, found: $(echo "$TOP" | tr '\n' ' ')"; fi
APPS=0
APP=""
for d in "$WORK"/Payload/*; do
  case "$d" in
    *.app) APPS=$((APPS + 1)); APP="$d" ;;
    *) fail "unexpected entry in Payload: ${d#"$WORK"/}" ;;
  esac
done
if [ "$APPS" -ne 1 ]; then fail "Payload must contain exactly one .app, found $APPS"; finish; fi

NAME="$(basename "$APP" .app)"
PLIST="$APP/Info.plist"
if [ ! -f "$PLIST" ]; then fail "Info.plist missing"; finish; fi
pb() { /usr/libexec/PlistBuddy -c "Print :$1" "$PLIST" 2>/dev/null; }

# Signing artefacts: the re-signer adds its own; ours would make it reject or mis-handle the bundle.
if [ -n "$(find "$APP" -name _CodeSignature -print -quit)" ]; then fail "_CodeSignature present"; fi
if [ -n "$(find "$APP" -name embedded.mobileprovision -print -quit)" ]; then fail "embedded.mobileprovision present"; fi
if [ -n "$(find "$APP" -name '*.xcent' -print -quit)" ]; then fail "entitlements file (*.xcent) present"; fi

EXE_NAME="$(pb CFBundleExecutable || true)"
if [ -z "$EXE_NAME" ]; then
  fail "CFBundleExecutable missing"
elif [ ! -f "$APP/$EXE_NAME" ]; then
  fail "executable $EXE_NAME missing"
else
  ARCHS="$(lipo -archs "$APP/$EXE_NAME" 2>/dev/null || echo unreadable)"
  if [ "$ARCHS" != "arm64" ]; then fail "executable architectures must be exactly arm64, found: $ARCHS"; fi
  BUILD_INFO="$(vtool -show-build "$APP/$EXE_NAME" 2>/dev/null || true)"
  if ! echo "$BUILD_INFO" | grep -Eq 'platform IOS$'; then
    fail "executable is not built for the iOS device platform (simulator build?)"
  fi
  SIGINFO="$(codesign -dvv "$APP/$EXE_NAME" 2>&1 || true)"
  if echo "$SIGINFO" | grep -Eq '^(Authority|TeamIdentifier)=[A-Za-z0-9]'; then fail "executable carries a signing identity"; fi
fi

# Every app here: no ATS exceptions, a launch screen (iOS 27 SDK builds do not start without one), and a real version.
if pb NSAppTransportSecurity >/dev/null; then fail "NSAppTransportSecurity present (ATS exceptions are not needed and must not ship)"; fi
if ! pb UILaunchScreen >/dev/null; then fail "UILaunchScreen missing"; fi
if [ "$(pb MinimumOSVersion || true)" != "26.0" ]; then fail "MinimumOSVersion is not 26.0"; fi
if [ -z "$(pb CFBundleIdentifier || true)" ]; then fail "CFBundleIdentifier missing"; fi
# shellcheck disable=SC2016  # the literal text $( is what an unsubstituted build setting looks like
for key in CFBundleShortVersionString CFBundleVersion SignerGitSHA; do
  val="$(pb "$key" || true)"
  if [ -z "$val" ]; then
    fail "$key missing or empty"
  elif echo "$val" | grep -q '\$('; then
    fail "$key was not substituted at build time: $val"
  fi
done
if [ ! -f "$APP/Assets.car" ]; then fail "Assets.car missing (asset catalog not compiled)"; fi
if ! pb CFBundleIcons >/dev/null; then fail "CFBundleIcons missing (app icon not wired)"; fi

if [ "$NAME" = "Signer" ]; then
  # Silent audio keeps the local server answering while iOS downloads from it.
  if ! (pb UIBackgroundModes || true) | grep -Eq '^[[:space:]]+audio$'; then fail "UIBackgroundModes lacks audio"; fi
  if [ "$(pb ITSAppUsesNonExemptEncryption || true)" != "false" ]; then fail "ITSAppUsesNonExemptEncryption is not false"; fi
  # Keys and certificates must never end up somewhere the Files app can reach by accident.
  if [ "$(pb UIFileSharingEnabled || true)" = "true" ]; then fail "UIFileSharingEnabled is on"; fi
  # Copies of these go into the apps that Signer signs. A program with tweaks only names Hooks, which has to bring Compat
  # along.
  for library in Hooks Compat; do
    file="$APP/Runtime/$library.dylib"
    if [ ! -f "$file" ]; then fail "Runtime/$library.dylib missing"; continue; fi
    archs="$(lipo -archs "$file" 2>/dev/null || echo unreadable)"
    if [ "$archs" != "arm64" ]; then fail "$library.dylib must be exactly arm64, found: $archs"; fi
    if ! vtool -show-build "$file" 2>/dev/null | grep -Eq 'platform IOS$'; then fail "$library.dylib is not built for iOS devices"; fi
  done
  if ! otool -L "$APP/Runtime/Hooks.dylib" 2>/dev/null | grep -Eq '@loader_path/Compat\.dylib \(.*weak\)'; then
    fail "Hooks.dylib does not load Compat.dylib, or cannot do without it"
  fi
fi

finish
