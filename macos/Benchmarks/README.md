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

# Universal-UX scorecard

`tonystark-bench --universal` asks a different question: not "is the cursor good for one reference hand" but "does Tony Stark work for people who differ". It builds a fixed population of 32 synthetic people (28 spread across the axes below, plus four who use accessibility options), sets each one up through the real onboarding controller, and then has them aim, click and gesture with the calibration and pose profile that setup produced.

```sh
swift build -c release --product tonystark-bench
.build/release/tonystark-bench --universal --seeds 2 --ambient-hours 8 --out bench-results --quiet \
  --thresholds Benchmarks/universal-thresholds.json
```

It writes `universal.json` and `universal.md`, including a table by slice of the population, and exits 1 when a metric breaks `universal-thresholds.json`.

## The population

| Axis | Values |
| --- | --- |
| Display | 11-inch notebook, 13-inch, 16-inch, 27-inch desktop, ultrawide, 55-inch TV, projector |
| Hand | scale 0.8 to 1.2, left and right, typical and stiff fingers (cannot fully straighten or curl) |
| Camera | 25 fps to 60 fps, 15 to 30 ms capture latency |
| Light | office, dim, very dim (the person turns on a lamp when told), backlit, harsh, flickering |
| Body | no tremor, mild, strong |
| Options | one-handed, dwell click, slower gestures, reduced motion |
| Arm | reach, where they sit, and how their arm arcs, so each person has their own pointing model |

## Metrics

Setup time is counted with and without the two system permission dialogs, whose duration is a property of macOS and the person, not of Tony Stark. Aim error is where the cursor settles against where the person meant, as a share of display width. The ambient run plays hours of ordinary desk behavior (drinking, phone, talking with the hands, applause, typing and more) with each person's profile and counts any command that is not a cursor move; `cursor_wakes_per_hour` counts the milder case where the cursor was armed and moved but nothing was clicked.

## What this cannot prove

- **60 fps on a base M1.** Nothing here measures frame rate on hardware. The per-frame cost of Gestures and Intent is measured (tens of microseconds), which says the app's own code is not the limit, but the tracker and camera pipeline are what decide it.
- **How MediaPipe behaves in poor light, or on a stiff or unusual hand.** Light, flicker and stiffness are modelled by degrading the same synthetic tracker (more dropped frames, one-finger flicker, more jitter, lower frame rate). The magnitudes are estimates.
- **Real tremor.** The shake is a 4 to 12 Hz oscillation added to the hand. Real tremors vary in frequency, amplitude and irregularity.
- **Real people.** Synthetic users follow scripts, find targets without hesitation, react to prompts after a fixed delay, and never misunderstand an instruction. Setup time in particular is a lower bound.
- **Real permission dialogs.** Their timing is a distribution chosen by the simulation.
- **Real lighting statistics.** The luma analysis is tested on synthetic images; the camera layer's measurement is covered only by the macOS build.
- **The onboarding screens.** The controller that decides each step is simulated; the windows that would show it are not part of this change.
- **Misfires per hour on a real desk.** The rate comes from the scenarios the simulation plays; a behavior nobody thought to script is not counted.

# Spatial scorecard

```sh
swift build -c release --product tonystark-bench
.build/release/tonystark-bench --suite spatial --seeds 6 --out bench-results --spatial-thresholds Benchmarks/thresholds-spatial.json
```

`--suite` picks `hand` (the default, everything above), `spatial`, or `all`. The spatial suite writes `spatial.json` and `spatial.md` and exits 1 when a metric breaks `thresholds-spatial.json`; `--noise noisy` doubles the tracker error, and `--scene SUBSTRING` runs one scene. With `--suite all` the hand suite keeps `--thresholds` and the spatial one reads `--spatial-thresholds`.

## What is simulated

Each scene places screens and a camera in a room, in millimetres: a 13-inch laptop whose user moves their chair, a 10-inch notebook held close, a laptop beside a 27-inch monitor, a sweep from 30 to 80 cm, three 24-inch monitors with a webcam on the middle one, the same with the webcam knocked after calibration, a face that disappears while the user aims, a 120-inch projector across a room, a 65-inch TV from the sofa, and a user standing at the distance where pointing switches to the air trackpad. Each run draws a person (iris 11.7 ± 0.45 mm, interocular distance, hand size, glasses, which eye they sight with, reach) and a camera field of view between 62° and 74°, which the software does not know. It then renders what the face and hand trackers would report, frame by frame, with landmark jitter, slow iris-radius bias, dropped and occluded frames, aiming error and outliers. The user runs the calibration session as the app would, then aims at random targets, moves, wanders and makes spot checks. Pointing error is the angle at the eye between where the cursor is and where the person meant, measured on holds after the Phase 1 cursor smoother. "Phase 0 four-point mapping" is the 2D homography from the same calibration's samples, which is what the app used before.

## Metrics

Pointing, calibration success and residual, outlier handling, mode changes against what each scene's script calls for, the cursor jump a user sees at a mode change, how far the HUD's visual angle is from its design angle with viewing-angle sizing and with a fixed point size, how often the app would ask to recalibrate, and what face tracking costs the hand. The last set comes from a scheduling model of the shared inference worker, with hand and face inference times that are inputs, not measurements.

## What this cannot prove

- **Real eyes and real fingertips.** The trackers are modelled, not run. The 3D fingertip in particular comes from fitting MediaPipe's world landmarks to its image landmarks, whose real depth error is a guess here.
- **Real fields of view.** Mac cameras do not report one; 68° is assumed and the calibration's depth scale absorbs the difference. A camera outside 62° to 74° is not covered.
- **Lens distortion, rolling shutter, and real light on the iris.** None is modelled.
- **How people actually point.** Synthetic users aim at the target from their sighting eye with a Gaussian error and occasional misses. Some people point from the shoulder or the wrist instead, which is a different ray.
- **The calibration UI.** The session's state machine runs; nothing draws its targets.
- **Inference cost on a Mac.** The latency metrics use assumed costs (hand 9 ms, face 6 ms per frame, more on the slow profile). On a 2-core Linux CPU the real face model took 9.5 ms and the hand model 40 ms on a 640 × 480 frame with no hand in it.


# Stark and hologram scorecards

```sh
swift build -c release --product tonystark-bench
.build/release/tonystark-bench --suite stark --seeds 6 --out bench-results --quiet --stark-thresholds Benchmarks/thresholds-stark.json
.build/release/tonystark-bench --suite hologram --seeds 6 --out bench-results --quiet --hologram-thresholds Benchmarks/thresholds-hologram.json
```

`--suite stark` plays every Stark gesture and direction on eight sensor profiles (the four standard ones, each also with doubled tracker error), a set of near-miss streams for each gesture, and an ambient day that includes lookalike behavior. It reports per-gesture hit rate, time to command, misfires on near misses and false fires per hour, and gates misfires at zero. The existing hand and universal scorecards also run with every Stark gesture enabled, so every older negative stream and the eight-hour ambient day count against the new recognizers. `misfires_per_hour` in the universal card is gated at 1.0. `docs/stark-gestures.md` lists what this cannot prove.

`--suite hologram` measures the HUD and the plugin API without a GPU or a speaker: angular-size error of every HUD element across displays from 10 to 120 inches against a fixed-point baseline, scene build time and a modelled frame cost against the 60 fps budget on a base M1, the synthesized cues (level, clipping, clicks, distinctness, rate limiting, event-to-mixer latency), the system-panel sampling rate and memory, plugin dispatch overhead, isolation of hung, crashing, flooding and hostile plugins, manifest validation, and a stress stream of tens of thousands of events. The frame cost uses assumed M1 constants; the GPU is not measured. `docs/hologram-hud.md` lists what this cannot prove.
