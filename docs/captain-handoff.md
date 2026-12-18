# Captain handoff

Project record for Tony Stark: goal, history, CI notes, known gaps and the owner-voice investigation. The short working brief for coding agents is [`AGENTS.md`](../AGENTS.md); read it first. Keep both current.

Project lead history: Hark (to 2026-11-28), Capy, then a Devin bot (to 2026-12-18); from 2026-12-19 a regular coding-agent thread with Arav, started from [`docs/agent-handoff-prompt.md`](agent-handoff-prompt.md). Nothing depends on Devin-hosted state any more.

## Goal
A complete, extremely smooth Jarvis-style control system for the Mac, as close to Tony Stark's as possible:
- full gesture vocabulary (see `macos/docs/stark-gestures.md`)
- one-time owner voice enrollment, so only the owner can command it by voice
- gestures and voice as equal native inputs into one fused control system; neither is an add-on
- works on any display, from a 10" notebook to a projector/TV
- smoothness and best-in-class UX for every user are first-class, not polish
- The old Merlin 1D visualizer is gone for good (inspiration only).

## People
- Arav Jain (aravhawk): owner, tests on a MacBook Pro (MacBookPro18,3, M1 Pro), macOS 27.0.1, Xcode with the macOS 27.2 SDK. Local clone `~/Code/tonyStark`.
- Darsh Singh (GitHub AJDSBS, owns this repo; fork of aravhawk/merlin-control): co-builder.

## How Arav wants you to work
- **Fully autonomous.** Don't stop to ask. Decide, write the reasoning in the PR/commit, keep going. Ask only for things only he can do (a live test on his Mac, a signing identity, a judgment about taste).
- **Parallelize** independent workstreams with subagents when speed matters (clear file/module ownership, you integrate and review), without lowering quality.
- **Main is the working branch.** Not in production. Arav pulls main, builds, tests, and edits directly on main. Small fixes can go straight to main; bigger work as PRs into main, merged once CI is green.
- **Short replies.** Bullets, not long docs. Commands in a code block. Few status updates; speak when something changed or you need him.
- When he pastes a build error or crash log: find the root cause, fix it on main, tell him in 2–3 lines what broke and to pull/rebuild.

## Repo layout (main)
- `macos/` Swift 6 package: modules Perception (MediaPipe 1.2.3 hand + face landmarkers via C API), Gestures, Intent, Actions (Accessibility window control), HUD (holographic overlay), Voice (owner enrollment + "Jarvis" wake + grammar), Spatial (screen calibration / pointing), Settings, Diagnostics, plugins, App. Sparkle + notarization scripts.
- Landmark record/replay: `.tslm` files + `tonystark-replay` CLI. CI runs macOS + Linux (portable modules, packaging checks).
- Docs: `docs/live-test.md`, `docs/beta-checklist.md`, `docs/privacy.md`, `docs/release.md`, `macos/docs/*`.

## Build & run on Arav's Mac
```
cd ~/Code/tonyStark && git pull
cd macos
export SIGN_IDENTITY="Apple Development: Gaurav Jain (P39WY8LDW8)"
bash scripts/build-app.sh
rm -rf "/Applications/Tony Stark.app" && ditto "build/Tony Stark.app" "/Applications/Tony Stark.app"   # adjust to build-app.sh's output path
python3 scripts/live-test-auto.py    # unattended lane, no camera needed
bash scripts/live-test.sh            # full manual, ~114 min
bash scripts/live-test.sh --core     # ~46 min
bash scripts/live-test.sh --smoke    # ~30 min
bash scripts/live-test.sh --resume   # after pausing with q / Ctrl-C
```
- `build-app.sh` signs ad hoc by default; `SIGN_IDENTITY` gives a stable designated requirement so camera/mic/Accessibility grants survive rebuilds. Needs Apple Silicon, Xcode CLT `swift`, `python3`; fetches MediaPipe runtime + models.
- With a dev identity, live-test **preflight fails on notarization/Gatekeeper/hardened runtime — expected**. Skip the `update` section (needs two Developer ID builds + test appcast). No GitHub release/DMG exists yet.

## Live test (`macos/scripts/live-test.sh`)
- Unattended lane: `python3 scripts/live-test-auto.py`; see `docs/live-test-automation.md`. It covers full Swift tests, scorecards, packaging/DMG, running-app menu/help/plugin/diagnostics inspection and network sockets.
- Manual: only preflight (`verify-app.sh`) and timing-log collection are automatic; every step waits for p / f / s / n.
- Sections: pre, onboard, point, actions, twohand, access, face, spatial, voice, help, privacy, update (run update last). `--section a,b`, `--list`, `--status`, `--restart-section ID`, `--report`, `b` = back one answer.
- Pause/resume (PR #10): progress saved atomically to `~/TonyStark-live-test/session-<id>.json` (+ `.bak`); warns if the app build changed. Must keep working on bash 3.2.
- `docs/live-test-automation.md` is the physical/manual split source of truth.
- Smoke mode: `--smoke` runs preflight (3 min), setup (8), pointing (6), single-hand actions (8) and two-hand gestures (5). It does not cover voice or release updates. Preview with `--smoke --list`; resume with plain `--resume`.

## History
- Phases 0–7 built as stacked PRs, all merged into main via PR #9 (merge `ee36387`, 2026-11-26). PRs #2–#8 closed as superseded.
- PR #10 (`057e020`): live-test pause/resume.
- PR #14: unattended live-test automation lane (originally run on a Devin Mac; runs on any Mac) (`scripts/live-test-auto.py`).
- PR #15: voice and gesture unified as native inputs — voice runs through the shared plugin-dispatching command executor, hand-driven cursor wins deictic pointing while aiming (mouse takes back over after the hand stops), owner-only spoken surface control ("hands off/on", "show commands"), holographic voice feedback, voice first-class in setup/help/docs. Zoom/rotate are front-app shortcuts, not deictic window operations.
- `32ef938`: LightStats slope math split into explicit loops — Xcode 27.2 SDK timed out type-checking the chained map/reduce. Watch for other long chained expressions with the same error.
- `f824181`: launch crash fix — `Camera.framesSinceLight` started at `Int.max`, `+= 1` overflowed on the first camera frame (EXC_BREAKPOINT in `measureLight`). CI never exercises the real AVFoundation camera path.

## Current state (2026-12-15)
- Gesture + voice unification merged in PR #15. The unattended Mac lane ran green against the PR branch: 26 passed, 0 failed — packaged app, menu/setup owner-voice surface, help, privacy, no-camera behavior. What remains unproven is live camera/mic behavior: manual checks `voice.handtarget`, `voice.controlsurface` and `voice.helpholo` in `macos/scripts/live-test.steps` on Arav's Mac.
- Arav's first real launch crashed (fixed in `f824181`); **expect more real-hardware bugs** — first contact with the real camera, screens, mic.
- Known warning: `VideoFrameSource.swift:53` `tracks(withMediaType:)` deprecated → `loadTracks(withMediaType:)`.

## CI
- Keep `.github/workflows/macos.yml`: in addition to the Linux Swift tests and scorecards, it runs the macOS Swift tests with real tracker fixtures. `packaging.yml` checks the app bundle, signatures and disk image; it doesn't run those tests.
- Both macOS CI jobs use GitHub's `xcode-27` runner with Xcode 27.2 explicitly selected and the macOS 27.2 SDK checked before building. The tag/manual release workflow is separate.
- On `5c66bca`, GitHub Actions blocked all four jobs before any steps ran, citing failed account payments or a spending limit. All four passed when [Swift](https://github.com/AJDSBS/tonyStark/actions/runs/46173039618/attempts/2) and [Packaging](https://github.com/AJDSBS/tonyStark/actions/runs/46173039653/attempts/2) were rerun after the hold cleared.

## Known gaps (Phase 7 simulation, CPU only)
- **Voice owner FRR 25.5% (target 3%) — weakest area.** Impostor FAR 0.17% (target 1%, met). Earlier: loudspeaker replay accepted ~61%; "Jarvis" misheard as "Jervis/Darvish" ~1/3 of the time.
- Motion-to-cursor p50/p95 12/26 ms (gate ≤20/≤40). Gesture correctness 0.991. HUD angular error p50/p95 4.3%/14.5%. Packaging 149 checks, 0 failed.
- Unproven on real hardware: AppKit multi-screen, real camera (0.15 s face-age limit may stall screen calibration), real voices/rooms, Neural Engine/GPU performance, replay attack, projector near the seat (~5° median error, documented calibration limit).

### Owner-voice FRR investigation

Reproduced the shipped ECAPA baseline with the repository corpus generator and CPU embedding script in Docker (`swift:6.0-noble`), then scored with `tonystark-bench --suite voice`. Seed 1 passed all 37 CI voice gates; the CI maximum of 34% FRR is not the 3% target. The numbers below count first-attempt speaker decisions, except the last column, which includes the audio replay detector (no face).

| Baseline | Owner rejects (FRR) | Raw impostor accepts | Hard-impostor accepts | Speaker-only replay accepts | Replay accepts with detector |
| --- | ---: | ---: | ---: | ---: | ---: |
| Seed 1 | 12/72 (16.7%) | 9/396 (2.27%) | 9/27 | 11/18 | 3/18 |
| Seeds 10–12 | 55/216 (25.5%) | 2/1,188 (0.17%) | 20/81 | 18/54 | 5/54 |
| Holdout, seeds 100–103 | 60/288 (20.8%) | 11/1,152 (0.95%) | 27/108 | 26/72 | 3/72 |

- **SNR, seeds 10–12:** <12 dB: 28/46 rejected; 12–21 dB: 14/78; ≥22 dB: 5/59; clean: 8/33. Seed 1 also missed 6/20 clean clips, versus 3/14 below 12 dB. Noise matters, but does not explain all misses.
- **Speech duration, seeds 10–12:** <1.5 s: 20/47 rejected; 1.5–<2.25 s: 34/155; ≥2.25 s: 1/14. These are observed associations, not controlled effects.
- **Per owner (24 commands each):** seed 10: 2, 11, 1 misses; seed 11: 3, 9, 8; seed 12: 4, 10, 7 (owner indices 0–2). Seed 1: 9, 3, 0. On seed 1, lowering the threshold enough to reject only 2/72 owner commands increased raw impostor accepts from 9 to 19.
- **Holdout misses:** by SNR in the same order: 26/61, 15/92, 7/82, 12/53; by duration: 21/49, 36/218, 3/21. Per-owner misses (24 commands each): seed 100: 17/5/11; 101: 7/5/1; 102: 1/2/3; 103: 4/4/0.

Candidates were selected on seeds 4–7, then frozen before scoring seeds 10–12 and a new Piper-only holdout (100–103). The holdout's 12 owner and 96 impostor identities did not overlap the corresponding identities from seeds 0–12 or one another across holdout seeds. It is still synthetic, not a separate TTS model or a live Mac test. Candidate speaker scores are offline; the shipped Swift replay detector is applied unchanged.

| Frozen candidate | Corpus | Owner rejects (FRR) | Raw impostor accepts | Hard-impostor accepts | Speaker-only replay accepts | Replay accepts with detector |
| --- | --- | ---: | ---: | ---: | ---: | ---: |
| Mixed standard and command-like prompts | 10–12 | 73/216 (33.8%) | 1/1,188 | 13/81 | 15/54 | 5/54 |
| Mixed standard and command-like prompts | Holdout | 84/288 (29.2%) | 3/1,152 | 24/108 | 14/72 | 1/72 |
| Multi-condition enrollment | 10–12 | 80/216 (37.0%) | 1/1,188 | 15/81 | 13/54 | 4/54 |
| Multi-condition enrollment | Holdout | 90/288 (31.3%) | 2/1,152 | 18/108 | 21/72 | 2/72 |
| Multi-condition enrollment and recalibration | 10–12 | 65/216 (30.1%) | 2/1,188 | 16/81 | 12/54 | 4/54 |
| Multi-condition enrollment and recalibration | Holdout | 79/288 (27.4%) | 4/1,152 | 19/108 | 23/72 | 3/72 |
| ECAPA + CAM++, multi-condition | 10–12 | 70/216 (32.4%) | **4/1,188** | 14/81 | 10/54 | 3/54 |
| ECAPA + CAM++, multi-condition | Holdout | 58/288 (20.1%) | 10/1,152 | 19/108 | 19/72 | 2/72 |
| ECAPA + ResNet34-LM, mixed prompts | 10–12 | 53/216 (24.5%) | 2/1,188 | 13/81 | 13/54 | 4/54 |
| ECAPA + ResNet34-LM, mixed prompts | Holdout | 64/288 (22.2%) | 7/1,152 | 18/108 | 18/72 | 2/72 |

The threshold-only and scoring-only searches both selected the shipped settings under the development guardrails. The mixed-prompt candidates used ten phrases (five standard, five command-like); the multi-condition candidates used twenty clips and modeled different environments, not the current ten-phrase onboarding. Benchmark templates bypass the live enrollment acceptance checks. Any future enrollment proposal must pass the existing quality, replay and separation checks in `EnrollmentSession` using recordings the app can actually collect.

**Decision: no Swift change.** No candidate met ≤3% FRR; the smallest regression-set FRR was 24.5% and that candidate worsened the holdout FRR. The lowest holdout FRR was 20.1% and that candidate doubled raw impostor accepts on seeds 10–12. Keep the current verifier and the acceptance criteria. Next, collect consented, labeled wake-plus-command and enrollment recordings from real Macs across speakers and conditions, then validate a stronger model or enrollment design on a fresh speaker-disjoint split before changing the app.

#### Follow-up: recording quality, waveform augmentation, denoising and retries

The first round's multi-condition experiment used separately synthesized enrollment takes, not augmented copies of the same recording. Its score calibration did not use test-utterance quality, and it did not test denoising. This round tested all three with ECAPA, selecting on seeds 4–7 with no increase in raw impostor, hard-impostor or either replay accept count. Eight configurations were frozen before scoring on seeds 10–12 and the same speaker-disjoint holdout; the holdout was not used to choose their settings.

- **Quality-aware calibration (QMF):** Adjust the normalized score with bounded SNR and voiced-duration terms using the same estimates as Swift's `SignalQuality`, not the corpus's injected SNR.
- **Augmentation:** Mix the original enrollment centroid equally with a centroid from pink noise, reverb, and combined noise/reverb copies of the ten accepted recordings, or take the maximum normalized score over four condition centroids and calibrate that joint score against the cohort. The recordings can be augmented while in memory; the app currently discards each recording by default and would not need to persist audio.
- **Denoising:** Try spectral subtraction on test clips below estimated SNR gates of 15, 20 and 25 dB, taking the noise profile from pre-speech audio. The experiment used the benchmark's known speech boundaries; live VAD and pre-roll behavior were not tested. Replay detection still used unmodified audio.
- **Retry estimate:** For an eligible near miss within the shipped 0.8 score band, average with the next same-owner clip using the shipped quality weights and apply the same threshold. This models the speaker check with one retry, assuming the owner is present and speech is recognized as transcribed. It excludes risky commands and audio flagged as replay, but is not an end-to-end pipeline or live Mac FRR; retry impostor acceptance was not measured.

Each result is **first-attempt FRR / modeled two-attempt FRR**, then raw impostor, hard-impostor and replay accept counts. For seeds 10–12 the denominators are 216 owner, 1,188 impostor, 81 hard-impostor and 54 replay trials; for the holdout they are 288, 1,152, 108 and 72. Replay counts are speaker-only / with detector.

| Frozen configuration | 10–12 FRR (%) | Impostor | Hard | Replay | Holdout FRR (%) | Impostor | Hard | Replay |
| --- | ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |
| Shipped ECAPA | 25.5 / 20.4 | 2 | 20 | 18 / 5 | 20.8 / 16.0 | 11 | 27 | 26 / 3 |
| QMF | 25.0 / 20.4 | 3 | 17 | 18 / 5 | 20.1 / 13.9 | 12 | 26 | 26 / 3 |
| Denoise | 24.1 / 19.4 | 2 | 20 | 19 / 5 | 20.8 / 14.9 | 11 | 28 | 26 / 3 |
| Denoise + QMF | 24.5 / 19.0 | 3 | 17 | 18 / 5 | 20.8 / 14.6 | 12 | 25 | 26 / 3 |
| Augmented centroid | 30.6 / 22.2 | 2 | 16 | 18 / 5 | 21.5 / 17.4 | 7 | 23 | 26 / 3 |
| Maximum over condition centroids | 39.4 / 27.3 | 2 | 15 | 15 / 4 | 32.3 / 24.3 | 4 | 20 | 22 / 2 |
| Augmented centroid + QMF | 29.6 / 19.4 | 2 | 18 | 16 / 4 | 24.7 / 18.4 | 6 | 24 | 23 / 3 |
| Augmented centroid + denoise | 30.6 / 22.2 | 2 | 16 | 18 / 5 | 22.2 / 18.4 | 6 | 22 | 26 / 3 |
| Augmented centroid + denoise + QMF | 27.3 / 18.1 | 3 | 21 | 18 / 5 | 24.0 / 16.3 | 5 | 24 | 32 / 5 |

**Decision unchanged.** No configuration reached 3% on either set, even under the modeled retry. Denoising recovered three first-attempt owner commands on seeds 10–12 at the cost of one more speaker-only replay accept there and one more hard-impostor accept on the holdout. QMF took two fewer holdout misses at the cost of one additional raw impostor accept on each set. Neither justifies shipping a Swift change.

## Priorities
1. Support Arav's live test: fix whatever he reports, fast.
2. Prove the unified gesture + voice path on real hardware: hand-targeted deictics, palm/fist confirmation, owner-only "hands off/on", shared plugin execution and holographic voice feedback.
3. Owner-voice FRR down to ≤3% without raising FAR.
4. `--smoke` is available but not yet verified in a Mac live run. The unattended lane now runs on Arav's Mac (or by the agent there); Devin Macs are gone.
5. CI Xcode pinned to 27.2 in both macOS jobs ([PR #11](https://github.com/AJDSBS/tonyStark/pull/11)); `.github/workflows/macos.yml` stays (it runs tests the packaging workflow does not).
6. Developer ID signing + notarization + first DMG/appcast when he's ready to ship.
