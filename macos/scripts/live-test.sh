#!/bin/bash
# A guided, time-boxed hands-on test of an installed Tony Stark. It runs the automatic checks itself, asks you to do each
# physical step and answer pass, fail, skip or note, and writes a timestamped markdown report you can paste back.
#   live-test.sh [--app PATH] [--section ID[,ID...]] [--core] [--list] [--dry-run] [--report-dir DIR]
#     --app         the installed app, default "/Applications/Tony Stark.app"
#     --section     only these sections (see --list)
#     --core        only the sections marked core, the shortest useful session
#     --list        print the sections with their time boxes and exit
#     --dry-run     run no system checks and do not require a Mac; questions still read answers from standard input, and end of input means skip. For testing the script itself
#     --report-dir  default ~/TonyStark-live-test
# Answers: p pass, f fail, s skip, n add a note (then p/f/s). A fail asks for one line of what you saw.
# The steps live in live-test.steps. See docs/live-test.md.
# A step marked G asks whether this build can do what the next steps need; anything but p skips the rest of that section.
set -uo pipefail
scripts_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
. "$scripts_dir/lib/common.sh"

app="/Applications/$APP_NAME.app"; only=""; core=0; list=0; dry=0
report_dir="$HOME/TonyStark-live-test"
steps_file="${LIVE_TEST_STEPS:-$scripts_dir/live-test.steps}"
while [ $# -gt 0 ]; do
  case "$1" in
    --app) app="${2:-}"; shift 2 ;;
    --section) only="${2:-}"; shift 2 ;;
    --core) core=1; shift ;;
    --list) list=1; shift ;;
    --dry-run) dry=1; shift ;;
    --report-dir) report_dir="${2:-}"; shift 2 ;;
    -h|--help) sed -n '2,14p' "$0"; exit 0 ;;
    *) die "Unknown option $1" ;;
  esac
done
[ -f "$steps_file" ] || die "Cannot find $steps_file."

section_wanted() {
  local id="$1" tier="$2"
  if [ "$core" = 1 ] && [ "$tier" != core ]; then return 1; fi
  if [ -n "$only" ]; then case ",$only," in *",$id,"*) return 0 ;; *) return 1 ;; esac; fi
  return 0
}

if [ "$list" = 1 ]; then
  total=0; core_total=0
  printf '%-10s %-5s %-5s %s\n' ID MIN TIER TITLE
  while IFS='|' read -r kind id minutes tier title depends; do
    [ "$kind" = S ] || continue
    printf '%-10s %-5s %-5s %s%s\n' "$id" "$minutes" "$tier" "$title" "$([ "$depends" != - ] && printf '  [needs %s]' "$depends")"
    total=$((total + minutes))
    if [ "$tier" = core ]; then core_total=$((core_total + minutes)); fi
  done < <(grep -E '^S\|' "$steps_file")
  printf '\nAbout %d minutes for everything, %d for --core.\n' "$total" "$core_total"
  exit 0
fi

stamp="$(date +%Y%m%d-%H%M%S)"
mkdir -p "$report_dir"
report="$report_dir/live-test-$stamp.md"
pass=0; fail=0; skip=0
failures=""

say() { printf '%s\n' "$*"; }
emit() { printf '%s\n' "$*" >> "$report"; }

ask() {
  local prompt="$1" reply
  while :; do
    printf '%s ' "$prompt"
    if ! read -r reply; then REPLY_VALUE=s; return; fi
    case "$reply" in p|P|pass) REPLY_VALUE=p; return ;; f|F|fail) REPLY_VALUE=f; return ;;
      s|S|skip|"") REPLY_VALUE=s; return ;; n|N|note) REPLY_VALUE=n; return ;;
      *) say "  Answer p (pass), f (fail), s (skip) or n (note first)." ;; esac
  done
}

record() {
  local id="$1" label="$2" result="$3" note="$4"
  case "$result" in
    p) pass=$((pass + 1)); emit "- **PASS** $id: $label${note:+ — $note}" ;;
    f) fail=$((fail + 1)); failures="$failures
- $id: $label${note:+ — $note}"; emit "- **FAIL** $id: $label${note:+ — $note}" ;;
    *) skip=$((skip + 1)); emit "- SKIP $id: $label${note:+ — $note}" ;;
  esac
}

pid_of_app() { pgrep -x "$EXECUTABLE_NAME" | head -n 1; }

auto_check() {
  local id="$1" kind="$2" output status=0 pid sockets
  if [ "$dry" = 1 ]; then record "$id" "$kind (dry run)" s ""; return; fi
  case "$kind" in
    verify-app)
      say "  Running verify-app.sh on $app ..."
      output="$(bash "$scripts_dir/verify-app.sh" "$app" 2>&1)" || status=$?
      say "$output" | sed 's/^/    /'
      emit ""; emit '<details><summary>verify-app output</summary>'; emit ""; emit '~~~'; emit "$output"; emit '~~~'; emit ""; emit '</details>'; emit ""
      if [ "$status" -eq 0 ]; then record "$id" "verify-app.sh" p ""; else record "$id" "verify-app.sh" f "see the output above"; fi
      requirement="$(read_requirement "$app" 2>/dev/null)"
      emit "Designated requirement: ~~~$requirement~~~"
      ;;
    gatekeeper)
      if spctl --assess --type execute --verbose=2 "$app" >/dev/null 2>&1; then record "$id" "Gatekeeper accepts the app" p ""
      else record "$id" "Gatekeeper accepts the app" f "spctl rejected it (an unsigned or un-notarized build?)"; fi
      if xcrun stapler validate "$app" >/dev/null 2>&1; then record "$id.staple" "a notarization ticket is stapled" p ""
      else record "$id.staple" "a notarization ticket is stapled" f "none found"; fi
      ;;
    network)
      pid="$(pid_of_app)"
      if [ -z "$pid" ]; then record "$id" "network sockets of the running app" s "the app is not running"; return; fi
      say "  Watching the app's network sockets for 15 seconds. Use it normally."
      sockets=""
      for _ in 1 2 3 4 5; do
        sockets="$sockets$(lsof -nP -i -a -p "$pid" 2>/dev/null | tail -n +2)"
        sleep 3
      done
      if [ -z "$sockets" ]; then record "$id" "no network sockets while idle and in use" p ""
      else record "$id" "no network sockets while idle and in use" f "sockets were open: $(printf '%s' "$sockets" | head -n 3 | tr '\n' ';' | cut -c1-200)"; fi
      ;;
    models)
      resources="$app/Contents/Resources"
      if [ -s "$resources/hand_landmarker.task" ]; then record "$id.hand" "the hand model is bundled" p ""; else record "$id.hand" "the hand model is bundled" f "Resources/hand_landmarker.task is missing or empty"; fi
      if [ -s "$resources/face_landmarker.task" ]; then record "$id.face" "the face model is bundled" p ""
      else emit "- info $id.face: the face model is not bundled (expected before Phase 4 is in the build)"; fi
      ;;
    voice-models)
      voice_dir="$HOME/Library/Application Support/TonyStark/Voice"
      whisper="$(find "$voice_dir/whisper" -maxdepth 2 -type d -name 'openai_whisper-*' 2>/dev/null | head -n 1)"
      missing=""
      [ -n "$whisper" ] || missing="the Whisper files (not downloaded)"
      if [ ! -e "$voice_dir/ECAPA.mlpackage" ] && [ ! -e "$voice_dir/ECAPA.mlmodelc" ]; then missing="$missing${missing:+ and }ECAPA.mlpackage (the speaker model; scripts/voice/convert-ecapa.py makes it)"; fi
      if [ -z "$missing" ]; then record "$id" "the voice models are installed in $voice_dir" p ""
      else record "$id" "the voice models are installed in $voice_dir" f "missing: $missing"; fi
      ;;
    display-size)
      sizes="$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var out = []; var screens = $.NSScreen.screens; for (var i = 0; i < screens.count; i++) { var s = screens.objectAtIndex(i); var n = ObjC.unwrap(s.deviceDescription.objectForKey("NSScreenNumber")); var size = $.CGDisplayScreenSize(n); out.push(ObjC.unwrap(s.localizedName) + ": " + Math.round(size.width) + " x " + Math.round(size.height) + " mm"); } out.join("\n")' 2>&1)" || sizes="could not read the display sizes: $sizes"
      say "  Physical display sizes macOS reports (CGDisplayScreenSize):"; printf '%s\n' "$sizes" | sed 's/^/    /'
      emit "Reported display sizes:"; emit ""; emit '~~~'; emit "$sizes"; emit '~~~'; emit ""
      ;;
    *) record "$id" "unknown check $kind" s "" ;;
  esac
}

latency_summary() {
  local log="$HOME/Library/Logs/TonyStark/timing.log"
  [ -f "$log" ] || { say "No timing log at $log. Choose Debug → Log timing to file before the pointing section next time."; return; }
  python3 -I - "$log" <<'PY'
import re, statistics, sys
rows = []
for line in open(sys.argv[1], errors="replace"):
    m = re.match(r"^\S+ ([0-9.]+) fps · motion→action p50/p95 ([0-9.]+)/([0-9.]+) ms \(n=(\d+)\) · inference ([0-9.–]+)(?:/([0-9.]+))?", line)
    if m and int(m.group(4)) > 0:
        rows.append((float(m.group(1)), float(m.group(2)), float(m.group(3)), int(m.group(4))))
if not rows:
    print("The timing log has no windows with commands in them yet.")
    sys.exit(0)
fps = [r[0] for r in rows]
p50 = [r[1] for r in rows]
p95 = [r[2] for r in rows]
print("Latency from %d five-second windows with commands in them (%d samples):" % (len(rows), sum(r[3] for r in rows)))
print("  motion-to-action p50: median %.1f ms, worst window %.1f ms" % (statistics.median(p50), max(p50)))
print("  motion-to-action p95: median %.1f ms, worst window %.1f ms" % (statistics.median(p95), max(p95)))
print("  frame rate: median %.1f fps, lowest %.1f fps" % (statistics.median(fps), min(fps)))
PY
}

system_summary() {
  say "macOS $(sw_vers -productVersion 2>/dev/null || echo unknown), $(uname -m), model $(sysctl -n hw.model 2>/dev/null || echo unknown)"
  if [ -d "$app" ]; then
    say "App $(plist_tool get "$app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo ?) build $(plist_tool get "$app/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo ?)"
  fi
}

if [ "$dry" != 1 ]; then
  [ "$(uname -s)" = Darwin ] || die "The live test must run on the Mac that has Tony Stark installed. (--dry-run checks the script itself.)"
  [ -d "$app" ] || die "$app is not installed. Open the disk image and drag the app to Applications, or pass --app."
fi

{
  echo "# Tony Stark live test"
  echo ""
  echo "Started $(date '+%Y-%m-%d %H:%M:%S %z')"
  echo ""
  echo '~~~'
  system_summary
  echo '~~~'
  echo ""
} > "$report"

say "Tony Stark live test. Report: $report"
say "At each step do what it says, then answer p (pass), f (fail), s (skip) or n (write a note first). Press Enter to skip."
say ""

current_wanted=0
section_title=""
while IFS='|' read -r kind a b c d e <&3; do
  case "$kind" in
    ""|"#"*) continue ;;
    S)
      sid="$a"; minutes="$b"; tier="$c"; section_title="$d"; depends="$e"
      if section_wanted "$sid" "$tier"; then
        current_wanted=1
        say ""; say "=== $section_title (about $minutes min)$([ "$depends" != - ] && printf '  [needs %s]' "$depends") ==="
        emit ""; emit "## $section_title"; emit ""
        if [ "$depends" != - ]; then
          emit "_Depends on $depends. Skip if it is not in the build under test._"; emit ""
          ask "  Is $depends in this build? (p = yes, s = no, skip this section)"
          if [ "$REPLY_VALUE" != p ]; then current_wanted=0; emit "SKIPPED: $depends is not in this build."; fi
        fi
      else
        current_wanted=0
      fi
      ;;
    A) [ "$current_wanted" = 1 ] && auto_check "$a" "$b" ;;
    G)
      [ "$current_wanted" = 1 ] || continue
      say ""; say "[$a] $b"
      ask "  Continue with this section? [p = yes, anything else skips the rest of it]"
      if [ "$REPLY_VALUE" = p ]; then emit "- gate $a: continued"
      else record "$a" "$b" s "the rest of this section was skipped"; current_wanted=0; fi
      ;;
    T)
      [ "$current_wanted" = 1 ] || continue
      say ""; say "[$a] $b"; say "  You should see: $c"
      ask "  Result? [p/f/s/n]"
      note=""
      if [ "$REPLY_VALUE" = n ]; then
        printf '  Note: '; read -r note || note=""
        ask "  Result? [p/f/s]"
      fi
      if [ "$REPLY_VALUE" = f ] && [ -z "$note" ]; then
        printf '  What did you see instead? '; read -r note || note=""
      fi
      note="$(printf '%s' "$note" | tr '\n|' '  ')"
      record "$a" "$b" "$REPLY_VALUE" "$note"
      ;;
  esac
done 3< <(grep -vE '^[[:space:]]*(#|$)' "$steps_file")

{
  emit ""
  emit "## Numbers"
  emit ""
  emit '~~~'
} 
if [ "$dry" = 1 ]; then emit "dry run: no timing log read"; else latency_summary | tee -a "$report"; fi
emit '~~~'

summary="Tony Stark live test $stamp: $pass passed, $fail failed, $skip skipped."
{
  emit ""; emit "## Result"; emit ""; emit "$summary"
  if [ -n "$failures" ]; then emit ""; emit "Failures:$failures"; fi
} 

say ""
say "======== paste this back ========"
paste_back="$(
  printf '%s\n' "$summary"
  system_summary
  [ -z "$failures" ] || printf 'Failures:%s\n' "$failures"
  [ "$dry" = 1 ] || latency_summary
  printf 'Full report: %s\n' "$report"
)"
say "$paste_back"
say "================================="
[ "$fail" -eq 0 ]
