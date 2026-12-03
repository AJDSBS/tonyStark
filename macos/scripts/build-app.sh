#!/bin/bash
# Builds "Tony Stark.app" into build/. With no environment set it signs ad hoc, as it always did.
#
# Signing (see docs/release.md for the full list and the one-time setup):
#   DEVELOPER_ID_APPLICATION   Developer ID Application identity. Turns on hardened runtime, a secure
#                              timestamp, entitlements and the stable designated requirement.
#   APPLE_TEAM_ID              Ten-character team id (optional when the identity name ends in (TEAMID)).
#   SIGN_IDENTITY              A local identity for stable development signing (no hardened runtime).
#   SIGNING_KEYCHAIN           Keychain that holds the identity (optional; CI uses a temporary one).
# Notarization, when a Developer ID build finds credentials (see scripts/notarize.sh):
#   NOTARY_KEYCHAIN_PROFILE, or APPLE_ID + APPLE_APP_PASSWORD + APPLE_TEAM_ID,
#   or APPLE_API_KEY_PATH + APPLE_API_KEY_ID + APPLE_API_ISSUER_ID.  SKIP_NOTARIZE=1 turns it off.
# Build settings:
#   APP_VERSION, BUILD_NUMBER  Marketing and build versions (defaults 0.1.0 and 1).
#   SU_FEED_URL, SU_PUBLIC_ED_KEY  Sparkle feed and public EdDSA key (defaults in scripts/release.conf).
#   RELEASE=1                  Refuse to build without a Developer ID identity and a real update key.
#   KEEP_SPARKLE_XPC=1         Keep Sparkle's XPC services (only a sandboxed app needs them).
#   SKIP_TRACKER_FETCH=1       Use the MediaPipe files already in vendor/; fail if they are absent.
#   ENT_DISABLE_LIBRARY_VALIDATION, ENT_ALLOW_JIT, ENT_ALLOW_UNSIGNED_EXECUTABLE_MEMORY =1
#                              Relax the hardened runtime. Off by default; docs/release.md says when to use them.
set -euo pipefail
cd "$(dirname "$0")/.."
# shellcheck source=lib/common.sh
. scripts/lib/common.sh

require_tool python3
require_tool swift "Install the Xcode Command Line Tools."
require_tool codesign "This script builds the macOS app and must run on a Mac."

detect_signing_mode
if [ "${RELEASE:-0}" = 1 ] && [ "$SIGN_MODE" != developer-id ]; then
  die "RELEASE=1 needs DEVELOPER_ID_APPLICATION. A release must be signed with a Developer ID identity."
fi
APP_VERSION="${APP_VERSION:-0.1.0}"
BUILD_NUMBER="${BUILD_NUMBER:-1}"
SU_FEED_URL="${SU_FEED_URL:-$DEFAULT_FEED_URL}"
SU_PUBLIC_ED_KEY="${SU_PUBLIC_ED_KEY:-$DEFAULT_PUBLIC_ED_KEY}"
BUILD_REVISION="$(git rev-parse --short=12 HEAD 2>/dev/null || true)"
export BUNDLE_ID APP_NAME EXECUTABLE_NAME APP_VERSION BUILD_NUMBER SU_FEED_URL SU_PUBLIC_ED_KEY BUILD_REVISION RELEASE

app_dir="$PWD/build/$APP_NAME.app"
mkdir -p build
plist_tool info build/Info.plist.check && rm -f build/Info.plist.check

if [ "${SKIP_TRACKER_FETCH:-0}" = 1 ]; then
  [ -f vendor/mediapipe/libmediapipe.dylib ] && [ -f vendor/mediapipe/hand_landmarker.task ] && [ -f vendor/mediapipe/face_landmarker.task ] || die "SKIP_TRACKER_FETCH=1 but the MediaPipe runtime or models are missing from vendor/mediapipe."
else
  log "Fetching the hand tracker"
  python3 scripts/fetch-tracker.py
fi
log "Building (swift build -c release)"
swift build -c release
bin_dir="$(swift build -c release --show-bin-path)"

rm -rf "$app_dir"
mkdir -p "$app_dir/Contents/MacOS" "$app_dir/Contents/Frameworks" "$app_dir/Contents/Resources/MediaPipe"
cp "$bin_dir/$EXECUTABLE_NAME" "$app_dir/Contents/MacOS/$EXECUTABLE_NAME"
cp vendor/mediapipe/libmediapipe.dylib "$app_dir/Contents/Frameworks/libmediapipe.dylib"
cp vendor/mediapipe/hand_landmarker.task "$app_dir/Contents/Resources/hand_landmarker.task"
cp vendor/mediapipe/face_landmarker.task "$app_dir/Contents/Resources/face_landmarker.task"
cp vendor/mediapipe/LICENSE vendor/mediapipe/NOTICE "$app_dir/Contents/Resources/MediaPipe/"
plist_tool info "$app_dir/Contents/Info.plist"
if command -v plutil >/dev/null 2>&1; then plutil -lint "$app_dir/Contents/Info.plist" >/dev/null; fi

# Sparkle.framework, from the binary artifact SwiftPM resolved. The executable looks for it in
# Contents/Frameworks, so that folder is added to its search path once.
sparkle_framework=""
for candidate in "$bin_dir/Sparkle.framework" \
  .build/artifacts/sparkle/Sparkle/Sparkle.xcframework/macos-arm64_x86_64/Sparkle.framework; do
  if [ -d "$candidate" ]; then sparkle_framework="$candidate"; break; fi
done
[ -n "$sparkle_framework" ] || die "Sparkle.framework was not found in the build products or .build/artifacts. Run 'swift package resolve' and check that the Sparkle package resolved."
log "Embedding Sparkle from $sparkle_framework"
if command -v ditto >/dev/null 2>&1; then
  ditto "$sparkle_framework" "$app_dir/Contents/Frameworks/Sparkle.framework"
else
  cp -a "$sparkle_framework" "$app_dir/Contents/Frameworks/Sparkle.framework"
fi
sparkle_b="$app_dir/Contents/Frameworks/Sparkle.framework/Versions/B"
[ -d "$sparkle_b" ] || die "Sparkle.framework has no Versions/B. This script expects Sparkle 2."
if [ "${KEEP_SPARKLE_XPC:-0}" != 1 ]; then
  # Sparkle's XPC services exist for sandboxed apps. This app is not sandboxed (Accessibility cannot be
  # used from a sandbox), so Sparkle runs its installer and downloader in process and the services are dead weight.
  rm -rf "$sparkle_b/XPCServices" "$app_dir/Contents/Frameworks/Sparkle.framework/XPCServices"
fi
if ! otool -l "$app_dir/Contents/MacOS/$EXECUTABLE_NAME" | grep -q '@executable_path/../Frameworks'; then
  install_name_tool -add_rpath @executable_path/../Frameworks "$app_dir/Contents/MacOS/$EXECUTABLE_NAME"
fi

# Signing runs from the inside out, because a signature covers what it contains.
codesign_flags=()
if [ "$SIGN_MODE" = developer-id ]; then codesign_flags+=(--options runtime --timestamp); fi
if [ -n "${SIGNING_KEYCHAIN:-}" ]; then codesign_flags+=(--keychain "$SIGNING_KEYCHAIN"); fi
sign() { codesign --force --sign "$SIGN_ID" ${codesign_flags[@]+"${codesign_flags[@]}"} "$@"; }

log "Signing nested code ($SIGN_MODE)"
sign "$app_dir/Contents/Frameworks/libmediapipe.dylib"
if [ -d "$sparkle_b/XPCServices" ]; then
  sign "$sparkle_b/XPCServices/Installer.xpc"
  sign --preserve-metadata=entitlements "$sparkle_b/XPCServices/Downloader.xpc"
fi
sign "$sparkle_b/Autoupdate"
sign "$sparkle_b/Updater.app"
sign "$app_dir/Contents/Frameworks/Sparkle.framework"

app_flags=()
case "$SIGN_MODE" in
  developer-id)
    plist_tool entitlements build/entitlements.plist
    app_flags+=(--entitlements build/entitlements.plist --requirements "=designated => $(expected_requirement)")
    ;;
  dev)
    app_flags+=(--requirements "=designated => $(expected_requirement)")
    ;;
  *)
    warn "Ad hoc signature: macOS ties permission grants to this exact build, so Camera, Microphone and Accessibility must be granted again after every rebuild. Set SIGN_IDENTITY or DEVELOPER_ID_APPLICATION for a stable signature."
    ;;
esac
log "Signing the app"
sign ${app_flags[@]+"${app_flags[@]}"} "$app_dir"

verify_args=("$app_dir" --mode "$SIGN_MODE")
if [ "$SIGN_MODE" = developer-id ]; then verify_args+=(--team-id "$TEAM_ID"); fi
if [ "${RELEASE:-0}" = 1 ]; then verify_args+=(--release); fi
bash scripts/verify-app.sh "${verify_args[@]}"

if [ "$SIGN_MODE" = developer-id ]; then
  if [ "${SKIP_NOTARIZE:-0}" = 1 ]; then
    warn "SKIP_NOTARIZE=1: the app is signed but not notarized, so Gatekeeper will block it on other Macs."
  elif bash scripts/notarize.sh --available; then
    bash scripts/notarize.sh "$app_dir"
    bash scripts/verify-app.sh "${verify_args[@]}" --require-notarized
  else
    warn "No notarization credentials found: the app is signed but not notarized, so Gatekeeper will block it on other Macs. See docs/release.md."
  fi
fi
printf 'Built: %s\n' "$app_dir"
