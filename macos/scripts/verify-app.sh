#!/bin/bash
# Checks a built app (or disk image) and exits 1 when anything required is wrong.
#   verify-app.sh APP [--mode auto|developer-id|dev|adhoc] [--team-id ID] [--release] [--require-notarized]
#   verify-app.sh --dmg FILE.dmg [--require-notarized]
# What it checks: bundle id (frozen), Info.plist usage strings and update keys, the code signature of the
# app and of every nested framework and library, the signing mode, the hardened runtime flag and timestamp
# for Developer ID builds, the designated requirement that keeps permission grants across updates, the
# entitlements, and (when asked, or when a ticket is present) notarization and Gatekeeper's verdict.
set -uo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")/.." || exit 1
# shellcheck source=lib/common.sh
. scripts/lib/common.sh

app=""; dmg=""; mode="auto"; team_id=""; release=0; require_notarized=0
while [ $# -gt 0 ]; do
  case "$1" in
    --dmg) dmg="$(absolute_path "${2:-}")"; shift 2 ;;
    --mode) mode="${2:-}"; shift 2 ;;
    --team-id) team_id="${2:-}"; shift 2 ;;
    --release) release=1; shift ;;
    --require-notarized) require_notarized=1; shift ;;
    -h|--help) sed -n '2,9p' "$0"; exit 0 ;;
    -*) die "Unknown option $1" ;;
    *) app="$(absolute_path "$1")"; shift ;;
  esac
done
[ -n "$app" ] || [ -n "$dmg" ] || die "usage: verify-app.sh APP | --dmg FILE.dmg"
require_tool codesign "This script must run on a Mac."

failures=0; warnings=0
pass() { printf '  PASS  %s\n' "$*"; }
fail() { printf '  FAIL  %s\n' "$*"; failures=$((failures + 1)); }
note() { printf '  WARN  %s\n' "$*"; warnings=$((warnings + 1)); }

check_dmg() {
  printf 'Disk image %s\n' "$1"
  [ -f "$1" ] || { fail "the file does not exist"; return; }
  if codesign --verify --verbose=2 "$1" >/dev/null 2>&1; then pass "the disk image signature is valid"
  else fail "the disk image is not signed (expected for an ad hoc build, not for a release)"; fi
  if command -v xcrun >/dev/null 2>&1 && xcrun stapler validate "$1" >/dev/null 2>&1; then pass "a notarization ticket is stapled"
  elif [ "$require_notarized" = 1 ]; then fail "no notarization ticket is stapled to the disk image"
  else note "no notarization ticket is stapled"; fi
  if [ "$require_notarized" = 1 ]; then
    if spctl --assess --type open --context context:primary-signature --verbose=2 "$1" >/dev/null 2>&1; then pass "Gatekeeper accepts the disk image"
    else fail "Gatekeeper rejects the disk image"; fi
  fi
}

check_app() {
  local normalized bundle="$1" plist="$1/Contents/Info.plist" exe info_id key requirement expected expected_text team entitlements signature
  printf 'App %s\n' "$bundle"
  [ -d "$bundle" ] || { fail "the app does not exist"; return; }
  [ -f "$plist" ] || { fail "Info.plist is missing"; return; }

  info_id="$(plist_tool get "$plist" CFBundleIdentifier)"
  if [ "$info_id" = "$BUNDLE_ID" ]; then pass "bundle id is the frozen $BUNDLE_ID"; else fail "bundle id is '$info_id', expected the frozen $BUNDLE_ID"; fi
  exe="$(plist_tool get "$plist" CFBundleExecutable)"
  if [ -x "$bundle/Contents/MacOS/$exe" ]; then pass "executable $exe is present"; else fail "executable $exe is missing or not executable"; fi
  for key in NSCameraUsageDescription NSMicrophoneUsageDescription NSSpeechRecognitionUsageDescription; do
    if [ -n "$(plist_tool get "$plist" "$key")" ]; then pass "$key is set"; else fail "$key is missing"; fi
  done
  if [ -d "$bundle/Contents/Frameworks/Sparkle.framework" ]; then
    pass "Sparkle.framework is embedded"
    if [ -d "$bundle/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices" ]; then note "Sparkle's XPC services are present; a non-sandboxed app does not need them"; fi
    local feed ed_key
    feed="$(plist_tool get "$plist" SUFeedURL)"; ed_key="$(plist_tool get "$plist" SUPublicEDKey)"
    case "$feed" in https://*) pass "SUFeedURL is https" ;; *) fail "SUFeedURL is missing or not https" ;; esac
    if [ -z "$ed_key" ]; then
      if [ "$release" = 1 ]; then fail "SUPublicEDKey is missing; a release must carry the update signing key"
      else note "SUPublicEDKey is not set: this build will not offer updates"; fi
    elif plist_tool check-key "$ed_key" 2>/dev/null; then pass "SUPublicEDKey is a valid Ed25519 public key"
    else fail "SUPublicEDKey is not a valid Ed25519 public key"; fi
  else
    fail "Sparkle.framework is not embedded"
  fi

  if codesign --verify --deep --strict --verbose=2 "$bundle" >/dev/null 2>&1; then pass "codesign --verify --deep --strict succeeds"
  else fail "codesign --verify --deep --strict fails"; codesign --verify --deep --strict --verbose=2 "$bundle" 2>&1 | sed 's/^/        /'; fi

  signature="$(codesign -dvvv "$bundle" 2>&1)"
  team="$(printf '%s\n' "$signature" | sed -n 's/^TeamIdentifier=//p' | head -n 1)"
  if [ "$mode" = auto ]; then
    if printf '%s\n' "$signature" | grep -q '^Signature=adhoc'; then mode=adhoc
    elif printf '%s\n' "$signature" | grep -q '^Authority=Developer ID Application'; then mode=developer-id
    else mode=dev; fi
    pass "signing mode detected: $mode"
  fi
  if [ "$(printf '%s\n' "$signature" | sed -n 's/^Identifier=//p' | head -n 1)" = "$BUNDLE_ID" ]; then pass "the code signature identifier is $BUNDLE_ID"
  else fail "the code signature identifier is not $BUNDLE_ID"; fi

  requirement="$(read_requirement "$bundle")"
  case "$mode" in
    developer-id)
      [ -n "$team_id" ] || team_id="$team"
      if printf '%s\n' "$signature" | grep -q 'flags=.*(.*runtime'; then pass "the hardened runtime flag is set"; else fail "the hardened runtime flag is not set"; fi
      if printf '%s\n' "$signature" | grep -q '^Timestamp='; then pass "a secure timestamp is present"; else fail "no secure timestamp"; fi
      if [ -n "$team_id" ] && [ "$team" = "$team_id" ]; then pass "TeamIdentifier is $team"; else fail "TeamIdentifier '$team' does not match '$team_id'"; fi
      expected_text="$(SIGN_MODE=developer-id TEAM_ID="$team_id" expected_requirement)"
      expected="$(printf '%s' "$expected_text" | normalize_requirement)"
      ;;
    dev)
      expected="$(printf 'identifier "%s" and certificate leaf = H"' "$BUNDLE_ID" | normalize_requirement)"
      normalized="$(printf '%s' "$requirement" | normalize_requirement)"
      requirement_ok=0
      if [ "${#normalized}" -gt 40 ] && [ "${normalized%"${normalized: -40}"}" = "$expected" ] && printf '%s' "${normalized: -40}" | grep -Eq '^[0-9a-f]{40}$'; then
        requirement_ok=1
      fi
      ;;
    adhoc)
      if printf '%s' "$requirement" | grep -q 'cdhash'; then
        pass "ad hoc signature: the requirement names this exact build, so Camera, Microphone and Accessibility grants will not survive a rebuild or an update"
      else fail "an ad hoc build should carry a cdhash requirement, found: $requirement"; fi
      ;;
    *) fail "unknown mode $mode"; return ;;
  esac
  if [ "$mode" = developer-id ]; then
    if [ "$(printf '%s' "$requirement" | normalize_requirement)" = "$expected" ]; then pass "designated requirement is the stable one: $requirement"
    else fail "designated requirement is '$requirement', expected '$(expected_requirement 2>/dev/null)'. Permission grants would not survive an update."; fi
  elif [ "$mode" = dev ]; then
    if [ "${requirement_ok:-0}" = 1 ]; then pass "designated requirement is bundle id + certificate: $requirement"
    else fail "designated requirement is '$requirement', expected the bundle id and a certificate hash"; fi
  fi

  entitlements="$(codesign -d --entitlements :- "$bundle" 2>/dev/null)"
  if [ "$mode" = developer-id ]; then
    for key in com.apple.security.device.camera com.apple.security.device.audio-input; do
      if printf '%s' "$entitlements" | plist_tool has-true - "$key"; then pass "entitlement $key"; else fail "entitlement $key is missing"; fi
    done
    for key in com.apple.security.get-task-allow com.apple.security.cs.disable-library-validation com.apple.security.cs.allow-jit com.apple.security.cs.allow-unsigned-executable-memory; do
      if printf '%s' "$entitlements" | plist_tool has-true - "$key"; then
        if [ "$key" = com.apple.security.get-task-allow ]; then fail "get-task-allow is set; notarization rejects it"
        else note "relaxed hardened runtime: $key"; fi
      fi
    done
  fi

  local nested bad=0 count=0
  while IFS= read -r nested; do
    [ -n "$nested" ] || continue
    count=$((count + 1))
    if ! codesign --verify --strict "$nested" >/dev/null 2>&1; then fail "nested code is not validly signed: ${nested#"$bundle"/}"; bad=1; continue; fi
    if [ "$mode" = developer-id ]; then
      local details; details="$(codesign -dvvv "$nested" 2>&1)"
      printf '%s\n' "$details" | grep -q "^TeamIdentifier=$team_id\$" || { fail "nested code has another team: ${nested#"$bundle"/}"; bad=1; }
      printf '%s\n' "$details" | grep -q 'flags=.*(.*runtime' || { fail "nested code lacks the hardened runtime: ${nested#"$bundle"/}"; bad=1; }
      printf '%s\n' "$details" | grep -q '^Timestamp=' || { fail "nested code lacks a secure timestamp: ${nested#"$bundle"/}"; bad=1; }
    fi
  done < <(find "$bundle/Contents/Frameworks" \( -name '*.dylib' -o -name '*.framework' -o -name '*.xpc' -o -name '*.app' -o -name Autoupdate \) -not -type l 2>/dev/null | sort)
  if [ "$count" -eq 0 ]; then fail "no nested code was found in Contents/Frameworks"
  elif [ "$bad" -eq 0 ]; then pass "all $count nested libraries and helpers are validly signed"; fi
  if [ ! -f "$bundle/Contents/Frameworks/libmediapipe.dylib" ]; then fail "libmediapipe.dylib is missing"; fi
  if [ -s "$bundle/Contents/Resources/hand_landmarker.task" ]; then pass "the hand model is bundled"; else fail "Resources/hand_landmarker.task is missing or empty"; fi
  if [ -e "$bundle/Contents/Resources/face_landmarker.task" ]; then
    if [ -s "$bundle/Contents/Resources/face_landmarker.task" ]; then pass "the face model is bundled"; else fail "Resources/face_landmarker.task is empty"; fi
  else
    note "the face model is not bundled (Phase 4 builds include it)"
  fi

  if command -v xcrun >/dev/null 2>&1 && xcrun stapler validate "$bundle" >/dev/null 2>&1; then
    pass "a notarization ticket is stapled"
    require_notarized=1
  elif [ "$require_notarized" = 1 ]; then fail "no notarization ticket is stapled to the app"
  elif [ "$mode" = developer-id ]; then note "not notarized yet"; fi
  if [ "$require_notarized" = 1 ]; then
    if spctl --assess --type execute --verbose=2 "$bundle" >/dev/null 2>&1; then pass "Gatekeeper accepts the app"
    else fail "Gatekeeper rejects the app"; fi
  fi
}

if [ -n "$app" ]; then check_app "$app"; fi
if [ -n "$dmg" ]; then check_dmg "$dmg"; fi
printf '\n%d failure(s), %d warning(s)\n' "$failures" "$warnings"
[ "$failures" -eq 0 ]
