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

## Run it

```sh
cd macos
bash scripts/live-test.sh --list         # the sections, their time boxes and which phase each needs
bash scripts/live-test.sh --core         # about 46 minutes: the things only a Mac can prove
bash scripts/live-test.sh                # everything, about 108 minutes
bash scripts/live-test.sh --section voice,spatial   # pick sections
```

For each step it prints what to do and what you should see. Answer **p** (pass), **f** (fail; it asks what you saw), **s** or Enter (skip) or **n** to attach a note first. Notes are where measured numbers go (counts such as "27 of 30", refresh rates, how long a step took).

The report lands in `~/TonyStark-live-test/live-test-<timestamp>.md`. At the end the script prints a block that starts with a one-line result and ends with latency numbers; paste that block back. The full report has the detail, the `verify-app.sh` output and the display sizes macOS reported.

## Skipping what the build does not have

The phases land separately, so a build may not have all of them. Two mechanisms keep the session honest:

- A section marked **Needs Phase N** asks first whether that phase is in the build and skips itself if not. `onboard` and `access` need Phase 2, `voice` needs Phase 3, `face` and `spatial` need Phase 4.
- Inside `spatial` and `voice` a **gate** step (`spatial.wired`, `voice.wired`) asks whether the thing the next steps need can actually be reached from the app: the screen calibration flow, or voice enrollment. Answer anything but **p** and the rest of that section is recorded as skipped. As of the phase branches, the app window did not yet reach either, so expect to skip there until they are wired in. The library and the simulation exist; this session is what tells you whether a person can use them.

Automatic checks that depend on the build record an informational line instead of a failure when the thing is not expected yet. The face model is optional until Phase 4 is in the build; the hand model is always required.

## Section order and why

The order puts what is cheapest and most informative first, and the section that replaces the app last.

| # | Section | Minutes | Tier | What it proves |
| --- | --- | ---: | --- | --- |
| 1 | `pre` Preflight | 3 | core | The installed app is signed with the stable requirement, hardened, notarized, passes Gatekeeper, and has its bundled models. Starts the timing log. |
| 2 | `onboard` Setup, calibration, personal gestures | 8 | core | Setup time, the permission flow, calibration accuracy, retry on a bad capture, pose enrollment. **Needs Phase 2.** |
| 3 | `point` Pointing, hold, smoothness | 6 | core | Cursor feel at 60 and 120 Hz, target hold, release, hand loss, Esc, latency overlay. |
| 4 | `actions` Click, scroll, minimize, grab | 8 | core | Every single-hand command, and 30-second negative tests (typing, mouse, waving, scratching). |
| 5 | `twohand` Two-hand and Mission Control | 5 | core | Tab and window close, double clap, fist and palm sequences, Esc. |
| 6 | `access` Accessibility menu and lighting | 6 | full | Steady the cursor, hold time, dwell, one-handed mode, reduce motion, persistence, dim and backlit rooms. **Needs Phase 2.** |
| 7 | `face` Face tracking and viewing-angle HUD | 8 | full | HUD scales with distance, iris depth at 0.5 to 2 m, glasses, face lost, CPU cost, and the physical display sizes macOS reports. **Needs Phase 4.** |
| 8 | `spatial` Screen model, ray pointing, air trackpad | 18 | full | Calibration of a laptop and monitor, chair moves, TV and projector, mode switch without a jump, hysteresis, a knocked webcam, multi-monitor. **Needs Phase 4.** |
| 9 | `voice` Voice: Jarvis, owner lock, guests | 30 | full | Microphone prompt, enrollment, wake word, near-miss words, chatter, face presence, owner and impostor rates, replay, guest, risky commands, "move this window there", latency, power. **Needs Phase 3.** |
| 10 | `privacy` Privacy and diagnostics | 6 | core | No network connections, the report shows only numbers, a forced crash is recorded, nothing is sent. |
| 11 | `update` Updates and permission continuity | 10 | core | Sparkle old-to-new, grants survive, same designated requirement, voice enrollment survives, the second-launch automatic-check question. |

The gesture sections come before voice and screens because they share one calibration. Privacy comes after everything so the network check covers a long session. Update is last because it replaces the installed app. The times add up to about 108 minutes; they assume the setup in "Before you start" is ready, and the voice section is the one most likely to run long.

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
| 3: voice | Owner wake recall 0.949 with a modelled recognizer and 0.792 with real Whisper transcripts. Owner false reject 0.315 including "say that again" (target 0.03, missed). Impostor false accept 0.0076 pooled (target 0.01). End-to-end command success 0.500 modelled and 0.329 with real Whisper, against a gate of 0.48. Latency p50 272 ms, p95 349 ms with a modelled transcript delay. |

Be ready for the voice numbers to come out below the targets: the simulation itself missed the owner false-reject target, and real Whisper on CPU was slower than the modelled recognizer. A real result is worth more than a pass.

## Names that may change at integration

The steps use the names in the phase branches: the **Accessibility** menu with *Steady the cursor* (Off, Automatic (notice a tremor), Always, for a strong tremor) and *Gesture hold time*, wake word "Jarvis", guest mode, the confirm gesture, "move this window there", the face HUD, air-trackpad mode. Three of them are not yet reachable from the app window at the time of writing: the new onboarding steps, the screen calibration flow, and voice enrollment. The steps say so and gate on it. When a phase lands under a different menu or step name, update `macos/scripts/live-test.steps`; the format is documented at the top of that file, and a test checks that every record is well formed and that no step is a placeholder.

## Things this session cannot decide for you

- Whether the strict hardened-runtime entitlements are enough: if the app fails to launch or loads no tracker, the cause is in the table in `docs/release.md`; relax exactly one entitlement and rebuild.
- Real notarization needs your Developer ID and secrets; the preflight shows its result for the build you installed.
- Whether voice should be on by default for a first release: the sim missed its owner-recognition target, so that decision belongs to whoever reads the live numbers.
