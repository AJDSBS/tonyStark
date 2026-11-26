#!/bin/bash
# Notarizes and staples an .app or a .dmg.
#   notarize.sh PATH         submit, wait, staple, validate; exits 1 if Apple rejects it
#   notarize.sh --available  exit 0 when credentials are configured, 1 when not (prints nothing)
# Credentials, first match wins:
#   NOTARY_KEYCHAIN_PROFILE                              a profile saved with 'notarytool store-credentials'
#   APPLE_API_KEY_PATH + APPLE_API_KEY_ID + APPLE_API_ISSUER_ID   an App Store Connect API key (.p8)
#   APPLE_ID + APPLE_APP_PASSWORD + APPLE_TEAM_ID        an app-specific password
# With NOTARIZE_REQUIRED=1 missing credentials are an error instead of a skip.
set -euo pipefail
caller_dir="$PWD"
cd "$(dirname "$0")/.."
# shellcheck source=lib/common.sh
. scripts/lib/common.sh

notary_auth=()
if [ -n "${NOTARY_KEYCHAIN_PROFILE:-}" ]; then
  notary_auth=(--keychain-profile "$NOTARY_KEYCHAIN_PROFILE")
elif [ -n "${APPLE_API_KEY_PATH:-}" ] && [ -n "${APPLE_API_KEY_ID:-}" ] && [ -n "${APPLE_API_ISSUER_ID:-}" ]; then
  notary_auth=(--key "$APPLE_API_KEY_PATH" --key-id "$APPLE_API_KEY_ID" --issuer "$APPLE_API_ISSUER_ID")
elif [ -n "${APPLE_ID:-}" ] && [ -n "${APPLE_APP_PASSWORD:-}" ] && [ -n "${APPLE_TEAM_ID:-}" ]; then
  notary_auth=(--apple-id "$APPLE_ID" --password "$APPLE_APP_PASSWORD" --team-id "$APPLE_TEAM_ID")
fi

if [ "${1:-}" = "--available" ]; then
  [ "${#notary_auth[@]}" -gt 0 ]
  exit $?
fi
target="${1:-}"
[ -n "$target" ] || die "usage: notarize.sh PATH.app|PATH.dmg | --available"
target="$(absolute_path "$target")"
if [ "${#notary_auth[@]}" -eq 0 ]; then
  [ "${NOTARIZE_REQUIRED:-0}" = 1 ] && die "No notarization credentials are set. See docs/release.md."
  warn "No notarization credentials are set; skipping notarization of $target."
  exit 0
fi
[ -e "$target" ] || die "$target does not exist."
require_tool xcrun "Install the Xcode Command Line Tools."

set +x
work="$(mktemp -d "${TMPDIR:-/tmp}/notarize.XXXXXX")"
trap 'rm -rf "$work"' EXIT
case "$target" in
  *.app)
    submission="$work/$(basename "$target" .app).zip"
    require_tool ditto
    ditto -c -k --keepParent "$target" "$submission"
    ;;
  *.dmg) submission="$target" ;;
  *) die "Only an .app or a .dmg can be notarized." ;;
esac

log "Submitting $(basename "$target") to Apple's notary service (this waits for the verdict)"
if ! xcrun notarytool submit "$submission" --wait --output-format json "${notary_auth[@]}" >"$work/result.json" 2>"$work/stderr.txt"; then
  sed 's/^/notarytool: /' "$work/stderr.txt" >&2 || true
  cat "$work/result.json" >&2 || true
  die "notarytool could not complete the submission."
fi
status="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("status",""))' "$work/result.json")"
submission_id="$(python3 -I -c 'import json,sys; print(json.load(open(sys.argv[1])).get("id",""))' "$work/result.json")"
if [ "$status" != "Accepted" ]; then
  warn "Apple's verdict: ${status:-unknown} (submission ${submission_id:-unknown})"
  if [ -n "$submission_id" ]; then xcrun notarytool log "$submission_id" "${notary_auth[@]}" >&2 || true; fi
  die "Notarization was not accepted."
fi
log "Accepted (submission $submission_id); stapling"
xcrun stapler staple "$target"
xcrun stapler validate "$target"
