# Unattended live-test automation

`macos/scripts/live-test-auto.py` is the unattended lane for the live test. It needs no camera or mic, so it runs on any Mac (it was built for Devin's headless Macs). It runs the parts a Mac without a camera or real microphone can honestly verify:

- the full Swift suite, including the headless `AppPathEndToEndTests` path through the real `AppComposition` / `AppSession`
- simulation scorecards for gesture/cursor, universal UX, spatial pointing, Stark gestures, hologram and plugins
- release app build, ad-hoc signature verification, DMG creation and `hdiutil` verification
- a real packaged-app launch with `--automation-smoke`, which writes a JSON snapshot of camera/display/permission state, setup state, menus, help lines, radial wedges, plugin discovery and the generated diagnostics report
- menu/content assertions for accessibility, setup/spatial fallbacks, Help, Debug timing/replay tools, diagnostics consent controls, update channels, voice initial state and the example plugin permission flow
- open network sockets during the unattended launch

Run it on macOS from `macos/`:

```sh
python3 scripts/live-test-auto.py
```

Artifacts go to `~/TonyStark-live-test/automation-<timestamp>/` by default. `live-test-auto.md` is the human report and `summary.json` the machine-readable result. Useful iteration flags are `--skip-tests`, `--skip-bench`, `--skip-package`, `--skip-app` and `--skip-preflight`.

## What still needs a person

The report keeps every manual section visible. Real-camera guided setup, pointing feel, gesture negatives, lighting/accessibility behavior, face/iris behavior, physical display geometry, microphone enrollment/owner verification/replay resistance, visual hologram rendering and the signed Sparkle update drill remain manual. A passing unattended run therefore does not replace `live-test.sh`; it removes the build, logic, packaging, privacy, replay/timing-tool presence and regression-evidence work from the manual pass.

Use `--core` or the smoke selection from `live-test.sh` after the unattended report is green. Investigate every failed automated check before spending human camera time.
