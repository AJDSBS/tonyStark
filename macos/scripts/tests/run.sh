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

echo "python tools"
run python3 -I -m unittest discover -s "$here" -p 'test_*.py'
if [ "$STATUS" -eq 0 ]; then ok; else bad "python tool tests: $OUTPUT"; fi

printf '\n%d checks, %d failed\n' "$checks" "$failures"
[ "$failures" -eq 0 ]
