#!/bin/bash
# Exercises the packaging scripts on any host by putting stand-ins for codesign, notarytool, hdiutil and the
# rest ahead of PATH. It checks control flow and arguments: what is signed, in which order, with which
# flags, when notarization happens and that secrets stay out of the output. It cannot check what Apple's
# tools would say; the macOS CI job and the live test do that.
set -uo pipefail
export PYTHONDONTWRITEBYTECODE=1
here="$(cd "$(dirname "$0")" && pwd)"
real_scripts="$(cd "$here/.." && pwd)"
failures=0; checks=0
ok() { checks=$((checks + 1)); }
bad() { checks=$((checks + 1)); failures=$((failures + 1)); printf 'FAIL: %s\n' "$*"; }
assert() { if "$@"; then ok; else bad "$*"; fi; }
contains() { grep -Fq -- "$2" <<<"$1"; }
has() { if contains "$1" "$2"; then ok; else bad "expected to find: $2"; fi; }
lacks() { if contains "$1" "$2"; then bad "did not expect: $2"; else ok; fi; }
status_is() { if [ "$STATUS" -eq "$1" ]; then ok; else bad "exit status $STATUS, expected $1. Output:"; printf '%s\n' "$OUTPUT" | sed 's/^/    | /'; fi; }
status_not() { if [ "$STATUS" -ne "$1" ]; then ok; else bad "exit status was $1 but should differ. Output:"; printf '%s\n' "$OUTPUT" | sed 's/^/    | /'; fi; }
force_log() { grep '^codesign --force' "$SHIM_LOG"; }
log_has() { has "$(cat "$SHIM_LOG")" "$1"; }
log_lacks() { lacks "$(cat "$SHIM_LOG")" "$1"; }

sandbox() {
  SANDBOX="$(mktemp -d "${TMPDIR:-/tmp}/packaging-test.XXXXXX")"
  mkdir -p "$SANDBOX/macos" "$SANDBOX/state"
  cp -R "$real_scripts" "$SANDBOX/macos/scripts"
  rm -rf "$SANDBOX/macos/scripts/tests"
  printf 'print("tracker assets ready")\n' > "$SANDBOX/macos/scripts/fetch-tracker.py"
  mkdir -p "$SANDBOX/macos/vendor/mediapipe"
  for f in libmediapipe.dylib hand_landmarker.task face_landmarker.task LICENSE NOTICE; do echo x > "$SANDBOX/macos/vendor/mediapipe/$f"; done
  bin="$SANDBOX/bin"
  mkdir -p "$bin/Sparkle.framework/Versions/B/XPCServices/Installer.xpc" "$bin/Sparkle.framework/Versions/B/XPCServices/Downloader.xpc" "$bin/Sparkle.framework/Versions/B/Updater.app"
  echo bin > "$bin/TonyStark"; chmod +x "$bin/TonyStark"
  echo bin > "$bin/Sparkle.framework/Versions/B/Autoupdate"; echo bin > "$bin/Sparkle.framework/Versions/B/Sparkle"
  ln -s B "$bin/Sparkle.framework/Versions/Current"
  ln -s Versions/B/XPCServices "$bin/Sparkle.framework/XPCServices"
  mkdir -p "$SANDBOX/shims" && cp "$here"/shims/* "$SANDBOX/shims/"
  export SHIM_LOG="$SANDBOX/shim.log" SHIM_STATE="$SANDBOX/state" SHIM_BIN_DIR="$bin"
  : > "$SHIM_LOG"
  APP="$SANDBOX/macos/build/Tony Stark.app"
  PATH="$SANDBOX/shims:$ORIGINAL_PATH"
  export PATH
  unset DEVELOPER_ID_APPLICATION SIGN_IDENTITY APPLE_TEAM_ID NOTARY_KEYCHAIN_PROFILE APPLE_ID APPLE_APP_PASSWORD APPLE_API_KEY_PATH APPLE_API_KEY_ID APPLE_API_ISSUER_ID
  unset SKIP_NOTARIZE RELEASE NOTARIZE_REQUIRED SU_PUBLIC_ED_KEY SU_FEED_URL SHIM_DR_OVERRIDE SHIM_NOTARY_STATUS SHIM_NOTARY_FAIL SHIM_BREAK_VERIFY SHIM_SPCTL_FAIL SHIM_HDIUTIL_FAIL_APFS SHIM_IDENTIFIER
}
ORIGINAL_PATH="$PATH"
cleanup() { rm -rf "${SANDBOX:-/nonexistent}"; }
run() { OUTPUT="$("$@" 2>&1)"; STATUS=$?; }
build() { run bash "$SANDBOX/macos/scripts/build-app.sh"; }
good_key="$(python3 -c 'import base64;print(base64.b64encode(bytes(range(1,33))).decode())')"
dr_dev_id='identifier "tech.studyd.tonystark.gestures" and anchor apple generic and certificate leaf[subject.OU] = "ABCDE12345"'

echo "ad hoc build behaves as it always did"
sandbox
build
status_is 0
has "$OUTPUT" "Ad hoc signature"
has "$OUTPUT" "will not survive"
log_has "codesign --force --sign - $APP/Contents/Frameworks/libmediapipe.dylib"
log_has "codesign --force --sign - $APP"
lacks "$(force_log)" "--options runtime"
lacks "$(force_log)" "--entitlements"
log_lacks "notarytool"
assert test ! -e "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/XPCServices"
assert test -f "$APP/Contents/Frameworks/Sparkle.framework/Versions/B/Autoupdate"
assert test -L "$APP/Contents/Frameworks/Sparkle.framework/Versions/Current"
log_has "install_name_tool -add_rpath @executable_path/../Frameworks"
info="$(python3 -I "$SANDBOX/macos/scripts/plist-tool.py" get "$APP/Contents/Info.plist" CFBundleIdentifier)"
assert test "$info" = "tech.studyd.tonystark.gestures"
assert python3 -I "$SANDBOX/macos/scripts/plist-tool.py" get "$APP/Contents/Info.plist" NSMicrophoneUsageDescription >/dev/null
assert python3 -I "$SANDBOX/macos/scripts/plist-tool.py" get "$APP/Contents/Info.plist" NSSpeechRecognitionUsageDescription >/dev/null
assert python3 -I "$SANDBOX/macos/scripts/plist-tool.py" get "$APP/Contents/Info.plist" SUFeedURL >/dev/null
run python3 -I "$SANDBOX/macos/scripts/plist-tool.py" get "$APP/Contents/Info.plist" SUPublicEDKey
status_not 0
cleanup

echo "a dev identity gets a requirement built from its certificate, without hardened runtime"
sandbox
SIGN_IDENTITY="Tony Dev" build
status_is 0
log_has 'identifier "tech.studyd.tonystark.gestures" and certificate leaf = H"00112233445566778899AABBCCDDEEFF00112233"'
log_has "codesign --force --sign Tony Dev"
lacks "$(force_log)" "--options runtime"
has "$OUTPUT" "designated requirement is bundle id + certificate"
cleanup
sandbox
SIGN_IDENTITY="Tony Dev" SHIM_DR_OVERRIDE='cdhash H"0123456789abcdef0123456789abcdef01234567"' build
status_not 0
has "$OUTPUT" "expected the bundle id and a certificate hash"
cleanup

echo "a Developer ID build signs inside out with hardened runtime and the stable requirement, then notarizes"
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)"
export APPLE_API_KEY_PATH="$SANDBOX/AuthKey.p8" APPLE_API_KEY_ID=KEY123 APPLE_API_ISSUER_ID=issuer-uuid
export APPLE_APP_PASSWORD="s3cret-pass-word-9f"
build
status_is 0
assert test "$(grep -c '^codesign --force' "$SHIM_LOG")" -eq 5
order="$(grep '^codesign --force' "$SHIM_LOG" | sed -E 's/.*(libmediapipe\.dylib|Autoupdate|Updater\.app|Sparkle\.framework|Tony Stark\.app)$/\1/' | tr '\n' ' ')"
assert test "$order" = "libmediapipe.dylib Autoupdate Updater.app Sparkle.framework Tony Stark.app "
while IFS= read -r entry; do
  has "$entry" "--options runtime --timestamp"
done < <(force_log)
app_call="$(grep '^codesign --force' "$SHIM_LOG" | tail -n 1)"
has "$app_call" "--entitlements build/entitlements.plist"
has "$app_call" "--requirements =designated => $dr_dev_id"
ents="$(cat "$SANDBOX/macos/build/entitlements.plist")"
has "$ents" "com.apple.security.device.camera"
has "$ents" "com.apple.security.device.audio-input"
lacks "$ents" "allow-jit"
lacks "$ents" "disable-library-validation"
lacks "$ents" "get-task-allow"
log_has "notarytool submit"
log_has "--key $SANDBOX/AuthKey.p8 --key-id KEY123 --issuer issuer-uuid"
log_has "stapler staple $APP"
log_has "stapler validate $APP"
lacks "$OUTPUT" "s3cret-pass-word-9f"
has "$OUTPUT" "Gatekeeper accepts the app"
cleanup

echo "notarization is skipped cleanly without credentials, and refused when required"
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)"
build
status_is 0
has "$OUTPUT" "not notarized"
log_lacks "notarytool"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)"
run env NOTARIZE_REQUIRED=1 bash "$SANDBOX/macos/scripts/notarize.sh" "$SANDBOX/state"
status_not 0
has "$OUTPUT" "No notarization credentials"
cleanup

echo "a rejected submission fails the build and is never stapled"
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)"
export NOTARY_KEYCHAIN_PROFILE=tonystark SHIM_NOTARY_STATUS=Invalid
build
status_not 0
has "$OUTPUT" "Notarization was not accepted"
has "$OUTPUT" "test issue"
log_has "--keychain-profile tonystark"
log_lacks "stapler staple"
cleanup

echo "the build fails when the designated requirement is not the stable one"
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" SKIP_NOTARIZE=1
export SHIM_DR_OVERRIDE='identifier "tech.studyd.tonystark.gestures" and anchor apple generic and certificate leaf[subject.OU] = "ZZZZZZ9999"'
build
status_not 0
has "$OUTPUT" "Permission grants would not survive an update"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" SKIP_NOTARIZE=1 SHIM_IDENTIFIER=com.example.other
build
status_not 0
has "$OUTPUT" "the code signature identifier is not tech.studyd.tonystark.gestures"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: No Team Id"
build
status_not 0
has "$OUTPUT" "APPLE_TEAM_ID"
cleanup

echo "release mode refuses to ship without a Developer ID or an update key"
sandbox
RELEASE=1 build
status_not 0
has "$OUTPUT" "RELEASE=1 needs DEVELOPER_ID_APPLICATION"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" SKIP_NOTARIZE=1
RELEASE=1 build
status_not 0
has "$OUTPUT" "SU_PUBLIC_ED_KEY"
log_lacks "codesign --force"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" SKIP_NOTARIZE=1
RELEASE=1 SU_PUBLIC_ED_KEY="$good_key" build
status_is 0
has "$OUTPUT" "SUPublicEDKey is a valid Ed25519 public key"
cleanup
sandbox
SU_PUBLIC_ED_KEY="not-a-key" build
status_not 0
has "$OUTPUT" "SU_PUBLIC_ED_KEY"
cleanup

echo "Hardened runtime relaxations are off unless asked for"
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" SKIP_NOTARIZE=1
ENT_DISABLE_LIBRARY_VALIDATION=1 build
status_is 0
has "$(cat "$SANDBOX/macos/build/entitlements.plist")" "disable-library-validation"
has "$OUTPUT" "relaxed hardened runtime: com.apple.security.cs.disable-library-validation"
cleanup

echo "verify-app catches what is wrong with a built app"
sandbox
build
status_is 0
python3 - "$APP/Contents/Info.plist" <<'PY'
import plistlib, sys
p = plistlib.load(open(sys.argv[1], "rb"))
del p["NSMicrophoneUsageDescription"]
p["CFBundleIdentifier"] = "com.example.changed"
plistlib.dump(p, open(sys.argv[1], "wb"))
PY
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_not 0
has "$OUTPUT" "FAIL  NSMicrophoneUsageDescription is missing"
has "$OUTPUT" "FAIL  bundle id is 'com.example.changed'"
cleanup
sandbox
build
SHIM_BREAK_VERIFY=1 run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_not 0
has "$OUTPUT" "FAIL  codesign --verify --deep --strict fails"
cleanup
sandbox
build
rm "$APP/Contents/Frameworks/libmediapipe.dylib"
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_not 0
has "$OUTPUT" "libmediapipe.dylib is missing"
cleanup

echo "the face model is an optional resource, the hand model a required one"
sandbox
build
rm -f "$APP/Contents/Resources/face_landmarker.task"
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_is 0
has "$OUTPUT" "WARN  the face model is not bundled"
has "$OUTPUT" "PASS  the hand model is bundled"
echo model > "$APP/Contents/Resources/face_landmarker.task"
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_is 0
has "$OUTPUT" "PASS  the face model is bundled"
: > "$APP/Contents/Resources/face_landmarker.task"
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_not 0
has "$OUTPUT" "FAIL  Resources/face_landmarker.task is empty"
rm "$APP/Contents/Resources/face_landmarker.task" "$APP/Contents/Resources/hand_landmarker.task"
run bash "$SANDBOX/macos/scripts/verify-app.sh" "$APP" --mode adhoc
status_not 0
has "$OUTPUT" "FAIL  Resources/hand_landmarker.task is missing or empty"
cleanup

echo "disk image: ad hoc is labelled unsigned; Developer ID is signed, notarized and stapled"
sandbox
build
run bash "$SANDBOX/macos/scripts/make-dmg.sh"
status_is 0
assert test -f "$SANDBOX/macos/build/TonyStark-0.1.0-adhoc-UNSIGNED.dmg"
log_has "hdiutil create -volname Tony Stark"
has "$OUTPUT" "not signed"
cleanup
sandbox
export DEVELOPER_ID_APPLICATION="Developer ID Application: Test Team (ABCDE12345)" NOTARY_KEYCHAIN_PROFILE=tonystark
build
run bash "$SANDBOX/macos/scripts/make-dmg.sh"
status_is 0
dmg="$SANDBOX/macos/build/TonyStark-0.1.0.dmg"
assert test -f "$dmg"
log_has "codesign --force --sign Developer ID Application: Test Team (ABCDE12345) --options runtime --timestamp $APP"
log_has "codesign --force --sign Developer ID Application: Test Team (ABCDE12345) --timestamp $dmg"
log_has "notarytool submit $dmg"
log_has "stapler staple $dmg"
run bash "$SANDBOX/macos/scripts/verify-app.sh" --dmg "$dmg" --require-notarized
status_is 0
cleanup
sandbox
SHIM_HDIUTIL_FAIL_APFS=1 build
SHIM_HDIUTIL_FAIL_APFS=1 run bash "$SANDBOX/macos/scripts/make-dmg.sh"
status_is 0
has "$OUTPUT" "falling back to HFS+"
log_has "-fs HFS+ -format UDZO"
cleanup
sandbox
run bash "$SANDBOX/macos/scripts/make-dmg.sh" "$SANDBOX/nope.app"
status_not 0
has "$OUTPUT" "does not exist"
cleanup

echo "a missing Apple tool is reported by name"
sandbox
rm "$SANDBOX/shims/codesign"
build
status_not 0
has "$OUTPUT" "codesign was not found"
cleanup

echo "appcast generation passes the key on standard input only and validates the result"
sandbox
printf 'fake dmg bytes' > "$SANDBOX/TonyStark-1.2.0.dmg"
printf '## 1.2.0\n- Faster <script>alert(1)</script> cursor\n' > "$SANDBOX/notes.md"
mkdir -p "$SANDBOX/sparkle-bin" && cp "$SANDBOX/shims/generate_appcast" "$SANDBOX/sparkle-bin/"
common=(--dmg "$SANDBOX/TonyStark-1.2.0.dmg" --url-prefix https://downloads.example.com/v1.2.0/ --notes "$SANDBOX/notes.md" --out "$SANDBOX/out")
SPARKLE_BIN="$SANDBOX/sparkle-bin" SPARKLE_PRIVATE_KEY="PRIVATE-KEY-MATERIAL-123" run bash "$SANDBOX/macos/scripts/make-appcast.sh" "${common[@]}"
status_is 0
has "$OUTPUT" "appcast: ok"
lacks "$OUTPUT" "PRIVATE-KEY-MATERIAL-123"
log_lacks "PRIVATE-KEY-MATERIAL-123"
log_has "--ed-key-file -"
log_has "--download-url-prefix https://downloads.example.com/v1.2.0/"
log_lacks "--channel"
assert test -f "$SANDBOX/out/appcast.xml"
html="$(cat "$SANDBOX/out/work/TonyStark-1.2.0.html")"
has "$html" "&lt;script&gt;"
lacks "$html" "<script>"
SPARKLE_BIN="$SANDBOX/sparkle-bin" SPARKLE_PRIVATE_KEY="PRIVATE-KEY-MATERIAL-123" run bash "$SANDBOX/macos/scripts/make-appcast.sh" "${common[@]}" --channel beta
status_is 0
log_has "--channel beta"
SPARKLE_BIN="$SANDBOX/sparkle-bin" run bash "$SANDBOX/macos/scripts/make-appcast.sh" "${common[@]}"
status_not 0
has "$OUTPUT" "No signing key"
SPARKLE_BIN="$SANDBOX/sparkle-bin" SPARKLE_PRIVATE_KEY=k run bash "$SANDBOX/macos/scripts/make-appcast.sh" --dmg "$SANDBOX/TonyStark-1.2.0.dmg" --url-prefix http://insecure.example.com/ --out "$SANDBOX/out"
status_not 0
has "$OUTPUT" "https URL ending in a slash"
SPARKLE_BIN="$SANDBOX/sparkle-bin" run bash "$SANDBOX/macos/scripts/make-appcast.sh" "${common[@]}" --dry-run
status_is 0
has "$OUTPUT" "Dry run"
SPARKLE_BIN="$SANDBOX/nowhere" SPARKLE_PRIVATE_KEY=k run bash "$SANDBOX/macos/scripts/make-appcast.sh" "${common[@]}"
status_not 0
has "$OUTPUT" "generate_appcast was not found"
cleanup

echo "live test script"
sandbox
printf 'p\nf\nthe ring jumped\np\n' > "$SANDBOX/answers"
run bash "$SANDBOX/macos/scripts/live-test.sh" --dry-run --section point --report-dir "$SANDBOX/lt" < "$SANDBOX/answers"
status_not 0
has "$OUTPUT" "1 failed"
has "$OUTPUT" "2 passed"
report="$(cat "$SANDBOX"/lt/live-test-*.md)"
has "$report" "**FAIL** point.still"
has "$report" "the ring jumped"
has "$report" "**PASS** point.arm"
has "$report" "SKIP point.latency"
run bash "$SANDBOX/macos/scripts/live-test.sh" --dry-run --core --report-dir "$SANDBOX/lt2" < /dev/null
status_is 0
has "$OUTPUT" "0 failed"
printf 'p\ns\n' > "$SANDBOX/answers2"
run bash "$SANDBOX/macos/scripts/live-test.sh" --dry-run --section voice --report-dir "$SANDBOX/lt3" < "$SANDBOX/answers2"
status_is 0
has "$OUTPUT" "0 passed, 0 failed"
report3="$(cat "$SANDBOX"/lt3/live-test-*.md)"
has "$report3" "SKIP voice.wired"
has "$report3" "the rest of this section was skipped"
lacks "$report3" "voice.mic"
printf 'p\np\np\n' > "$SANDBOX/answers4"
run bash "$SANDBOX/macos/scripts/live-test.sh" --dry-run --section spatial --report-dir "$SANDBOX/lt4" < "$SANDBOX/answers4"
has "$(cat "$SANDBOX"/lt4/live-test-*.md)" "gate spatial.wired: continued"
has "$(cat "$SANDBOX"/lt4/live-test-*.md)" "spatial.calibrate"
run bash "$SANDBOX/macos/scripts/live-test.sh" --list
status_is 0
has "$OUTPUT" "voice"
has "$OUTPUT" "for --core"
run bash "$SANDBOX/macos/scripts/live-test.sh"
status_not 0
cleanup

echo "live test: pausing and resuming"
ltr() { run env LIVE_TEST_NOW="${NOW:-}" LIVE_TEST_APP_IDENTITY="${IDENT:-}" LIVE_TEST_TIMING_LOG="${TLOG:-}" bash "$SANDBOX/macos/scripts/live-test.sh" --dry-run --report-dir "$LT" "$@"; }
ps() { local n; for ((n = 0; n < $1; n++)); do printf 'p\n'; done; }
reports() { cat "$LT"/live-test-*.md; }
pyj() { python3 -I -c 'import json, sys; print(eval(sys.argv[2], {"d": json.load(open(sys.argv[1]))}))' "$1" "$2"; }
count_files() { local found=0 path; for path in "$@"; do if [ -e "$path" ]; then found=$((found + 1)); fi; done; printf '%d' "$found"; }
one_session() { local path; for path in "$LT"/session-*.json; do printf '%s' "$path"; return; done; }
fresh_lt() { sandbox; LT="$SANDBOX/lt"; NOW=""; IDENT=""; TLOG=""; }

echo "  quit saves progress; resume starts the interrupted section again"
fresh_lt
ltr --section point,actions <<< "$(printf 'p\nf\nthe ring jumped\nq\n')"
status_is 0
has "$OUTPUT" "Progress saved to"
has "$OUTPUT" "Resume with: bash"
has "$OUTPUT" "--resume"
has "$OUTPUT" "About 14 minutes are left (point, actions)"
has "$OUTPUT" "starts again from its first step"
assert test "$(count_files "$LT"/live-test-*.md)" -eq 0
assert test "$(count_files "$LT"/session-*.json)" -eq 1
assert test "$(pyj "$(one_session)" 'len(d["answers"])')" -eq 2
assert test "$(count_files "$LT"/*.tmp.*)" -eq 0
ltr --status <<< ""
status_is 0
has "$OUTPUT" "interrupted after 2 answers"
has "$OUTPUT" "About 14 minutes left."
ltr --resume <<< "$(ps 9; ps 6)"
status_is 0
has "$OUTPUT" "was interrupted after 2 answers (last: point.still)"
has "$OUTPUT" "[point.arm]"
has "$OUTPUT" "15 passed, 0 failed, 0 skipped"
report="$(reports)"
lacks "$report" "the ring jumped"
lacks "$report" "FAIL"
has "$report" "Sitting 2 (resumed)"
assert test "$(pyj "$(one_session)" 'len(d["superseded"])')" -ge 2
cleanup

echo "  q works at every kind of prompt, and an unknown answer re-asks"
fresh_lt
ltr --section onboard <<< "$(printf 'q\n')"
status_is 0
has "$OUTPUT" "Progress saved to"
ltr --resume <<< "$(printf 'p\nnonsense\nn\nq\n')"
status_is 0
has "$OUTPUT" "Answer p (pass), f (fail), s (skip), n (note first), b (back) or q (save and quit)."
has "$OUTPUT" "Progress saved to"
ltr --resume <<< "$(printf 'p\nf\nq\n')"
status_is 0
has "$OUTPUT" "What did you see instead?"
has "$OUTPUT" "Progress saved to"
cleanup

echo "  a changed build warns, and the report marks old-build results"
fresh_lt
IDENT="1.0|10|identifier x"
ltr --section point,actions <<< "$(ps 9; printf 'q\n')"
status_is 0
IDENT="1.0|11|identifier x"
ltr --resume <<< "$(printf 'r\n'; ps 9; ps 6)"
status_is 0
has "$OUTPUT" "Warning: the installed app is not the one these finished sections were run on (now 1.0 build 11)"
has "$OUTPUT" "was 1.0 build 10"
has "$OUTPUT" "Those sections will be redone."
has "$OUTPUT" "15 passed, 0 failed, 0 skipped"
lacks "$(reports)" "old build"
cleanup
fresh_lt
IDENT="1.0|10|identifier x"
ltr --section point,actions <<< "$(ps 9; printf 'q\n')"
IDENT="1.0|11|identifier x"
ltr --resume <<< "$(printf 'k\n'; ps 6)"
status_is 0
has "$OUTPUT" "Kept. The report marks those results as from the older build."
report="$(reports)"
has "$report" "> Older build: these results were recorded on app 1.0 (10)"
has "$report" "[old build 1.0 (10)]"
has "$report" "9 results from an older build"
has "$OUTPUT" "9 results from an older build."
has "$OUTPUT" "15 passed, 0 failed, 0 skipped"
cleanup
fresh_lt
IDENT="1.0|10|identifier x"
ltr --section point,actions <<< "$(ps 9; printf 'q\n')"
IDENT="1.0|10|identifier y"
ltr --resume <<< "$(printf 'q\n')"
status_is 0
has "$OUTPUT" "its designated requirement changed too"
has "$OUTPUT" "Progress saved to"
IDENT="1.0|10|identifier x"
ltr --resume <<< "$(ps 6)"
status_is 0
lacks "$OUTPUT" "Warning: the installed app"
cleanup

echo "  a stale preflight is re-run, a calibration re-check is asked after time has passed"
fresh_lt
NOW=1800000000
ltr --section pre,point <<< "$(printf 'p\np\nq\n')"
status_is 0
lacks "$OUTPUT" "Calibration re-check"
NOW=1800100000
ltr --resume <<< "$(printf 'p\n'; ps 9)"
status_is 0
has "$OUTPUT" "hours old. Running its automatic checks again."
has "$OUTPUT" "Calibration re-check, about 30 seconds (Pointing, cursor hold and smoothness)"
report="$(reports)"
has "$report" "SKIP pre.verify: verify-app (dry run) [re-run"
has "$report" "## Calibration re-checks"
has "$report" "before point: the target landed where I pointed"
cleanup
fresh_lt
NOW=1800000000
ltr --section pre,point <<< "$(printf 'p\np\nq\n')"
NOW=1800003600
ltr --resume <<< "$(printf 'r\n\np\n'; ps 9)"
status_is 0
lacks "$OUTPUT" "Running its automatic checks again"
has "$OUTPUT" "Recalibrate now"
has "$(reports)" "recalibrated, then the target landed where I pointed"
cleanup
fresh_lt
NOW=1800000000
ltr --section point <<< "$(printf 'q\n')"
NOW=1800003600
ltr --resume <<< "$(printf 's\n'; ps 9)"
status_is 0
has "$OUTPUT" "Skipped. Results in this section are not backed by a re-check"
has "$(reports)" "skipped, so that section's results are not backed by a re-check"
cleanup

echo "  one merged report over three sittings, with latency only from this session's sections"
fresh_lt
TLOG="$SANDBOX/timing.log"
python3 -I - "$TLOG" <<'PY'
import sys, time

def iso(t):
    return time.strftime("%Y-%m-%dT%H:%M:%SZ", time.gmtime(t))

with open(sys.argv[1], "w", encoding="utf-8") as handle:
    for offset, p50, p95 in [(2, 10, 20), (1800, 999, 999), (3602, 30, 50), (5000, 777, 777), (7202, 20, 40)]:
        handle.write("%s 60.0 fps · motion→action p50/p95 %.1f/%.1f ms (n=5) · inference 8.0/9.5 · queue 0.5/1.0 · gesture 0.1/0.2\n" % (iso(1800000000 + offset), p50, p95))
PY
NOW=1800000000
ltr --section point,actions,twohand <<< "$(ps 9; printf 'q\n')"
status_is 0
NOW=1800003600
ltr --resume <<< "$(printf 'p\n'; ps 6; printf 'q\n')"
status_is 0
has "$OUTPUT" "About 5 minutes are left (twohand)"
ltr --report
status_is 0
has "$OUTPUT" "Not finished: twohand left"
has "$OUTPUT" "from 2 five-second windows"
has "$(reports)" "**Not finished:** twohand still to do"
NOW=1800007200
ltr --resume <<< "$(printf 'p\n'; ps 7)"
status_is 0
has "$OUTPUT" "22 passed, 0 failed, 0 skipped"
has "$OUTPUT" "3 sittings"
has "$OUTPUT" "Latency from 3 five-second windows with commands in them (15 samples), only from this session's sections across 3 sittings"
has "$OUTPUT" "motion-to-action p50: median 20.0 ms, worst window 30.0 ms"
has "$OUTPUT" "motion-to-action p95: median 40.0 ms, worst window 50.0 ms"
lacks "$OUTPUT" "999"
lacks "$OUTPUT" "777"
assert test "$(count_files "$LT"/live-test-*.md)" -eq 1
report="$(reports)"
has "$report" "- Sitting 1:"
has "$report" "- Sitting 2 (resumed):"
has "$report" "- Sitting 3 (resumed):"
has "$report" "## Pointing, cursor hold and smoothness"
has "$report" "## Two-hand gestures and Mission Control"
has "$report" "**PASS** twohand.pause"
lacks "$report" "Not finished"
ltr --status
has "$OUTPUT" "finished, 3 sittings"
cleanup

echo "  b goes back and changes the previous answer"
fresh_lt
ltr --section point <<< "$(printf 'p\nf\noops\nb\np\np\n')"
status_is 0
has "$OUTPUT" "Going back to [point.still]. Your earlier answer was: fail, note: oops."
has "$OUTPUT" "3 passed, 0 failed, 6 skipped"
report="$(reports)"
has "$report" "**PASS** point.still"
lacks "$report" "oops"
lacks "$report" "FAIL"
cleanup
fresh_lt
ltr --section point <<< "$(printf 'b\np\nq\n')"
status_is 0
has "$OUTPUT" "There is nothing earlier in this sitting to change."
cleanup
fresh_lt
ltr --section point,actions <<< "$(ps 9; printf 'b\nf\nlate\n'; ps 6)"
status_is 1
has "$OUTPUT" "Going back to [point.latency]. Your earlier answer was: pass."
has "$OUTPUT" "14 passed, 1 failed, 0 skipped"
has "$(reports)" "**FAIL** point.latency"
cleanup
fresh_lt
ltr --section voice <<< "$(printf 'p\nb\ns\n')"
status_is 0
has "$OUTPUT" "Going back to [voice]. Your earlier answer was: pass."
has "$(reports)" "SKIPPED: Phase 3 is not in this build."
cleanup

echo "  a damaged session file is handled"
fresh_lt
ltr --section point <<< "$(printf 'p\np\nq\n')"
file="$(one_session)"
printf '{"broken' > "$file"
ltr --resume <<< ""
status_is 0
has "$OUTPUT" "recovered from its backup"
has "$OUTPUT" "Resuming live test session"
cleanup
fresh_lt
ltr --section point <<< "$(printf 'p\np\nq\n')"
file="$(one_session)"
rm -f "$file.bak"
printf '{"broken' > "$file"
ltr --resume <<< ""
status_not 0
has "$OUTPUT" "ignoring an unreadable session"
has "$OUTPUT" "Start a fresh run without --resume"
lacks "$OUTPUT" "Traceback"
ltr --status
status_not 0
has "$OUTPUT" "No readable live-test session"
lacks "$OUTPUT" "Traceback"
ltr --section point <<< "$(printf 'q\n')"
status_is 0
has "$OUTPUT" "ignoring an unreadable session"
has "$OUTPUT" "Tony Stark live test. Report:"
assert test "$(count_files "$LT"/session-*.json)" -eq 2
cleanup
fresh_lt
mkdir -p "$LT"
printf '' > "$LT/session-empty.json"
printf '{"format": 1, "id": "x"}' > "$LT/session-shape.json"
printf '[1, 2]' > "$LT/session-list.json"
ltr --resume <<< ""
status_not 0
lacks "$OUTPUT" "Traceback"
ltr --section point <<< "$(printf 'q\n')"
status_is 0
lacks "$OUTPUT" "Traceback"
cleanup

echo "  resuming into update with earlier sections unfinished warns"
fresh_lt
ltr --section point,update <<< "$(printf 'p\np\nq\n')"
status_is 0
ltr --resume --section update <<< "$(printf 'c\n'; ps 7)"
status_is 0
has "$OUTPUT" "Warning: \"update\" replaces the installed app, but these earlier sections of this session are not finished: point."
has "$OUTPUT" "7 passed, 0 failed, 0 skipped"
cleanup
fresh_lt
ltr --section point,update <<< "$(printf 'p\np\nq\n')"
ltr --resume --section update <<< "$(printf 'f\n'; ps 9; ps 7)"
status_is 0
has "$OUTPUT" "16 passed, 0 failed, 0 skipped"
cleanup
fresh_lt
ltr --section point,update <<< "$(printf 'p\np\nq\n')"
ltr --resume --section update <<< "$(printf 'q\n')"
status_is 0
has "$OUTPUT" "Progress saved to"
ltr --resume <<< "$(ps 9; ps 7)"
status_is 0
lacks "$OUTPUT" "replaces the installed app"
cleanup

echo "  a new run asks whether to resume an unfinished session"
fresh_lt
ltr --section point <<< "$(printf 'p\nq\n')"
status_is 0
ltr --section point <<< "$(printf 'n\np\nq\n')"
status_is 0
has "$OUTPUT" "An unfinished session exists:"
has "$OUTPUT" "Resume it, or start a fresh one?"
assert test "$(count_files "$LT"/session-*.json)" -eq 2
ltr --section point <<< "$(printf 'r\n'; ps 9)"
status_is 0
has "$OUTPUT" "Resuming live test session"
has "$OUTPUT" "9 passed, 0 failed, 0 skipped"
ltr --section point <<< ""
status_is 0
has "$OUTPUT" "An unfinished session exists:"
assert test "$(count_files "$LT"/session-*.json)" -eq 3
cleanup

echo "  --list, --restart-section, --status, --report and the old flags combine with resume"
fresh_lt
ltr --list
status_is 0
has "$OUTPUT" "About 114 minutes for everything, 46 for --core."
ltr --section point,actions <<< "$(ps 9; printf 'q\n')"
ltr --list --resume
status_is 0
has "$OUTPUT" "STATE"
has "$OUTPUT" "About 114 minutes for everything, 46 for --core."
assert test "$(grep -c ' done ' <<< "$OUTPUT")" -eq 1
ltr --restart-section point <<< "$(ps 9)"
status_is 0
has "$OUTPUT" "Redoing \"Pointing, cursor hold and smoothness\"."
has "$OUTPUT" "This sitting is done. About 8 minutes are left (actions)."
ltr --resume <<< "$(ps 6)"
status_is 0
has "$OUTPUT" "15 passed, 0 failed, 0 skipped"
ltr --restart-section actions <<< "$(ps 6)"
status_is 0
has "$OUTPUT" "15 passed, 0 failed, 0 skipped"
ltr --report
status_is 0
has "$OUTPUT" "Full report:"
ltr --section nope
status_not 0
has "$OUTPUT" "There is no section 'nope'"
ltr --restart-section nope
status_not 0
ltr --resume
status_not 0
has "$OUTPUT" "There is no unfinished session"
ltr --help
status_is 0
has "$OUTPUT" "--resume [SESSION]"
cleanup
fresh_lt
ltr --core <<< "$(printf 'q\n')"
ltr --resume --section voice <<< "$(printf 'p\nq\n')"
status_is 0
has "$OUTPUT" "The selection for this session is now:  sections voice"
ltr --status
has "$OUTPUT" "sections voice"
cleanup
fresh_lt
ltr --section point <<< "$(printf 'q\n')"
ltr --resume "$(basename "$(one_session)" .json | sed 's/^session-//')" <<< "$(ps 9)"
status_is 0
has "$OUTPUT" "9 passed, 0 failed, 0 skipped"
cleanup

echo "  unattended live-test automation writes its report in skipped dry mode"
sandbox
AUTO_OUT="$SANDBOX/tmp/live-test-auto"
run python3 "$SANDBOX/macos/scripts/live-test-auto.py" --out "$AUTO_OUT" --skip-preflight --skip-tests --skip-bench --skip-package --skip-app
status_is 0
assert test -f "$AUTO_OUT/live-test-auto.md"
assert test -f "$AUTO_OUT/summary.json"
run grep -q 'What still needs Arav' "$AUTO_OUT/live-test-auto.md"
if [ "$STATUS" -eq 0 ]; then ok; else bad "automation report missing manual split"; fi

echo "  --smoke runs five sections in about 30 minutes and keeps the selection on resume"
fresh_lt
ltr --smoke --list
status_is 0
assert test "$(awk 'NR > 1 && NF && $1 != "About" {print $1}' <<< "$OUTPUT" | paste -sd, -)" = "pre,onboard,point,actions,twohand"
has "$OUTPUT" "About 30 minutes for --smoke."
ltr --core --smoke
status_not 0
has "$OUTPUT" "--smoke cannot be combined with --core or --section."
ltr --smoke --section voice
status_not 0
has "$OUTPUT" "--smoke cannot be combined with --core or --section."
ltr --smoke <<< "q"
status_is 0
has "$OUTPUT" "About 30 minutes are left (pre, onboard, point, actions, twohand)."
ltr --resume < /dev/null
status_is 0
ltr --status
status_is 0
has "$OUTPUT" "sections pre,onboard,point,actions,twohand"
has "$OUTPUT" "Done (5):"
has "$OUTPUT" "Left (0):"
cleanup

echo "  narrowing to --smoke or --core excludes earlier out-of-scope failures from the result"
for scope in --smoke --core; do
  fresh_lt
  NOW=1796023069
  ltr <<< "$(ps 36; printf 'f\nexcluded access failure\n'; ps 7; printf 'q\n')"
  status_is 0
  has "$OUTPUT" "minutes are left (face, spatial, voice, help, privacy, update)."
  ltr --resume "$scope" <<< "c"
  status_is 0
  has "$OUTPUT" "34 passed, 0 failed"
  lacks "$OUTPUT" "excluded access failure"
  has "$(reports)" "**FAIL** access.menu:"
  cleanup
done

echo "  restarting a section outside the selection includes its new result"
fresh_lt
NOW=1796023069
ltr --section point <<< "$(ps 9)"
status_is 0
ltr --restart-section actions <<< "$(printf 'f\nrestarted click failed\n'; ps 5)"
status_is 1
has "$OUTPUT" "14 passed, 1 failed, 0 skipped"
has "$OUTPUT" "restarted click failed"
ltr --report
status_is 0
has "$OUTPUT" "14 passed, 1 failed, 0 skipped"
ltr --status
has "$OUTPUT" "sections point"
cleanup

echo "python tools"
run python3 -I -m unittest discover -s "$here" -p 'test_*.py'
if [ "$STATUS" -eq 0 ]; then ok; else bad "python tool tests: $OUTPUT"; fi

printf '\n%d checks, %d failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
