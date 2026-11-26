# Simulation scorecard

`tonystark-bench` plays synthetic hands through the real Perception → Gestures → Intent pipeline and measures what the cursor does. It needs no camera, no screen, and no Mac, so it runs on Linux in CI and on a laptop in a few minutes.

```sh
swift build -c release --product tonystark-bench
.build/release/tonystark-bench --seeds 6 --out bench-results --quiet \
  --thresholds Benchmarks/thresholds.json --baseline Benchmarks/baseline-phase0.json
```

It writes `scorecard.json` and `scorecard.md` to the output folder and exits 1 when a metric breaks `thresholds.json`. Useful flags: `--smoothing legacy` (the Phase 0 cursor, for the before column), `--profiles ideal|noisy`, `--scenario SUBSTRING`, `--tune key=value,…` for experiments, and `--trace SCENARIO --profile NAME --seed N [--cursor]` to print what the pipeline saw and did for one run. `baseline-phase0.json` is the legacy cursor on six seeds.

## What is simulated

A hand model with 21 landmarks follows scripted timelines: aiming paths, flicks, holds, a click on a small target, every gesture, and five things that must do nothing (fidgeting, scratching the face, waving, reaching for the mouse, typing). A sensor model turns the truth into what a tracker would deliver: camera frame rate and its drift, interval jitter, capture-to-delivery latency, dropped frames, frames with no hand found, per-landmark and whole-hand jitter, slow drift, and occasional one-finger misclassifications. Four sensor profiles (25 fps slow, 25–60 fps variable, 45 fps, 60 fps fast) vary hand size, distance, handedness and display refresh rate. Each scenario runs on each profile for every seed. Every random draw comes from a seeded generator, so a run repeats exactly. The `noisy` model (`--profiles noisy`) doubles the landmark jitter and triples the drop rate, to see how the cursor degrades.

The cursor is sampled at the display's refresh rate through the same `cursor(at:)` the app's display loop uses, so the card measures what a person would see rather than what the engine computed at camera frames.

## Metrics

| Metric | Meaning |
| --- | --- |
| Motion-to-cursor latency | The delay at which the true fingertip path best matches the drawn cursor over a stretch of continuous motion. Negative would mean the cursor leads the hand. |
| Still-hand jitter | RMS distance of the cursor from its own mean while the hand holds still, in display points (the bench display is 2560 × 1440). |
| Fast-flick overshoot | How far the cursor travels past the point where the hand stopped, in points and as a percentage of the stroke. |
| Fast-flick lag | How much later than the hand the cursor crosses the halfway point of a flick. |
| Settle time | Time after the hand stops until the cursor stays within 8 points of where it ended. |
| Click error and hit rate | Distance between the click and the fingertip at the moment the palm began to open, and the share of clicks within 12 points of a small target. |
| Misfires | Commands issued during the negative scenarios, as a share of those runs and per minute. |
| Missed gesture / spurious command | Gesture runs that lacked an expected command, and runs that issued extra ones. |

## Thresholds

`thresholds.json` is the gate. The limits are clearly better than the Phase 0 cursor where the smoothing targets it (latency, jitter), and they hold the line where it does not (gesture recognition, misfires). They apply to the six-seed card and leave room for seed noise. Loosening one is a deliberate commit.

## What this cannot prove

The noise model and the sensor profiles are assumptions, not fits to recordings of real cameras. They encode what MediaPipe is known to do, but the magnitudes are estimates. The card compares two cursors on the same simulated input; it does not measure how a real hand feels. It guards against regressions and ranks ideas. The way to ground it is to record landmark streams with the app's Debug menu on real hardware and compare their jitter and timing to the simulated ones. Until then, one hands-on session on a Mac decides whether the cursor feels better.
