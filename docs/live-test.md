# Live test: one hands-on Mac session

Simulation and CI cannot see a camera, a notary service, a TCC prompt or a real display. This is the single session that checks those. It is a script, `macos/scripts/live-test.sh`, that runs the automatic checks, tells you what to do at each step with the result you should see, records pass, fail or skip with your notes, and prints a summary to paste back.

## Before you start

- A Mac with Apple Silicon, macOS 14 or later, the built-in camera, and (for the full session) an external monitor and ideally a TV or projector across the room.
- The **release build** from the draft release: `TonyStark-<version>.dmg`. Check it: `shasum -a 256 -c SHA256SUMS.txt`.
- For the update section: the **previous** signed build too, so you can update from old to new. If this is the first release there is no older build; build two versions locally, with different `BUILD_NUMBER`, signed by the same identity, publish the newer one to a test appcast, and skip that section otherwise.
- For the voice section: the Whisper files and the speaker model installed (the section checks this itself), a second person for the impostor and guest steps (ideally someone with a similar voice), and a phone for recorded playback.
- For the privacy section: `sudo` for `nettop` and Terminal.
- Install nothing else. Do not use another user's account.

Clone or download the repository on that Mac; the script is plain bash and needs only Python 3 (already on macOS with the Command Line Tools).

## Run the unattended lane first

On macOS, run `python3 scripts/live-test-auto.py` before spending human camera time. It covers the build/package, headless app-path tests, simulation scorecards, running-app menu/help/plugin/diagnostics inspection and network-socket evidence. [live-test-automation](live-test-automation.md) explains exactly what remains manual; investigate any automated failure before this hands-on pass.

## Run it

```sh
cd macos
bash scripts/live-test.sh --list         # the sections, their time boxes and which phase each needs
bash scripts/live-test.sh --smoke        # 30 minutes: preflight, setup, pointing, one- and two-hand gestures
bash scripts/live-test.sh --core         # 46 minutes: the things only a Mac can prove
bash scripts/live-test.sh                # everything, 114 minutes
bash scripts/live-test.sh --section voice,spatial   # pick sections
```

Use `--smoke --list` to preview the smoke sections. Smoke mode does not test voice, screen calibration beyond guided setup, or release updates. Use a full run or pick the sections you need for broader coverage; `--smoke` cannot be combined with `--section` or `--core`.

For each step it prints what to do and what you should see. Answer **p** (pass), **f** (fail; it asks what you saw), **s** or Enter (skip), **n** to attach a note first, **b** to go back and change the previous answer, or **q** to save your place and quit. Notes are where measured numbers go (counts such as "27 of 30", refresh rates, how long a step took).

The script saves after every answer, so you can stop whenever you like; see "Pausing and resuming" below. The report lands in `~/TonyStark-live-test/live-test-<id>.md`, where `<id>` is the start time of the session (the same id names `session-<id>.json` beside it, which holds the progress). It is written when the last step is answered, or any time with `--report`. At the end the script prints a block that starts with a one-line result and ends with latency numbers; paste that block back. The full report has the detail, the `verify-app.sh` output, the display sizes macOS reported and the time of each sitting.

## Pausing and resuming

The full session is about two hours, so it is built to be done in several sittings without losing accuracy.

- **Pause anywhere.** Answer **q** at any prompt, or press Ctrl-C, and the script saves, prints the command to resume with and how many minutes are left, and exits with status 0. Nothing is lost between answers: progress goes to `~/TonyStark-live-test/session-<id>.json` after every answer (step, result, note, time, app version, build and designated requirement, macOS version, display setup), written atomically with the previous copy kept as `.bak`.
- **Resume.** `--resume` continues the newest unfinished session, `--resume ID` (or a file path) a named one. `--status` lists what is done and left in minutes, `--list --resume` adds that to the section list, and `--restart-section ID` redoes one section. A new run without `--resume` asks whether to resume the unfinished session or start fresh (the old one is kept). A plain `--resume` keeps the current section selection, including a smoke run's selection; passing `--smoke`, `--core` or `--section` on resume replaces it. `--app`, `--report-dir` and `--dry-run` work with smoke mode too.
- **A section is never resumed mid-way.** A count such as "27 of 30" has to come from one sitting, so an interrupted section starts again from its first step. The answers it had are kept in the session file as set aside and do not reach the report.
- **A changed app is noticed.** If the installed version, build or designated requirement differs from the one the finished sections ran on, the script warns and offers to redo them or keep them. Kept results are marked as old-build results in the report and in its summary.
- **Calibration is re-checked.** Before `point`, `actions`, `twohand`, `access`, `face`, `spatial` and voice's confirm-gesture steps, if more than 15 minutes have passed since calibration was last checked (a pause always exceeds that), you point at the corners of your main display for about 30 seconds and answer **p**, **r** (recalibrate, then check again) or **s** (skip; the report says the section has no re-check). Each re-check is listed in the report. These 30 seconds are not in the section minutes.
- **Old preflight is refreshed.** If the preflight's automatic checks are more than 24 hours old, a resume runs them again and the report marks them as re-run.
- **Order is protected.** `update` stays last because it replaces the app, and `privacy` stays late. Resuming into `update` while earlier sections of the session are unfinished warns and offers to finish them first.
- **Latency uses this session only.** The numbers at the end come from the timing-log windows recorded while this session's finished sections were open, across all sittings, never from older lines in the log (and not from sections kept from an older build).
- **One report.** The report merges every sitting, with the start and end of each, and ends with the same summary block as a single sitting would.
- **Damaged session file.** If `session-<id>.json` cannot be read, the script uses its `.bak` copy when that is good (the last answer may need repeating). Otherwise it names the file, leaves it alone and carries on without it; start a fresh run.

## Skipping what the build does not have

The phases land separately, so a build may not have all of them. Two mechanisms keep the session honest:

- A section marked **Needs Phase N** asks first whether that phase is in the build and skips itself if not. `onboard` and `access` need Phase 2, `voice` needs Phase 3, `face` and `spatial` need Phase 4.
- Inside `spatial` and `voice` a **gate** step (`spatial.wired`, `voice.wired`) asks whether the thing the next steps need can actually be reached from the app: the screen calibration flow, or voice enrollment. Answer anything but **p** and the rest of that section is recorded as skipped. Phase 7 wired both into the app (guided setup and the Setup menu reach screen calibration; Voice → Set up voice… reaches enrollment), so expect to pass these gates. They stay as a guard: a build that lost the wiring skips the section instead of failing every step in it.

Automatic checks that depend on the build record an informational line instead of a failure when the thing is not expected yet. The face model is optional until Phase 4 is in the build; the hand model is always required.

## Section order and why

The order puts what is cheapest and most informative first, and the section that replaces the app last.

| # | Section | Minutes | Tier | What it proves |
| --- | --- | ---: | --- | --- |
| 1 | `pre` Preflight | 3 | core | The installed app is signed with the stable requirement, hardened, notarized, passes Gatekeeper, and has its bundled models. Starts the timing log. |
| 2 | `onboard` Setup, calibration, personal gestures | 8 | core | The guided setup card that opens first, setup time, the permission flow, calibration accuracy, retry on a bad capture, pose enrollment, the practice click, and the four-target fallback. **Needs Phase 2.** |
| 3 | `point` Pointing, hold, smoothness | 6 | core | Cursor feel at 60 and 120 Hz, target hold, release, hand loss, Esc, latency overlay. |
| 4 | `actions` Click, scroll, minimize, grab | 8 | core | Every single-hand command, and 30-second negative tests (typing, mouse, waving, scratching). |
| 5 | `twohand` Two-hand and Mission Control | 5 | core | Tab and window close, double clap, fist and palm sequences, Esc. |
| 6 | `access` Accessibility menu and lighting | 6 | full | Steady the cursor, hold time, dwell, one-handed mode, reduce motion, persistence, dim and backlit rooms. **Needs Phase 2.** |
| 7 | `face` Face tracking and viewing-angle HUD | 8 | full | HUD scales with distance, iris depth at 0.5 to 2 m, glasses, face lost, CPU cost, and the physical display sizes macOS reports. **Needs Phase 4.** |
| 8 | `spatial` Screen model, ray pointing, air trackpad | 18 | full | "Where are your screens" for a laptop and monitor, chair moves, TV and projector, mode switch without a jump, hysteresis, a knocked webcam and the recalibration hint, the aim check, the pointing choice, multi-monitor. **Needs Phase 4.** |
| 9 | `voice` Voice: Jarvis, owner lock, guests | 30 | full | Microphone prompt, enrollment, wake word, near-miss words, chatter, face presence, owner and impostor rates, replay, guest, risky commands answered with the confirm gesture, hand-targeted deictics, "hands off/on", unified help, latency, power. **Needs Phase 3.** |
| 10 | `help` Help, radial menu and plugins | 6 | full | The Help window, the radial menu's Help and plugin wedges, a plugin allowed and run from the radial menu and by voice. |
| 11 | `privacy` Privacy and diagnostics | 6 | core | No network connections, the report shows only numbers, a forced crash is recorded, nothing is sent. |
| 12 | `update` Updates and permission continuity | 10 | core | Sparkle old-to-new, grants survive, same designated requirement, voice enrollment survives, the second-launch automatic-check question. |

The gesture sections come before voice and screens because they share one calibration. Privacy comes after everything so the network check covers a long session. Update is last because it replaces the installed app. The times add up to what `--list` prints: About 114 minutes for everything, 46 for `--core`. They assume the setup in "Before you start" is ready, and the voice section is the one most likely to run long.

## Pass criteria that are numbers

These are the live equivalents of the simulation thresholds. Each step lists its own criterion; the ones people ask about most are:

| Check | Criterion |
| --- | --- |
| Setup from first launch to ready, with permission dialogs | 3 minutes or less |
| Pointing accuracy at the corners and centre | within about 7 percent of display width, 3 percent on average |
| Cursor motion-to-action | p50 40 ms or less, p95 80 ms or less on this Mac (the script reports medians and worst windows from the timing log) |
| HUD ring when the distance doubles | grows between 1.4 and 2.7 times, never below 10 pt |
| Pointing after moving the chair 30 cm | median miss 1.5 degrees or less, no corner worse than 5 degrees |
| Air-trackpad targets | 8 of 10 within 1 degree inside 2 seconds |
| Reported physical display width | within 5 percent of measured |
| Wake word | 9 of 10 |
| Near-miss words ("Travis", "Jarvik") | none treated as the wake word |
| Owner commands | 9 of 10 |
| Command accuracy | 27 of 30 on the first try |
| Impostor or recorded-playback commands | 0 of 20 and 0 of 10 run |
| Voice latency | p95 400 ms or less, from the screen recording |
| Unintended commands in the negative tests | none |
| Network connections | none (`nettop`) |
| After an update | no new permission prompt; same designated requirement; enrolled voice still works |

## Simulation baselines

Many steps quote what the phase's simulation measured, written as "sim". They tell you what a perfect-world run looks like, so a live number far worse than the sim is information, and one better than the sim usually means real people are less awkward than the synthetic ones. They are not promises about real hardware. The numbers come from the pull request descriptions of Phase 2 (#3), Phase 4 (#5) and Phase 3 (#6):

| Phase | What the sim measured |
| --- | --- |
| 2: universal UX | Setup p95 89 s with dialogs, 48 s without. Motion-to-cursor p50 24 ms, p95 46 ms. Aim error mean 2.9 percent of display width, p95 6.8. 0.75 stray commands per hour. 86 percent of gestures recognized. Poor light 91 percent with compensation, 72 without. Tremor jitter 3.2 px stabilized against 7.8 px. |
| 4: any screen | 59 of 60 calibrations solved. After chair moves: p50 0.61 degrees, p95 4.16, against 8.61 and 36.5 with the Phase 2 mapping. Cursor jump at a mode change p95 59 pt, worst 557 pt. Trackpad p50 0.18 degrees on the TV and 0.29 on the projector. Face tracking adds 1.1 ms p50 and 5.1 ms p95 to hand latency. The projector near the screen in ray mode misses by about 5 degrees (a known gap). |
| 3: voice | Owner wake recall 0.949 with a modelled recognizer and 0.792 with real Whisper transcripts. Owner false reject 0.315 including "say that again" (target 0.03, missed). Impostor false accept 0.0076 pooled (target 0.01). End-to-end command success 0.500 modelled and 0.329 with real Whisper, against a gate of 0.48. Latency p50 272 ms, p95 349 ms with a modelled transcript delay. Phase 7 added a replay detector, a lip-sync check, retry averaging and a phonetic wake matcher: a loudspeaker replay is accepted by voice alone 0.167 on the CI seed (was 0.611), 0.093 pooled on fresh seeds; with the owner's face in view 0.056 executed on the CI seed, 0 on fresh seeds. Speaker verification is unchanged from Phase 3 (pooled FRR 0.255, FAR 0.0017 on fresh seeds 10 to 12; a fused ECAPA + CAM++ model lowered FRR on the seen seeds but failed the CI seed's FAR gate, so it was not shipped). |

Be ready for the voice numbers to come out below the targets: the simulation itself missed the owner false-reject target, and real Whisper on CPU was slower than the modelled recognizer. A real result is worth more than a pass.

## Names that may change at integration

The steps use the names in the phase branches: the **Accessibility** menu with *Steady the cursor* (Off, Automatic (notice a tremor), Always, for a strong tremor) and *Gesture hold time*, wake word "Jarvis", guest mode, the confirm gesture, "move this window there", the face HUD, air-trackpad mode. Phase 7 made all of them reachable. Where to find each in the running app:

| What | Where |
| --- | --- |
| Guided setup (camera, show your hand, circles, pose enrollment, practice click, window control) | Opens by itself on a first launch with no calibration; otherwise Setup → Guided setup… |
| Where are your screens (screen model for ray pointing) | Starts by itself after guided setup when your face was seen; otherwise Setup → Where are your screens… |
| Aim check | Setup → Check my aim |
| Spatial or four-point pointing | Setup → Pointing; the old four-target calibration is Setup → Four-target calibration (fallback)… |
| Confirm gesture for risky voice commands | An open palm held 0.6 s confirms, a fist held 0.45 s declines; Return and Esc still work (Voice menu) |
| Gesture, voice and plugin help | Help → Gestures, voice and plugins, the Help wedge of the radial menu, or "Jarvis, show commands" |
| Voice control of the hand surface | "Jarvis, hands off" pauses gesture control; "Jarvis, hands on" resumes it after the normal readiness checks |
| Plugin commands | Radial menu wedges, and voice phrases such as "say hello" once the plugin's permission is allowed |

When a phase lands under a different menu or step name, update `macos/scripts/live-test.steps`; the format is documented at the top of that file (including the `C` records that place the calibration re-checks), and a test checks that every record is well formed, that no step is a placeholder, and that `update` stays last.

## What only this session can prove about the wiring

The headless tests (`AppPathEndToEndTests` and `VoiceGestureFusionTests`) drive the same `AppComposition` the app builds with simulated sensors: onboarding, "where are your screens", ray pointing, a palm click, a voice confirm answered by hand, and a spoken "this" resolving to the hand-driven cursor ahead of the mouse. They cannot tell you that the AppKit windows draw and take clicks, that the camera reaches the session at the right rate, that the Mac's real display sizes and the camera's field of view calibrate well, that the face and hand trackers agree on timing, that "hands off/on" feels right as a control-surface command, or that the palm and fist hold times feel right with a real hand. Those are the steps in `onboard`, `spatial`, `voice.risky`, `voice.handtarget`, `voice.controlsurface` and `help`.

## Things this session cannot decide for you

- Whether the strict hardened-runtime entitlements are enough: if the app fails to launch or loads no tracker, the cause is in the table in `docs/release.md`; relax exactly one entitlement and rebuild.
- Real notarization needs your Developer ID and secrets; the preflight shows its result for the build you installed.
- Whether voice should be on by default for a first release: the sim missed its owner-recognition target, so that decision belongs to whoever reads the live numbers.
