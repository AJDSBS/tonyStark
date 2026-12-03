#!/bin/bash
# A guided, time-boxed hands-on test of an installed Tony Stark. It runs the automatic checks itself, asks you to do each
# physical step and answer pass, fail, skip or note, and writes one timestamped markdown report you can paste back.
# You can stop at any prompt and carry on later without losing accuracy.
#   live-test.sh [--app PATH] [--section ID[,ID...]] [--core] [--smoke] [--list] [--dry-run] [--report-dir DIR]
#                [--resume [SESSION]] [--status [SESSION]] [--report [SESSION]] [--restart-section ID]
#     --app              the installed app, default "/Applications/Tony Stark.app"
#     --section          only these sections (see --list)
#     --core             only the sections marked core
#     --smoke            preflight, setup, pointing, and one- and two-hand gestures (about 30 min)
#                        cannot be combined with --core or --section
#     --list             print sections and time boxes (with --smoke, only the smoke sections; with --resume, also what is done)
#     --dry-run          run no system checks and do not require a Mac; questions still read answers from standard input, and end of input means skip. For testing the script itself
#     --report-dir       default ~/TonyStark-live-test; sessions and the report live here
#     --resume [SESSION] continue the newest unfinished session, or the one named (an id or a file), at the start of the section you were in
#     --status [SESSION] show what is done and what is left, with minutes, and exit
#     --report [SESSION] write the merged report from what is answered so far and exit
#     --restart-section  redo one section of a session (implies --resume)
# Answers: p pass, f fail, s skip, n add a note (then p/f/s), b go back and change the previous answer, q save and quit
# (Ctrl-C does the same). A fail asks for one line of what you saw. Progress is saved after every answer.
# The steps live in live-test.steps. See docs/live-test.md.
# A step marked G asks whether this build can do what the next steps need; anything but p skips the rest of that section.
# A step marked C is a 30-second calibration re-check, asked when a while has passed since the last one.
set -uo pipefail
scripts_dir="$(cd "$(dirname "$0")" && pwd)"
# shellcheck source=lib/common.sh
. "$scripts_dir/lib/common.sh"

app="/Applications/$APP_NAME.app"; app_given=0; only=""; core=0; smoke=0; list=0; dry=0; sel_given=0
resume=0; resume_spec=""; status=0; status_spec=""; report_only=0; report_spec=""; restart_section=""
default_report_dir="$HOME/TonyStark-live-test"
report_dir="$default_report_dir"
steps_file="${LIVE_TEST_STEPS:-$scripts_dir/live-test.steps}"
# Answers that show the Mac was just calibrated, how long (seconds) a calibration is trusted, and when preflight is stale.
CAL_PRODUCERS=" onboard spatial.calibrate "
CAL_TTL=900
PREFLIGHT_TTL=86400
LAST_SECTION=update

while [ $# -gt 0 ]; do
  case "$1" in
    --app) app="${2:-}"; app_given=1; shift 2 ;;
    --section) only="${2:-}"; sel_given=1; shift 2 ;;
    --core) core=1; sel_given=1; shift ;;
    --smoke) smoke=1; shift ;;
    --list) list=1; shift ;;
    --dry-run) dry=1; shift ;;
    --report-dir) report_dir="${2:-}"; shift 2 ;;
    --resume) resume=1; if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then resume_spec="$2"; shift 2; else shift; fi ;;
    --status) status=1; if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then status_spec="$2"; shift 2; else shift; fi ;;
    --report) report_only=1; if [ $# -ge 2 ] && [ "${2#-}" = "$2" ]; then report_spec="$2"; shift 2; else shift; fi ;;
    --restart-section) restart_section="${2:-}"; [ -n "$restart_section" ] || die "--restart-section needs a section id (see --list)."; resume=1; shift 2 ;;
    -h|--help) awk 'NR > 1 && /^set -uo/ {exit} NR > 1 {print}' "$0"; exit 0 ;;
    *) die "Unknown option $1" ;;
  esac
done
if [ "$smoke" = 1 ]; then
  [ "$sel_given" = 0 ] || die "--smoke cannot be combined with --core or --section."
  only=pre,onboard,point,actions,twohand
  sel_given=1
fi
[ -f "$steps_file" ] || die "Cannot find $steps_file."

lts() { python3 -I "$scripts_dir/live-test-session.py" "$@"; }
say() { printf '%s\n' "$*"; }
now_epoch() { if [ "$dry" = 1 ] && [ -n "${LIVE_TEST_NOW:-}" ]; then printf '%s' "$LIVE_TEST_NOW"; else date +%s; fi; }
in_list() { case "$2" in *" $1 "*) return 0 ;; esac; return 1; }
normal_requirement() { printf '%s' "$1" | tr -d '"[:space:]' | tr '[:upper:]' '[:lower:]'; }

section_ids="$(grep -E '^S\|' "$steps_file" | cut -d'|' -f2)"
check_section_id() {
  printf '%s\n' "$section_ids" | grep -Fxq -- "$1" || die "There is no section '$1'. See --list for the ids."
}
if [ -n "$only" ]; then
  old_ifs="$IFS"; IFS=','
  for wanted_id in $only; do check_section_id "$wanted_id"; done
  IFS="$old_ifs"
fi
if [ -n "$restart_section" ]; then check_section_id "$restart_section"; fi

# Finds a session: the one named, else the newest unfinished one (else, with $2 = 1, the newest of any).
# Exit 1: none; 2: the named one is unreadable; 3: none is readable, though files exist.
find_session() {
  local spec="$1" any="$2" dryval="$3"
  if [ -n "$spec" ]; then lts find --dir "$report_dir" --dry="$dryval" --spec "$spec"
  elif [ "$any" = 1 ]; then lts find --dir "$report_dir" --dry="$dryval" --any
  else lts find --dir "$report_dir" --dry="$dryval"; fi
}

if [ "$list" = 1 ]; then
  states=" "
  if [ "$resume" = 1 ]; then
    listed="$(find_session "$resume_spec" 1 "$dry")" || listed=""
    if [ -n "$listed" ]; then
      while IFS=$'\t' read -r p_id _ p_state _; do
        [ -n "$p_id" ] || continue
        states="$states$p_id=$p_state "
      done < <(lts plan "$listed" --steps "$steps_file")
    fi
  fi
  total=0; core_total=0
  if [ "$states" = " " ]; then printf '%-10s %-5s %-5s %s\n' ID MIN TIER TITLE; else printf '%-10s %-5s %-5s %-12s %s\n' ID MIN TIER STATE TITLE; fi
  while IFS='|' read -r kind id minutes tier title depends; do
    [ "$kind" = S ] || continue
    if [ "$smoke" = 1 ] && ! in_list "$id" " ${only//,/ } "; then continue; fi
    needs="$([ "$depends" != - ] && printf '  [needs %s]' "$depends")"
    if [ "$states" = " " ]; then
      printf '%-10s %-5s %-5s %s%s\n' "$id" "$minutes" "$tier" "$title" "$needs"
    else
      state_of="not chosen"
      case "$states" in *" $id=done "*) state_of="done" ;; *" $id="*) state_of=left ;; esac
      printf '%-10s %-5s %-5s %-12s %s%s\n' "$id" "$minutes" "$tier" "$state_of" "$title" "$needs"
    fi
    total=$((total + minutes))
    if [ "$tier" = core ]; then core_total=$((core_total + minutes)); fi
  done < <(grep -E '^S\|' "$steps_file")
  if [ "$smoke" = 1 ]; then
    printf '\nAbout %d minutes for --smoke.\n' "$total"
  else
    printf '\nAbout %d minutes for everything, %d for --core.\n' "$total" "$core_total"
  fi
  exit 0
fi

if [ "$status" = 1 ] || [ "$report_only" = 1 ]; then
  spec="$status_spec"; [ "$report_only" = 1 ] && spec="$report_spec"
  found="$(find_session "$spec" 1 -1)"; rc=$?
  if [ "$rc" -ge 2 ]; then say "No readable live-test session in $report_dir (the damaged files are left as they are)." >&2; exit 1; fi
  if [ "$rc" -ne 0 ]; then say "No live-test sessions in $report_dir."; [ "$report_only" = 1 ] && exit 1; exit 0; fi
  if [ "$status" = 1 ]; then lts status "$found" --steps "$steps_file"; exit $?; fi
  timing_log="${LIVE_TEST_TIMING_LOG:-}"
  if [ -z "$timing_log" ] && [ "$(lts get "$found" dry)" != 1 ]; then timing_log="$HOME/Library/Logs/TonyStark/timing.log"; fi
  found_id="$(lts get "$found" id)"
  report="$report_dir/live-test-$found_id.md"
  paste_back="$(lts report "$found" --steps "$steps_file" --out "$report" --timing-log="$timing_log")" || die "Could not write the report."
  say "Report: $report"
  say ""; say "======== paste this back ========"; say "$paste_back"; say "================================="
  exit 0
fi

# ---- the steps, in memory -------------------------------------------------------------------------------------------
K=(); F1=(); F2=(); F3=(); F4=(); F5=(); SEC=()
n=0; sec_of=0
while IFS='|' read -r kind a b c d e; do
  K[n]="$kind"; F1[n]="$a"; F2[n]="$b"; F3[n]="$c"; F4[n]="$d"; F5[n]="$e"
  if [ "$kind" = S ]; then sec_of="$n"; fi
  SEC[n]="$sec_of"
  n=$((n + 1))
done < <(grep -vE '^[[:space:]]*(#|$)' "$steps_file")

title_of() {
  local idx
  for ((idx = 0; idx < n; idx++)); do
    if [ "${K[$idx]}" = S ] && [ "${F1[$idx]}" = "$1" ]; then printf '%s' "${F4[$idx]}"; return; fi
  done
  printf '%s' "$1"
}

# ---- session state --------------------------------------------------------------------------------------------------
session=""; sid=""; report=""; sitting_open=0; cur_sid=""; cur_open=0; cur_sec_idx=-1; rerunning=0
APP_VERSION=""; APP_BUILD=""; APP_REQ=""

save_progress() { lts "$@" >/dev/null || die "Could not save your progress to $session. Everything up to your previous answer is safe."; }

resume_command() {
  local cmd
  cmd="bash $(printf '%q' "$0") --resume $sid"
  if [ "$report_dir" != "$default_report_dir" ]; then cmd="$cmd --report-dir $(printf '%q' "$report_dir")"; fi
  if [ "$dry" = 1 ]; then cmd="$cmd --dry-run"; fi
  printf '%s' "$cmd"
}

pause_and_exit() {
  trap '' INT TERM
  local left_now minutes_now ids_now
  if [ "$sitting_open" = 1 ]; then
    lts sitting-end "$session" --now "$(now_epoch)" --outcome paused >/dev/null 2>&1
    left_now="$(lts left "$session" --steps "$steps_file" 2>/dev/null)"
    minutes_now="${left_now%%$'\t'*}"; ids_now="${left_now#*$'\t'}"
    say ""
    say "Progress saved to $session"
    say "Resume with: $(resume_command)"
    if [ -n "$ids_now" ]; then
      say "About ${minutes_now:-?} minutes are left (${ids_now//,/, })."
      if [ "$cur_open" = 1 ]; then say "You were in \"$(title_of "$cur_sid")\"; it starts again from its first step when you resume, so its counts come from one sitting."; fi
    else
      say "Every selected section is answered. Run --report for the merged report."
    fi
  else
    say ""; say "Nothing was changed."
  fi
  exit 0
}
trap pause_and_exit INT TERM

ask() {
  local prompt="$1" reply
  while :; do
    printf '%s ' "$prompt"
    if ! read -r reply; then REPLY_VALUE=s; return; fi
    case "$reply" in p|P|pass) REPLY_VALUE=p; return ;; f|F|fail) REPLY_VALUE=f; return ;;
      s|S|skip|"") REPLY_VALUE=s; return ;; n|N|note) REPLY_VALUE=n; return ;;
      b|B|back) REPLY_VALUE=b; return ;; q|Q|quit) pause_and_exit ;;
      *) say "  Answer p (pass), f (fail), s (skip), n (note first), b (back) or q (save and quit)." ;; esac
  done
}

# A question with a few one-letter answers. $3 is what end of input means.
choose() {
  local prompt="$1" valid="$2" default="$3" reply
  while :; do
    printf '%s ' "$prompt"
    if ! read -r reply; then CHOICE="$default"; return; fi
    reply="$(printf '%s' "$reply" | tr '[:upper:]' '[:lower:]')"
    if [ "$reply" = q ]; then pause_and_exit; fi
    if [ -n "$reply" ] && [ "${#reply}" = 1 ] && case "$valid" in *"$reply"*) true ;; *) false ;; esac; then CHOICE="$reply"; return; fi
    say "  Answer one of: $(printf '%s' "$valid" | sed 's/./& /g')or q to save and quit."
  done
}

read_text() {
  local reply
  printf '%s' "$1"
  if ! read -r reply; then reply=""; fi
  if [ "$reply" = q ]; then pause_and_exit; fi
  TEXT="$reply"
}

# ---- the Mac ----------------------------------------------------------------------------------------------------------
pid_of_app() { pgrep -x "$EXECUTABLE_NAME" | head -n 1; }

app_identity() {
  APP_VERSION=""; APP_BUILD=""; APP_REQ=""
  if [ "$dry" = 1 ] && [ -n "${LIVE_TEST_APP_IDENTITY:-}" ]; then
    IFS='|' read -r APP_VERSION APP_BUILD APP_REQ <<< "$LIVE_TEST_APP_IDENTITY"
    return
  fi
  if [ -f "$app/Contents/Info.plist" ]; then
    APP_VERSION="$(plist_tool get "$app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null)" || APP_VERSION=""
    APP_BUILD="$(plist_tool get "$app/Contents/Info.plist" CFBundleVersion 2>/dev/null)" || APP_BUILD=""
  fi
  if [ "$dry" != 1 ]; then APP_REQ="$(read_requirement "$app" 2>/dev/null)"; fi
}

system_summary() {
  say "macOS $(sw_vers -productVersion 2>/dev/null || echo unknown), $(uname -m), model $(sysctl -n hw.model 2>/dev/null || echo unknown)"
  if [ -d "$app" ]; then
    say "App $(plist_tool get "$app/Contents/Info.plist" CFBundleShortVersionString 2>/dev/null || echo ?) build $(plist_tool get "$app/Contents/Info.plist" CFBundleVersion 2>/dev/null || echo ?)"
  fi
}

display_config() {
  local found
  if [ "$dry" = 1 ]; then printf '%s' "${LIVE_TEST_DISPLAY:-dry run}"; return; fi
  found="$(system_profiler SPDisplaysDataType 2>/dev/null | sed -n -E 's/^ +(Resolution|UI Looks like|Display Type|Main Display): (.*)$/\1 \2/p' | tr '\n' ';' | sed 's/;$//; s/;/; /g')"
  printf '%s' "${found:-unknown}"
}

# Records one answer. A result is p, f or s; kind is step, auto, gate, depends or info (the last three are not counted).
record() {
  local id="$1" label="$2" result="$3" note="$4" kind="${5:-step}" detail="${6:-}" detail_title="${7:-}" reason=""
  if [ "$rerunning" = 1 ]; then reason="re-run: the preflight was more than 24 hours old"; fi
  app_identity
  save_progress answer "$session" --now "$(now_epoch)" --step "$id" --section "$cur_sid" --label="$label" --kind "$kind" \
    --result "$result" --note="$note" --detail="$detail" --detail-title="$detail_title" --reason="$reason" \
    --version="$APP_VERSION" --build="$APP_BUILD" --requirement="$APP_REQ" --rerun "$rerunning"
  if in_list "$id" "$CAL_PRODUCERS" && [ "$result" != s ]; then save_progress cal-fresh "$session" --now "$(now_epoch)"; fi
}

auto_check() {
  local id="$1" kind="$2" output status=0 pid sockets requirement="" sizes resources voice_dir whisper missing
  if [ "$dry" = 1 ]; then record "$id" "$kind (dry run)" s "" auto; return; fi
  case "$kind" in
    verify-app)
      say "  Running verify-app.sh on $app ..."
      output="$(bash "$scripts_dir/verify-app.sh" "$app" 2>&1)" || status=$?
      say "$output" | sed 's/^/    /'
      requirement="$(read_requirement "$app" 2>/dev/null)"
      output="$output

Designated requirement: ~~~$requirement~~~"
      if [ "$status" -eq 0 ]; then record "$id" "verify-app.sh" p "" auto "$output" "verify-app output"
      else record "$id" "verify-app.sh" f "see the output above" auto "$output" "verify-app output"; fi
      ;;
    gatekeeper)
      if spctl --assess --type execute --verbose=2 "$app" >/dev/null 2>&1; then record "$id" "Gatekeeper accepts the app" p "" auto
      else record "$id" "Gatekeeper accepts the app" f "spctl rejected it (an unsigned or un-notarized build?)" auto; fi
      if xcrun stapler validate "$app" >/dev/null 2>&1; then record "$id.staple" "a notarization ticket is stapled" p "" auto
      else record "$id.staple" "a notarization ticket is stapled" f "none found" auto; fi
      ;;
    network)
      pid="$(pid_of_app)"
      if [ -z "$pid" ]; then record "$id" "network sockets of the running app" s "the app is not running" auto; return; fi
      say "  Watching the app's network sockets for 15 seconds. Use it normally."
      sockets=""
      for _ in 1 2 3 4 5; do
        sockets="$sockets$(lsof -nP -i -a -p "$pid" 2>/dev/null | tail -n +2)"
        sleep 3
      done
      if [ -z "$sockets" ]; then record "$id" "no network sockets while idle and in use" p "" auto
      else record "$id" "no network sockets while idle and in use" f "sockets were open: $(printf '%s' "$sockets" | head -n 3 | tr '\n' ';' | cut -c1-200)" auto; fi
      ;;
    models)
      resources="$app/Contents/Resources"
      if [ -s "$resources/hand_landmarker.task" ]; then record "$id.hand" "the hand model is bundled" p "" auto; else record "$id.hand" "the hand model is bundled" f "Resources/hand_landmarker.task is missing or empty" auto; fi
      if [ -s "$resources/face_landmarker.task" ]; then record "$id.face" "the face model is bundled" p "" auto
      else record "$id.face" "the face model is not bundled (expected before Phase 4 is in the build)" i "" info; fi
      ;;
    voice-models)
      voice_dir="$HOME/Library/Application Support/TonyStark/Voice"
      whisper="$(find "$voice_dir/whisper" -maxdepth 2 -type d -name 'openai_whisper-*' 2>/dev/null | head -n 1)"
      missing=""
      [ -n "$whisper" ] || missing="the Whisper files (not downloaded)"
      if [ ! -e "$voice_dir/ECAPA.mlpackage" ] && [ ! -e "$voice_dir/ECAPA.mlmodelc" ]; then missing="$missing${missing:+ and }ECAPA.mlpackage (the speaker model; scripts/voice/convert-ecapa.py makes it)"; fi
      if [ -z "$missing" ]; then record "$id" "the voice models are installed in $voice_dir" p "" auto
      else record "$id" "the voice models are installed in $voice_dir" f "missing: $missing" auto; fi
      ;;
    display-size)
      sizes="$(osascript -l JavaScript -e 'ObjC.import("AppKit"); var out = []; var screens = $.NSScreen.screens; for (var i = 0; i < screens.count; i++) { var s = screens.objectAtIndex(i); var n = ObjC.unwrap(s.deviceDescription.objectForKey("NSScreenNumber")); var size = $.CGDisplayScreenSize(n); out.push(ObjC.unwrap(s.localizedName) + ": " + Math.round(size.width) + " x " + Math.round(size.height) + " mm"); } out.join("\n")' 2>&1)" || sizes="could not read the display sizes: $sizes"
      say "  Physical display sizes macOS reports (CGDisplayScreenSize):"; printf '%s\n' "$sizes" | sed 's/^/    /'
      record "$id" "reported display sizes" i "" info "$sizes" "Reported display sizes"
      ;;
    *) record "$id" "unknown check $kind" s "" auto ;;
  esac
}

# The 30-second check before a section that depends on gesture calibration, asked only when a while has passed since the last one.
calibration_recheck() {
  local last age reply recalibrated=0 result
  last="$(lts get "$session" cal_ok_at)"
  age=$(($(now_epoch) - ${last:-0}))
  if [ "$age" -le "$CAL_TTL" ]; then return; fi
  say ""
  say "--- Calibration re-check, about 30 seconds ($(title_of "$cur_sid")) ---"
  say "  It has been $((age / 60)) minutes since calibration was last checked, and you or the camera may have moved."
  say "  Sit where you will sit for this section, point at each corner of your main display and then the centre."
  while :; do
    printf '  Does the cyan target land where you mean, within about 7 percent of the display width? [p = yes, r = no, I will recalibrate, s = skip, q = save and quit] '
    if ! read -r reply; then reply=s; fi
    case "$reply" in
      p|P)
        result=pass; if [ "$recalibrated" = 1 ]; then result=recalibrated; fi
        save_progress calibration "$session" --now "$(now_epoch)" --section "$cur_sid" --result "$result"; return ;;
      r|R)
        say "  Recalibrate now: Setup → Guided setup… (or Setup → Where are your screens… if your screens were placed)."
        read_text "  Press Enter when you are done, then point at the corners again. "
        recalibrated=1 ;;
      s|S|"")
        say "  Skipped. Results in this section are not backed by a re-check; the report says so."
        save_progress calibration "$session" --now "$(now_epoch)" --section "$cur_sid" --result skipped; return ;;
      q|Q) pause_and_exit ;;
      *) say "  Answer p, r, s or q." ;;
    esac
  done
}

close_section() {
  if [ "$cur_open" != 1 ]; then return; fi
  save_progress section-done "$session" --steps "$steps_file" --now "$(now_epoch)" --section "$cur_sid"
  if in_list "$cur_sid" "$CAL_PRODUCERS"; then save_progress cal-fresh "$session" --now "$(now_epoch)"; fi
  cur_open=0
}

# ---- which session ----------------------------------------------------------------------------------------------------
mode=new
if [ "$resume" = 1 ]; then
  any_session=0; if [ -n "$restart_section" ]; then any_session=1; fi
  found="$(find_session "$resume_spec" "$any_session" "$dry")"; rc=$?
  if [ "$rc" -ge 2 ]; then say "Start a fresh run without --resume; damaged session files are left as they are." >&2; exit 1; fi
  [ "$rc" -eq 0 ] || die "There is no unfinished session in $report_dir to resume. Start one without --resume (see --status)."
  session="$found"; mode=resume
else
  found="$(find_session "" 0 "$dry")" || found=""
  if [ -n "$found" ]; then
    existing_left="$(lts left "$found" --steps "$steps_file")"
    say "An unfinished session exists: $found"
    say "  $(lts get "$found" sittings) sitting(s) so far, about ${existing_left%%$'\t'*} minutes left."
    choose "  Resume it, or start a fresh one? [r = resume, n = start fresh, q = quit]" rn n
    if [ "$CHOICE" = r ]; then session="$found"; mode=resume; fi
  fi
fi

prev_core=0; prev_only=""; prev_pending=""
if [ "$mode" = resume ]; then
  sid="$(lts get "$session" id)"
  session_dry="$(lts get "$session" dry)"
  if [ "$session_dry" = 1 ] && [ "$dry" != 1 ]; then dry=1; say "Session $sid is a dry run, so this one is too."; fi
  if [ "$session_dry" != 1 ] && [ "$dry" = 1 ]; then die "Session $sid is a real run; --dry-run cannot resume it."; fi
  prev_core="$(lts get "$session" selection_core)"; prev_only="$(lts get "$session" selection_only)"
  if [ "$app_given" = 0 ]; then stored_app="$(lts get "$session" app)"; if [ -n "$stored_app" ]; then app="$stored_app"; fi; fi
fi

if [ "$dry" != 1 ]; then
  [ "$(uname -s)" = Darwin ] || die "The live test must run on the Mac that has Tony Stark installed. (--dry-run checks the script itself.)"
  [ -d "$app" ] || die "$app is not installed. Open the disk image and drag the app to Applications, or pass --app."
fi

if [ "$mode" = new ]; then
  mkdir -p "$report_dir"
  session="$(lts new --dir "$report_dir" --now "$(now_epoch)" --app "$app" --core "$core" --only="$only" --dry "$dry")" || die "Could not create a session in $report_dir."
  sid="$(lts get "$session" id)"
fi
report="$report_dir/live-test-$sid.md"
last_display=""
if [ "$mode" = resume ]; then last_display="$(lts get "$session" last_display)"; fi

app_identity
sitting_system="$(system_summary)"
sitting_display="$(display_config)"
resumed_flag=0; if [ "$mode" = resume ]; then resumed_flag=1; fi
save_progress sitting-start "$session" --now "$(now_epoch)" --resumed "$resumed_flag" --app="$app" \
  --system="$sitting_system" --display="$sitting_display" --version="$APP_VERSION" --build="$APP_BUILD" --requirement="$APP_REQ"
sitting_open=1

load_plan() {
  RUN=" "
  while IFS=$'\t' read -r p_id _ p_state _; do
    [ -n "$p_id" ] || continue
    if [ "$p_state" != "done" ]; then RUN="$RUN$p_id "; fi
  done < <(lts plan "$session" --steps "$steps_file")
}

if [ "$mode" = new ]; then
  say "Tony Stark live test. Report: $report"
  say "Session: $session"
  say "At each step do what it says, then answer p (pass), f (fail), s (skip) or n (write a note first). Press Enter to skip."
  say "b goes back and changes your previous answer. q (or Ctrl-C) saves your place and quits; --resume carries on later."
  say ""
else
  say "Resuming live test session $sid (sitting $(lts get "$session" sittings)). Report: $report"
  prev_pending="$(lts left "$session" --steps "$steps_file")"
  prev_pending="${prev_pending#*$'\t'}"
  while IFS=$'\t' read -r p_kind p_id p_count p_last; do
    [ -n "$p_kind" ] || continue
    if [ "$p_kind" = INTERRUPTED ]; then
      if [ "$p_count" -gt 0 ]; then say "  \"$(title_of "$p_id")\" was interrupted after $p_count answer$([ "$p_count" = 1 ] || echo s) (last: $p_last). It starts again from its first step so its counts come from one sitting; the old answers are kept in the session file as set aside."
      else say "  Resuming at the start of \"$(title_of "$p_id")\"."; fi
      if [ "$p_id" = "$LAST_SECTION" ]; then say "  The installed app may already be the newer one. Step $LAST_SECTION.old installs the older signed build first, as it always does."; fi
    else say "  The steps of \"$(title_of "$p_id")\" changed since it was done, so it starts again."; fi
  done < <(lts prepare "$session" --steps "$steps_file" --now "$(now_epoch)")

  if [ "$sel_given" = 1 ]; then
    save_progress set-selection "$session" --now "$(now_epoch)" --core "$core" --only="$only"
    say "  The selection for this session is now: $([ "$core" = 1 ] && echo 'core sections')${only:+ sections $only}$([ "$core" = 0 ] && [ -z "$only" ] && echo 'every section')."
  fi

  affected="$(lts affected "$session" --steps "$steps_file" --version="$APP_VERSION" --build="$APP_BUILD" --requirement="$APP_REQ")"
  if [ -n "$affected" ]; then
    say ""
    say "Warning: the installed app is not the one these finished sections were run on (now $APP_VERSION build $APP_BUILD):"
    affected_ids=""
    while IFS=$'\t' read -r a_id a_version a_build a_req; do
      say "  $(title_of "$a_id"): was $a_version build $a_build"
      if [ -n "$a_req" ] && [ -n "$APP_REQ" ] && [ "$(normal_requirement "$a_req")" != "$(normal_requirement "$APP_REQ")" ]; then
        say "    its designated requirement changed too, so permission grants may not carry over"
      fi
      affected_ids="$affected_ids$a_id,"
    done <<< "$affected"
    affected_ids="${affected_ids%,}"
    choose "  Redo them on this build, or keep them and mark them as old-build results? [r = redo, k = keep and mark, q = save and quit]" rk q
    if [ "$CHOICE" = r ]; then
      save_progress reset "$session" --now "$(now_epoch)" --sections "$affected_ids" --reason="the installed app changed to $APP_VERSION build $APP_BUILD"
      say "  Those sections will be redone."
    else
      save_progress mark-stale "$session" --now "$(now_epoch)" --sections "$affected_ids"
      say "  Kept. The report marks those results as from the older build."
    fi
  fi

  if [ -n "$last_display" ] && [ -n "$sitting_display" ] && [ "$last_display" != "$sitting_display" ]; then
    say ""
    say "Note: the display setup changed since the last sitting (was: $last_display; now: $sitting_display)."
    say "  Face and screen results depend on it. Redo any you doubt with --restart-section."
  fi

  if [ -n "$restart_section" ]; then
    save_progress reset "$session" --now "$(now_epoch)" --sections "$restart_section" --reason="redone on request"
    say "Redoing \"$(title_of "$restart_section")\"."
  fi

  if [ "$(lts get "$session" pre_done)" = 1 ]; then
    pre_ts="$(lts get "$session" preflight_ts)"
    if [ -n "$pre_ts" ] && [ $(($(now_epoch) - pre_ts)) -gt "$PREFLIGHT_TTL" ]; then
      say ""
      say "The preflight checks are $((($(now_epoch) - pre_ts) / 3600)) hours old. Running its automatic checks again."
      rerunning=1; cur_sid=pre
      for ((idx = 0; idx < n; idx++)); do
        if [ "${K[$idx]}" = A ] && [ "${F1[$idx]%%.*}" = pre ]; then auto_check "${F1[$idx]}" "${F2[$idx]}"; fi
      done
      rerunning=0; cur_sid=""
    fi
  fi
fi

load_plan
if [ -n "$restart_section" ]; then RUN=" $restart_section "; fi

if [ "$mode" = resume ] && in_list "$LAST_SECTION" "$RUN"; then
  skipped_before=""
  # shellcheck disable=SC2086
  for pending_id in ${prev_pending//,/ }; do
    if [ "$pending_id" != "$LAST_SECTION" ] && ! in_list "$pending_id" "$RUN"; then skipped_before="$skipped_before$pending_id, "; fi
  done
  if [ -n "$skipped_before" ]; then
    say ""
    say "Warning: \"$LAST_SECTION\" replaces the installed app, but these earlier sections of this session are not finished: ${skipped_before%, }."
    say "  Their results would then describe the updated app. It is better to finish them first."
    choose "  [f = finish them first, c = continue to $LAST_SECTION anyway, q = save and quit]" fc q
    if [ "$CHOICE" = f ]; then
      save_progress set-selection "$session" --now "$(now_epoch)" --core "$prev_core" --only="$prev_only"
      load_plan
    fi
  fi
fi

# ---- the walk through the steps ---------------------------------------------------------------------------------------
hist=""; force=""; active=0; rest_skipped=0; auto_done=" "; WENT_BACK=0

go_back() {
  local top="${hist##* }" target_sec previous earlier words
  hist="${hist% *}"
  i="$top"
  target_sec="${SEC[$i]}"
  if [ "$target_sec" != "$cur_sec_idx" ]; then
    cur_sec_idx="$target_sec"; cur_sid="${F1[$target_sec]}"
    save_progress section-open "$session" --now "$(now_epoch)" --section "$cur_sid"
    cur_open=1
  fi
  active=1; rest_skipped=0
  if [ "${K[$i]}" = S ]; then force="$i"; previous="$(lts last-answer "$session" "$cur_sid.depends")"
  else previous="$(lts last-answer "$session" "${F1[$i]}")"; fi
  earlier="not answered"
  if [ -n "$previous" ]; then
    case "${previous%%$'\t'*}" in p) words=pass ;; f) words=fail ;; *) words=skip ;; esac
    earlier="$words"
    if [ -n "${previous#*$'\t'}" ]; then earlier="$words, note: ${previous#*$'\t'}"; fi
  fi
  say ""
  say "  Going back to [${F1[$i]}]. Your earlier answer was: $earlier. Answer it again."
}

ask_step() {
  WENT_BACK=0
  while :; do
    ask "$1"
    if [ "$REPLY_VALUE" != b ]; then return; fi
    if [ -z "$hist" ]; then say "  There is nothing earlier in this sitting to change."; continue; fi
    go_back
    WENT_BACK=1
    return
  done
}

i=0
while [ "$i" -lt "$n" ]; do
  kind="${K[$i]}"
  case "$kind" in
    S)
      if [ "$cur_sec_idx" != "$i" ]; then close_section; fi
      cur_sec_idx="$i"; cur_sid="${F1[$i]}"; minutes="${F2[$i]}"; section_title="${F4[$i]}"; depends="${F5[$i]}"
      if in_list "$cur_sid" "$RUN" || [ "$force" = "$i" ]; then
        force=""
        active=1; rest_skipped=0; cur_open=1
        say ""; say "=== $section_title (about $minutes min)$([ "$depends" != - ] && printf '  [needs %s]' "$depends") ==="
        save_progress section-open "$session" --now "$(now_epoch)" --section "$cur_sid"
        if [ "$depends" != - ]; then
          ask_step "  Is $depends in this build? (p = yes, s = no, skip this section)"
          if [ "$WENT_BACK" = 1 ]; then continue; fi
          record "$cur_sid.depends" "Is $depends in this build?" "$REPLY_VALUE" "" depends
          hist="$hist $i"
          if [ "$REPLY_VALUE" != p ]; then active=0; fi
        fi
      else
        active=0
      fi
      ;;
    C)
      if [ "$active" = 1 ] && [ "$rest_skipped" = 0 ]; then calibration_recheck; fi
      ;;
    A)
      if [ "$active" = 1 ] && [ "$rest_skipped" = 0 ] && ! in_list "${F1[$i]}" "$auto_done"; then
        auto_check "${F1[$i]}" "${F2[$i]}"
        auto_done="$auto_done${F1[$i]} "
      fi
      ;;
    G)
      if [ "$active" = 1 ] && [ "$rest_skipped" = 0 ]; then
        say ""; say "[${F1[$i]}] ${F2[$i]}"
        ask_step "  Continue with this section? [p = yes, anything else skips the rest of it]"
        if [ "$WENT_BACK" = 1 ]; then continue; fi
        if [ "$REPLY_VALUE" = p ]; then record "${F1[$i]}" "${F2[$i]}" p "continued" gate
        else record "${F1[$i]}" "${F2[$i]}" s "the rest of this section was skipped"; rest_skipped=1; fi
        hist="$hist $i"
      fi
      ;;
    T)
      if [ "$active" = 1 ] && [ "$rest_skipped" = 0 ]; then
        say ""; say "[${F1[$i]}] ${F2[$i]}"; say "  You should see: ${F3[$i]}"
        ask_step "  Result? [p/f/s/n]"
        if [ "$WENT_BACK" = 1 ]; then continue; fi
        note=""
        if [ "$REPLY_VALUE" = n ]; then
          read_text "  Note: "; note="$TEXT"
          ask_step "  Result? [p/f/s]"
          if [ "$WENT_BACK" = 1 ]; then continue; fi
        fi
        if [ "$REPLY_VALUE" = f ] && [ -z "$note" ]; then
          read_text "  What did you see instead? "; note="$TEXT"
        fi
        note="$(printf '%s' "$note" | tr '\n|' '  ')"
        case "$REPLY_VALUE" in p|f) ;; *) REPLY_VALUE=s ;; esac
        record "${F1[$i]}" "${F2[$i]}" "$REPLY_VALUE" "$note"
        hist="$hist $i"
      fi
      ;;
  esac
  i=$((i + 1))
done
close_section

# ---- the end ----------------------------------------------------------------------------------------------------------
end_left="$(lts left "$session" --steps "$steps_file")"
if [ -n "${end_left#*$'\t'}" ]; then
  save_progress sitting-end "$session" --now "$(now_epoch)" --outcome paused
  sitting_open=0
  say ""
  say "This sitting is done. About ${end_left%%$'\t'*} minutes are left (${end_left#*$'\t'}). Resume with: $(resume_command)"
  exit 0
fi

save_progress finish "$session" --now "$(now_epoch)"
save_progress sitting-end "$session" --now "$(now_epoch)" --outcome finished
sitting_open=0
timing_log="${LIVE_TEST_TIMING_LOG:-}"
if [ -z "$timing_log" ] && [ "$dry" != 1 ]; then timing_log="$HOME/Library/Logs/TonyStark/timing.log"; fi
paste_back="$(lts report "$session" --steps "$steps_file" --out "$report" --timing-log="$timing_log")" || die "Could not write the report."
say ""
say "======== paste this back ========"
say "$paste_back"
say "================================="
read -r _ fail _ <<< "$(lts counts "$session" --steps "$steps_file")"
[ "$fail" -eq 0 ]
