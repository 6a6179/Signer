# shellcheck shell=bash
# Sourced by the other scripts; the caller has already cd'd to the repo root and set -euo pipefail.
# Must stay bash 3.2 compatible (macOS /bin/bash).

# `git describe` fails on a repo without tags, which would kill a sourcing script under `set -e`.
if [ -z "${SIGNER_VERSION:-}" ]; then
  SIGNER_VERSION="$(git describe --tags --match 'v[0-9]*' --abbrev=0 2>/dev/null || true)"
  SIGNER_VERSION="${SIGNER_VERSION#v}"
  # A pre-release suffix (1.2.0-rc1) is not valid in CFBundleShortVersionString.
  SIGNER_VERSION="${SIGNER_VERSION%%-*}"
fi
: "${SIGNER_VERSION:=0.0.0}"

if [ -z "${SIGNER_BUILD:-}" ]; then
  SIGNER_BUILD="$(git rev-list --count HEAD 2>/dev/null || true)"
fi
: "${SIGNER_BUILD:=1}"

if [ -z "${SIGNER_SHA:-}" ]; then
  SIGNER_SHA="$(git rev-parse --short=12 HEAD 2>/dev/null || true)"
fi
: "${SIGNER_SHA:=unknown}"

export SIGNER_VERSION SIGNER_BUILD SIGNER_SHA

# Override-able so parallel experiments do not share derived data; the default is what CI and `make` use.
# shellcheck disable=SC2034  # both are read by the scripts that source this file
DD="${SIGNER_DD:-build/DerivedData}"
# shellcheck disable=SC2034
OUT=build/out

die() { echo "error: $*" >&2; exit 1; }
warn() { echo "warning: $*" >&2; }

require() {
  local t
  for t in "$@"; do
    command -v "$t" >/dev/null 2>&1 || die "missing tool: $t"
  done
}

# Xcode 27 is installed next to an older one, so xcode-select may still point at the older one. Take the newest
# Xcode 27 in /Applications unless DEVELOPER_DIR already says otherwise.
if [ -z "${DEVELOPER_DIR:-}" ]; then
  best=""
  best_version=""
  for app in /Applications/Xcode*.app; do
    [ -f "$app/Contents/Info.plist" ] || continue
    version="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$app/Contents/Info.plist" 2>/dev/null || true)"
    case "$version" in 27.*|27) ;; *) continue ;; esac
    if [ -z "$best" ] || [ "$(printf '%s\n%s\n' "$best_version" "$version" | sort -t. -k1,1n -k2,2n -k3,3n | tail -n 1)" = "$version" ]; then
      best="$app"
      best_version="$version"
    fi
  done
  if [ -n "$best" ]; then
    export DEVELOPER_DIR="$best/Contents/Developer"
  else
    warn "no Xcode 27 in /Applications, building with $(xcodebuild -version 2>/dev/null | sed -n 1p)"
  fi
  unset best best_version app version
fi

# xcodebuild with the noise cut down; pipefail keeps xcodebuild's exit status.
xcb() {
  if command -v xcbeautify >/dev/null 2>&1; then
    xcodebuild "$@" | xcbeautify --quiet
  else
    xcodebuild -quiet "$@"
  fi
}

# Print one key of an Info.plist (binary or XML) to stdout; fails if the key is absent.
plist_get() { /usr/libexec/PlistBuddy -c "Print :$2" "$1"; }
