# Tony Stark: agent brief

Read this first in every session. It is the standing brief for any coding agent (Claude Code, Codex, Cursor, etc.) working on this repo. Keep it current: when a decision, priority or gotcha changes, edit this file in the same commit. `docs/captain-handoff.md` holds the longer project record (history, CI notes, voice FRR investigation).

## What this is
Jarvis-style control for the Mac: native hand gestures plus an owner-locked "Jarvis, …" voice, fused into one control system. Swift 6 package in `macos/`. Everything runs locally; camera frames and mic audio never leave the Mac.

- Gestures and voice are **both first-class and native**; voice is never secondary. Arav: "the unification sets us apart."
- Works on any display (10" notebook to projector). Smoothness and UX for every user are first-class, not polish.
- Gesture vocabulary: `macos/docs/stark-gestures.md`. Module map: `README.md`.

## People
- **Arav Jain** (GitHub `aravhawk`): owner and the person you work with. Admin of the repo; can fix repo/billing settings himself. Tests on a MacBook Pro M1 Pro (MacBookPro18,3), macOS 27.0.1, Xcode with the macOS 27.2 SDK. Clone at `~/Code/tonyStark`.
- **Darsh Singh** (GitHub `AJDSBS`): co-builder, owns the repo `AJDSBS/tonyStark`.

## How Arav wants you to work
- **Full autonomy.** Decide, write the reasoning in the commit/PR, keep going. Ask him only for: a live test on his Mac (camera/mic/screens), signing identities and secrets, taste calls.
- **Short replies.** Bullets, not essays. Commands in code blocks. Speak when something changed or you need him.
- **Main is the working branch** (not production). Small fixes go straight to `main`. Bigger work goes on a branch + PR into `main`; merge it yourself once CI is green, no review needed.
- **When he pastes a build error, crash log or live-test failure:** find the root cause, fix it on `main`, tell him in 2–3 lines what broke and to pull and rebuild.
- Split big work into independent pieces with clear file/module ownership when you can run subagents; integrate and review it yourself.

## Commands (from `macos/`)
```sh
swift test                                   # full suite (portable modules also run on Linux)
export SIGN_IDENTITY="Apple Development: Gaurav Jain (P39WY8LDW8)"   # Arav's dev identity; keeps TCC grants across rebuilds
bash scripts/build-app.sh                    # -> build/Tony Stark.app
rm -rf "/Applications/Tony Stark.app" && ditto "build/Tony Stark.app" "/Applications/Tony Stark.app"
python3 scripts/live-test-auto.py            # unattended lane: tests, scorecards, package, DMG, app launch checks (no camera needed)
bash scripts/live-test.sh --smoke            # Arav's hands-on pass, ~30 min (no voice/update)
bash scripts/live-test.sh --section voice    # add a section only when that area changed
bash scripts/live-test.sh --resume           # after q / Ctrl-C
swift run --package-path macos tonystark-replay path/to/recording.tslm   # replay landmarks, from repo root
```
- With a dev identity, live-test preflight fails on notarization/Gatekeeper/hardened runtime: **expected**. Skip the `update` section until Developer ID builds exist.
- Live-test docs: `docs/live-test.md`, `docs/live-test-automation.md` (the source of truth for the automated/manual split).
- If you run on Arav's Mac you can run the unattended lane yourself; otherwise ask him to run it and paste `~/TonyStark-live-test/automation-*/live-test-auto.md`.

## CI
- `.github/workflows/macos.yml` (Swift: Linux portable tests + scorecards, macOS tests with real tracker fixtures) and `packaging.yml` (bundle, signatures, DMG). Keep both. `release.yml` is tag/manual only.
- Both macOS jobs pin Xcode 27.2 on GitHub's `xcode-27` runner.
- Jobs that end with no steps run plus a billing annotation = Actions billing hold/spend limit, not code. Arav can clear it.

## Gotchas (verified)
- **CMediaPipe errors are often spurious.** Never run two SwiftPM builds in one `macos/.build` at once: it corrupts the cache into `missing required module 'CMediaPipe'`. Fix: `rm -rf macos/.build` and rebuild. On CI, `unable to resolve module dependency: 'CMediaPipe'` has passed on rerun.
- **Xcode 27.2 won't link a test target that uses a module only transitively.** Declare every imported module as a direct dependency in `Package.swift` (e.g. `Hologram` in `AppCoreTests`).
- **Xcode 27.2 type-checker timeouts** on long chained map/reduce expressions (see `32ef938`): split into explicit loops.
- **Voice must go through `composition.voiceExecutor` / `VoiceCommandExecutorAdapter`** (the shared `PluginDispatchingExecutor`), never raw `DesktopActions`, or spoken `.plugin` commands skip the plugin host and fail.
- **Use kernel `gethostname`**, not `ProcessInfo.processInfo.hostName`, for diagnostics/host metadata: the latter can hang on VMs.
- CI never exercises the real AVFoundation camera path; expect first-contact hardware bugs (e.g. the `framesSinceLight` overflow crash fixed in `f824181`).
- `gh run rerun --job <id>` refuses while any job in the run is still running; wait, then rerun.
- Bundle id `tech.studyd.tonystark.gestures` is frozen (see `docs/release.md`). Don't change it.
- `live-test.sh` must keep working on macOS's bash 3.2.

## Open items (as of 2026-12-18)
1. **Arav's / Darsh's live smoke test** of the unified gesture + voice build: `live-test.sh --smoke`, plus manual checks `voice.handtarget`, `voice.controlsurface`, `voice.helpholo` (`macos/scripts/live-test.steps`). Fix whatever it reports, fast.
2. **Owner-voice FRR ~21–25%, target ≤3% without raising FAR (0.17%).** Synthetic tuning is exhausted (see `docs/captain-handoff.md`). Waiting on Darsh's consented recording ZIP from `macos/scripts/voice-capture/record-tonystark-voice.sh`; evaluate it with the "Evaluator" commands in `macos/scripts/voice-capture/README.md`. Do not commit the ZIP or audio.
3. **Developer ID signing + notarization + first DMG/appcast**, when Arav is ready to ship. Needs his Developer ID cert, notary credentials and a Sparkle key pair; every step and **TODO** is in `docs/release.md`.
4. Known warning: `VideoFrameSource.swift:53` `tracks(withMediaType:)` is deprecated → `loadTracks(withMediaType:)`.
