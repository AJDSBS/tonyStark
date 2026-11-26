# Holographic HUD, sound and sizing

The HUD draws what the Stark gestures are doing: a radial menu at the cursor, a floating preview of the window you lifted, a ring while two hands zoom or rotate, live system panels, and short sound cues. It is an overlay: it never acts on the computer, and with nothing to show it draws nothing.

## Layers

| Layer | Where | Builds on Linux |
| --- | --- | --- |
| Scene model: `HologramState` turns the engine's `HologramEvent`s and time into a `HologramScene` (rings, arcs, polylines, quads, text, symbols, glow) | `Sources/Hologram` | yes |
| Sizing, radial geometry, window-card physics, system panels, effects governor, frame-cost model, sound synthesis and scheduling | `Sources/Hologram` | yes |
| Metal renderer, SwiftUI text layer, per-display click-through windows, ScreenCaptureKit thumbnails, system metrics from Mach and IOKit, `AVAudioEngine` output | `Sources/HologramUI` | macOS only |
| Settings and menus | `Sources/Settings`, `Sources/TonyStark` | menus macOS only |

`HologramPresenter` wraps the existing `HUDPresenter`, so every presenter call still reaches the old HUD and every `HologramEvent` also reaches the hologram.

## Sized by visual angle

`HologramSizer` wraps `ViewingAngleSizing`. Every size is a design angle (the outer radial radius is 4.6°, panel text 0.42°, a preview card 11°) converted to points from the viewer's distance and the display's millimetres per point, so the HUD looks the same size from a notebook held close and from a projector across the room. The face tracker feeds it through `ViewingAngleHUD`. Fonts have a minimum size and strokes a one-point minimum, and sizes have a maximum scale, so the extremes clamp and are reported as clamped.

## Radial menu

Summoned by the engine, drawn with the wedge nearest the hand highlighted. Wedge 0 is straight up and wedges run clockwise. The geometry and the hit test share one convention, and the scorecard checks they agree on every sampled point.

## System panels

CPU, memory, battery, network and thermal state, sampled at no more than 2 Hz into ring buffers for sparklines. Sampling runs only while a panel is on screen.

## Window previews

A card follows the hand on a spring, tilts with its velocity, leaves a ghost at the window's origin, and animates the flick, toss and drop. With **Window thumbnails** on, ScreenCaptureKit supplies the window's image; it needs Screen Recording permission and is off by default. Without it the card is a wireframe.

## Sound

Eleven cues are synthesized from sine, noise and envelopes at run time, with no audio files: confirm, radialOpen, tick, select, zoomTick, rotateTick, whoosh, thud, sweep, spaceSwipe and error. Stereo position follows where the event happens on the desktop. A scheduler rate-limits cues (at most 5 voices at once, about 16 starts a second) and a mixer keeps the sum below full scale. `AVAudioEngine` plays them.

## Performance

The windows are hidden and the 60 Hz timer is off until an event arrives, and both stop when the scene is empty. Under load the `EffectsGovernor` drops glow and the grid before it drops frames. Reduce Motion skips the menu's opening animation, the highlight easing, the window card's lift and spring follow, and the scanline animation. Reduce Transparency drops glow and the grid and draws more opaque plates behind panels, wedges and cards.

## Menus and settings

**Hologram** menu: Holographic HUD, Hologram sound, Window thumbnails, Preview the hologram. **Plugins** menu: see `docs/plugins.md`. Choices are saved in `UserDefaults` under `hologramSettings` and `pluginGrants`.

## How it is measured

`tonystark-bench --suite hologram --seeds 6 --hologram-thresholds Benchmarks/thresholds-hologram.json` writes `hologram.md` and `hologram.json`. The limits are in `Benchmarks/thresholds-hologram.json`, and CI runs it on every push to a `capy/phase-5-sub-*` branch.

The scorecard measures: the angle each HUD element subtends across seven displays from 10-inch to 120-inch against a fixed-point-size baseline; radial hit-testing against the geometry; scene build time; the modelled frame cost; cue loudness, clipping, clicks, distinctness, pitch, latency to the mixer and behaviour in an event storm; panel sampling rate and memory; plugin dispatch, isolation and manifest validation; and a stress stream of tens of thousands of events.

## What simulation does not prove

- **Frame time on a real GPU.** The frame-cost model counts draw calls, vertices and overdraw from the tessellated scene and converts them with assumed constants for a base M1 (see `FrameBudget.baseM1At60`). Those constants are assumptions, not measurements. Nothing here has run on an M1.
- **That the Metal and SwiftUI code draws what the model says.** `HologramUITests` compile the shaders and build the pipelines when a Metal device exists, but no test looks at pixels. Check with **Hologram, Preview the hologram**.
- **Sound as heard.** The scorecard analyses the synthesized samples and the scheduler's timing up to the mixer. The latency of `AVAudioEngine`, the output device and the speakers is not included, and a cue's character is a listening judgement.
- **Window thumbnails**, which need Screen Recording permission and real windows.
- **Multi-display behaviour** with real hardware arrangements, and the system metrics against Activity Monitor.
- **The real size on screen**: it depends on the display's reported physical size and a camera-based distance estimate that has its own error.
