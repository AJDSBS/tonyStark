#!/bin/bash
# Builds a compressed disk image from the built app, signs it when there is an identity, and
# notarizes and staples it when a Developer ID build finds credentials.
#   make-dmg.sh [APP] [OUT.dmg]
# APP defaults to build/Tony Stark.app. OUT defaults to build/TonyStark-VERSION.dmg for a signed build and
# build/TonyStark-VERSION-adhoc-UNSIGNED.dmg for an ad hoc one, so an unsigned image cannot be mistaken for a release.
# Uses the same environment as build-app.sh.
set -euo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")/.."
# shellcheck source=lib/common.sh
. scripts/lib/common.sh

require_tool hdiutil "This script must run on a Mac."
require_tool codesign
detect_signing_mode
app="$PWD/build/$APP_NAME.app"
if [ -n "${1:-}" ]; then app="$(absolute_path "$1")"; fi
[ -d "$app" ] || die "$app does not exist. Run scripts/build-app.sh first."
version="$(plist_tool get "$app/Contents/Info.plist" CFBundleShortVersionString)"
if [ "$SIGN_MODE" = adhoc ]; then
  default_out="$PWD/build/TonyStark-$version-adhoc-UNSIGNED.dmg"
else
  default_out="$PWD/build/TonyStark-$version.dmg"
fi
out="$default_out"
if [ -n "${2:-}" ]; then out="$(absolute_path "$2")"; fi

stage="$(mktemp -d "${TMPDIR:-/tmp}/tonystark-dmg.XXXXXX")"
trap 'rm -rf "$stage"' EXIT
if command -v ditto >/dev/null 2>&1; then ditto "$app" "$stage/$(basename "$app")"; else cp -a "$app" "$stage/"; fi
ln -s /Applications "$stage/Applications"
mkdir -p "$(dirname "$out")"
rm -f "$out"
log "Creating $out"
if ! hdiutil create -volname "$APP_NAME" -srcfolder "$stage" -fs APFS -format ULFO -ov "$out" >/dev/null 2>&1; then
  warn "An APFS image could not be created; falling back to HFS+ with zlib."
  rm -f "$out"
  hdiutil create -volname "$APP_NAME" -srcfolder "$stage" -fs HFS+ -format UDZO -ov "$out" >/dev/null
fi
[ -f "$out" ] || die "hdiutil did not produce $out."

if [ "$SIGN_MODE" != adhoc ]; then
  dmg_flags=()
  if [ "$SIGN_MODE" = developer-id ]; then dmg_flags+=(--timestamp); fi
  if [ -n "${SIGNING_KEYCHAIN:-}" ]; then dmg_flags+=(--keychain "$SIGNING_KEYCHAIN"); fi
  log "Signing the disk image"
  codesign --force --sign "$SIGN_ID" ${dmg_flags[@]+"${dmg_flags[@]}"} "$out"
  codesign --verify --verbose=2 "$out"
else
  warn "Ad hoc build: the disk image is not signed. Use it for testing only."
fi
if [ "$SIGN_MODE" = developer-id ] && [ "${SKIP_NOTARIZE:-0}" != 1 ]; then
  if bash scripts/notarize.sh --available; then
    bash scripts/notarize.sh "$out"
  else
    warn "No notarization credentials found: the disk image is signed but not notarized."
  fi
fi
printf 'Disk image: %s\n' "$out"
