# Stark gestures

Six gestures added on top of the unified grammar, each a pure time-driven state machine in `Sources/Gestures` (seconds in, no clocks), wired into `IntentEngine` by `Sources/Intent/IntentEngine+Stark.swift`. `GestureOptions.stark` (on by default) turns the whole set off; one-handed use drops the two-hand ones (zoom, rotate) and `unreachableCommands` reports them.

| Gesture | How | Recognizer | Command and HUD events |
| --- | --- | --- | --- |
| Zoom, rotate | Both hands pinch and hold a third of a second, then move apart or together (zoom) or turn around each other (rotate) | `TransformGesture` | `zoom`, `rotate` deltas; `transform` |
| Flick to another screen | Grab a window, release with a fast sideways stroke toward a neighbouring display | `ReleaseTrack` + `DisplayLayout.neighbor` | `moveWindowToDisplay`; `windowSent` (or `windowDropped` with no neighbour) |
| Toss to close | Grab a window, release with a fast upward stroke | `ReleaseTrack` | `closeGrabbedWindow`; `windowTossed` |
| Dismiss | Hold an open palm still, push it at the camera and stop | `PalmPushGesture` | `dismiss`; `recognized(push)`, `dismissed` |
| Space swipe | Hold a flat palm still, sweep it sideways in one stroke and stop | `SpaceSwipeGesture` | `switchSpace`; `recognized(swipeLeft/Right)`, `spaceSwiped` |
| Radial menu | Aim, then raise a palm and hold about 0.9 s; move toward a wedge, make a fist to choose, push or lose the hand to close | `RadialMenuGesture` | the menu item's command; `radialOpened/Highlighted/Confirmed/Closed` |

In preview mode the events and status line appear and no command is performed. An active transform, radial menu, clap or two-hand command suppresses the single-hand gestures.

## What separates each gesture from its lookalikes

- **Still first.** Push, swipe and radial summon all start from `SteadyPalm`: an open palm that has not moved or changed size for 0.35–0.45 s (judged on an 80 ms running average so sensor noise does not break "still") and has shown no aiming, closing or pinching pose for a second. A wave, a swat or a hand coming up from the desk never arms.
- **Push** needs the apparent palm size to grow by 1.3–2.0×, at some moment at a log rate of 0.9 per second or more, within 0.6 s, with under 0.8 palm sizes of sideways travel, and to end almost still. Leaning in grows the hand far too slowly; a swat travels sideways.
- **Swipe** needs 1.8 palm sizes in under 0.6 s at 3 palm sizes per second or more, nearly level, no size change, no turning back by more than 0.8, and the hand must have *settled* (less than 0.4 palm sizes of range over the last 0.15 s) as well as stopped. A wave's peak and a swat's reversal both have zero average speed, but they range widely, so only the settled test rejects them. A second swipe is blocked for a second so the return stroke does not undo the first.
- **Release** looks at the fastest 0.07–0.14 s stretch within the last 0.2 s of the drag: at least 10% of the display and 1.4 displays per second (heights for upward). A stroke more than 30° from level or from straight up is a drop, so toss and flick never compete.
- **Zoom and rotate** measure the hands' distance in palm sizes (depth independent) and the line's angle undirected (the tracker may swap hands). A zoom or turn must be past its dead zone (12%, 10°) *and* quick (0.2 per second, 0.25 rad per second) over a half second window, so two hands that drift apart holding a sheet of paper never zoom. Slow-motion profiles divide these rates by the square root of their time scale.
- **Radial** opens only for a palm raised within 0.8 s of aiming, because by then the click has already happened; a palm raised from rest is not a request.

## Knobs that trade hit rate for misfires

| Knob | Raising it | Lowers |
| --- | --- | --- |
| `SteadyPalm.hold`, `quiet` | fewer misfires from hands passing through | hit rate for people who start a gesture straight away |
| `PalmPushGesture.quickest`, `growth` | rejects slower leans | hit rate for gentle pushes |
| `SpaceSwipeGesture.length`, `minimumSpeed`, `settledWithin` | rejects waves and swats | hit rate for short or lazy swipes (settledWithin is the other way round: lower rejects more) |
| `ReleaseTrack.minimumSpeed`, `minimumLength` | fewer accidental flicks and tosses | hit rate for gentle releases |
| `TransformGesture` dead zones and rates | fewer accidental zooms | hit rate for small, slow adjustments |

## Scorecard

`tonystark-bench --suite stark --seeds 6 --out DIR --stark-thresholds Benchmarks/thresholds-stark.json` plays every gesture and direction on 8 sensor profiles (25, 45 and 60 fps, variable rate, each also noisy) and a set of near-miss streams, and an ambient day of ordinary behavior including the new lookalikes (`Sources/Simulation/StarkAmbient.swift`, in `ScenarioSpec.day`). It reports per-gesture hit rate, time to command, misfires on negatives and false fires per hour. `--trace stark.NAME --profile P --seed N` prints one run's commands and HUD events. The existing hand and universal scorecards run with all of these enabled; universal `misfires_per_hour` is gated at 1.0.

## What simulation cannot prove

- That the tracker's palm size is a good depth cue. The simulation derives it from a pinhole model with noise; real hands foreshorten when they tilt, and a tilted palm changes apparent size without moving.
- Real swipe and flick speeds. The scenarios use strokes drawn from plausible ranges; people with other habits may fall outside them, and the thresholds are tuned against what was simulated.
- Whether the two-hand transform survives the tracker swapping or losing a hand under occlusion at the pinch, which is common with crossed hands.
- Windows that refuse Accessibility moves, full-screen and Stage Manager windows, apps that ignore Command-plus/minus or Command-R/L, and Space switching when Control-arrow shortcuts are disabled. `Sources/Actions` compiles only on macOS and was written without a macOS build.
