# Tony Stark

A Jarvis-style way to run your computer: native hand gestures and an owner-locked voice working as one control system. It tracks your hands with a camera, understands "Jarvis, …" locally after owner enrollment, works on any screen size, and is built to feel instant and to be learnable by anyone. Everything runs on your Mac; camera frames and microphone audio are never uploaded.

The native macOS app in [`macos/`](macos/) is the whole product. It uses a bundled MediaPipe model to estimate 21 hand landmarks in 3D, local Whisper and speaker-verification models for voice, and macOS Accessibility to control ordinary windows.

## Requirements

- Apple Silicon Mac, macOS 14 or later
- Xcode Command Line Tools with Swift 6 or later
- Python 3, only at build time, to download the pinned MediaPipe runtime and hand model

## Build and run

```sh
cd macos
swift test
bash scripts/build-app.sh
open "build/Tony Stark.app"
```

Open the app bundle, not the raw executable, so macOS ties the Camera, Microphone and Accessibility permissions to the app. The first launch walks you through choosing a camera, calibrating pointing, practicing in preview, and granting Accessibility; the controller then offers owner-voice setup beside live control. [`macos/README.md`](macos/README.md) has the full setup guide, permission recovery steps, and a hardware checklist.

## Gestures today

| Gesture | Result |
| --- | --- |
| Hold an index-finger point at a calibrated screen | Arms the pointer; keep pointing to move the cursor |
| Hold the point steady for two seconds | Holds the cursor on that target while you form a command |
| Point, then open your palm | Click at the pointed spot and select that window |
| Then close the palm to a fist | Minimize the selected window |
| Fist → palm → fist | Left-click |
| Index and middle fingers up, move vertically | Scroll |
| Three-finger pinch, move, open | Grab and drag a window |
| Two open palms → two fists | Close the active browser tab; repeat within 3 s to close the window |
| Clap twice in view of the camera | Open Mission Control |

Gestures are previewed on screen before live control is enabled, and Esc always stops control.

## Voice and gestures as one control surface

- Say **“Jarvis, …”** after owner-voice enrollment. Voice is verified against the enrolled owner, fused with camera presence and lip activity, and handled locally.
- Point with your hand and say **“close this”**, **“click that”**, or **“put that there”**. The hand-driven cursor is the voice target; the mouse is only the fallback when the hand is not aiming.
- Risky spoken commands wait for a physical answer: open palm confirms, fist declines. Return and Esc remain the accessible alternative.
- Say **“hands off”** to pause gesture control and **“hands on”** to resume it; voice keeps listening either way. **“Show commands”** opens the unified gesture and voice help.
- Voice, radial-menu gestures and plugins resolve to the same `Command` vocabulary and use the same dispatching executor in the app. A spoken plugin command therefore runs through the same permissioned plugin host as its menu wedge.

## How it is organized

The Swift package in `macos/` is split into modules with narrow seams. The core control, voice, simulation and plugin modules have no AppKit dependency and build and test on Linux too.

| Module | Responsibility |
| --- | --- |
| `Perception` | Camera capture, MediaPipe hand tracking, the `HandFrame` type, landmark recording. Room for face tracking. |
| `Gestures` | Pose classification, gesture state machines, calibration, display routing |
| `Intent` | Turns frames and gestures into `Command`s; the headless replay engine |
| `Voice` | Wake word, transcription routing, owner verification, pointing fusion, confirmation and voice policy |
| `Plugins` | Permissioned plugin registry, host, radial wedges and shared dispatching executor |
| `Diagnostics` | Per-frame timing and rolling latency statistics |
| `Settings` | Saved calibrations and preferences |
| `Actions` | Accessibility window control, Mission Control, browser close, cursor, click and scroll injection |
| `HUD` / `HologramUI` | Target ring, status lines, camera preview, timing overlay, holographic feedback |
| `VoiceMac` | Microphone, Whisper, speaker model and voice enrollment on macOS |
| `TonyStark` (app) | Composition root and setup window |

## Debugging smoothness

Open the **Debug** menu while cameras are running. **Show timing overlay** displays frame rate and rolling p50/p95 latency for motion-to-action, inference, queueing, and gesture update. **Log timing to file** writes the same numbers to the unified log and to `~/Library/Logs/TonyStark/timing.log`. **Start landmark recording** saves tracker output, with no camera images, so any session can be replayed through Gestures and Intent without a camera or screen:

```sh
swift run --package-path macos tonystark-replay path/to/recording.tslm
```

## Roadmap

Phase 0 (this structure) is the clean foundation, and the gesture/voice control surfaces now share one command path. Next: faster and steadier aiming, better owner-voice accuracy on real microphones, broader voice coverage of the gesture vocabulary, and per-user profiles with calibration that adapts to any screen size.

## Shipping and privacy

- [`docs/privacy.md`](docs/privacy.md): what the app processes, what can leave the Mac, how to delete everything.
- [`docs/release.md`](docs/release.md): signing, notarization, automatic updates, the release steps and rollback.
- [`docs/beta-checklist.md`](docs/beta-checklist.md): install, permissions and reporting for beta testers.
- [`docs/live-test.md`](docs/live-test.md): the one hands-on Mac session, run by `macos/scripts/live-test.sh`.
