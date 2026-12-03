# Captain handoff (from Hark, 2026-11-28)

You are the **captain** for Tony Stark. Arav (GitHub aravhawk) now works with you directly in this Capy thread; Hark is stepping out. Keep this file current as the project's standing brief.

## Goal
A complete, extremely smooth Jarvis-style control system for the Mac, as close to Tony Stark's as possible:
- full gesture vocabulary (see `macos/docs/stark-gestures.md`)
- one-time owner voice enrollment, so only the owner can command it by voice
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
bash scripts/live-test.sh            # full, ~114 min
bash scripts/live-test.sh --core     # ~46 min
bash scripts/live-test.sh --resume   # after pausing with q / Ctrl-C
```
- `build-app.sh` signs ad hoc by default; `SIGN_IDENTITY` gives a stable designated requirement so camera/mic/Accessibility grants survive rebuilds. Needs Apple Silicon, Xcode CLT `swift`, `python3`; fetches MediaPipe runtime + models.
- With a dev identity, live-test **preflight fails on notarization/Gatekeeper/hardened runtime — expected**. Skip the `update` section (needs two Developer ID builds + test appcast). No GitHub release/DMG exists yet.

## Live test (`macos/scripts/live-test.sh`)
- Manual: only preflight (`verify-app.sh`) and timing-log collection are automatic; every step waits for p / f / s / n.
- Sections: pre, onboard, point, actions, twohand, access, face, spatial, voice, help, privacy, update (run update last). `--section a,b`, `--list`, `--status`, `--restart-section ID`, `--report`, `b` = back one answer.
- Pause/resume (PR #10): progress saved atomically to `~/TonyStark-live-test/session-<id>.json` (+ `.bak`); warns if the app build changed. Must keep working on bash 3.2.
- Open offer to Arav: a ~30-minute smoke-test mode. Not built yet.

## History
- Phases 0–7 built as stacked PRs, all merged into main via PR #9 (merge `ee36387`, 2026-11-26). PRs #2–#8 closed as superseded.
- PR #10 (`057e020`): live-test pause/resume.
- `32ef938`: LightStats slope math split into explicit loops — Xcode 27.2 SDK timed out type-checking the chained map/reduce. Watch for other long chained expressions with the same error.
- `f824181`: launch crash fix — `Camera.framesSinceLight` started at `Int.max`, `+= 1` overflowed on the first camera frame (EXC_BREAKPOINT in `measureLight`). CI never exercises the real AVFoundation camera path.

## Current state (2026-11-28 noon CT)
- Arav's first real launch crashed (fixed in `f824181`); he's about to pull, rebuild, and start the live test. **Expect more real-hardware bugs** — first contact with the real camera, screens, mic.
- Known warning: `VideoFrameSource.swift:53` `tracks(withMediaType:)` deprecated → `loadTracks(withMediaType:)`.

## CI
- Keep `.github/workflows/macos.yml`: in addition to the Linux Swift tests and scorecards, it runs the macOS Swift tests with real tracker fixtures. `packaging.yml` checks the app bundle, signatures and disk image; it doesn't run those tests.
- Both macOS CI jobs use GitHub's `xcode-27` runner with Xcode 27.2 explicitly selected and the macOS 27.2 SDK checked before building. The tag/manual release workflow is separate.
- On `5c66bca`, GitHub Actions blocked all four jobs before any steps ran, citing failed account payments or a spending limit. All four passed when [Swift](https://github.com/AJDSBS/tonyStark/actions/runs/46173039618/attempts/2) and [Packaging](https://github.com/AJDSBS/tonyStark/actions/runs/46173039653/attempts/2) were rerun after the hold cleared.

## Known gaps (Phase 7 simulation, CPU only)
- **Voice owner FRR 25.5% (target 3%) — weakest area.** Impostor FAR 0.17% (target 1%, met). Earlier: loudspeaker replay accepted ~61%; "Jarvis" misheard as "Jervis/Darvish" ~1/3 of the time.
- Motion-to-cursor p50/p95 12/26 ms (gate ≤20/≤40). Gesture correctness 0.991. HUD angular error p50/p95 4.3%/14.5%. Packaging 149 checks, 0 failed.
- Unproven on real hardware: AppKit multi-screen, real camera (0.15 s face-age limit may stall screen calibration), real voices/rooms, Neural Engine/GPU performance, replay attack, projector near the seat (~5° median error, documented calibration limit).

## Open items
1. Support Arav's live test: fix whatever he reports, fast.
2. Owner-voice FRR down to ≤3% without raising FAR.
3. Optional 30-min smoke test mode for `live-test.sh`.
4. Verify the Xcode 27.2 pin in both macOS CI jobs before merging [PR #11](https://github.com/AJDSBS/tonyStark/pull/11).
5. Developer ID signing + notarization + first DMG/appcast when he's ready to ship.
