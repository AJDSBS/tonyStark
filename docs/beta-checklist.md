# Beta tester checklist

Thanks for testing Tony Stark. It takes about 15 minutes. You need an Apple Silicon Mac running macOS 14 or later, a built-in or USB camera, and a well-lit room.

## Install

1. Open the `.dmg` you were sent and drag **Tony Stark** to Applications. Eject the disk image.
2. Open it from Applications. macOS checks it with Gatekeeper; a release build opens without a warning. If you see "cannot be opened because the developer cannot be verified", you have an unsigned test build, which is for the developer's own Mac only. Tell us and do not override it.
3. Check the checksum if you were given one: `shasum -a 256 ~/Downloads/TonyStark-*.dmg`.

## Permissions

The app asks for these when it first needs them. You can say no and still use the parts that do not need them.

- **Camera**: to see your hands. Frames are processed in memory and never saved or sent.
- **Accessibility**: System Settings → Privacy & Security → Accessibility → turn on Tony Stark. Needed to move the pointer and windows.
- **Microphone and Speech Recognition** (only once voice is in the build): for the wake word and your commands, processed on this Mac.

If a permission looks on but the app says it is blocked, remove Tony Stark from the list with **−**, add it again with **+**, and reopen the app. After a **signed update** this should never be needed. If it is, that is a bug; please report it with the diagnostics report.

## What to try

Follow the guide in the app. Then, for each gesture, note whether it works first time, and whether anything fires when you did not mean it (the second is the more important report).

- point and hold; move the cursor; hold for two seconds to lock a target
- palm to click; fist to minimize; fist-palm-fist click; two fingers to scroll
- pinch to grab and move a window
- two palms then two fists to close a browser tab
- two claps for Mission Control; **Esc** to stop

Also try typing, waving at someone, and reaching for your mouse. None of these should do anything.

## Known issues

- The first calibration is the least polished part. If aiming is off, repeat it.
- Moving your chair or camera after calibrating can shift aiming; recalibrate.
- Very bright windows behind you make tracking worse.
- The first launch of a build you built yourself (ad hoc signed) needs every permission granted again after each rebuild. Release builds do not.
- Voice and room-scale features arrive in later builds. This list will be updated.

## Updates

**Tony Stark → Check for Updates…** looks for a new version. On the second launch the app asks whether it may check automatically; the default is no. **Update Channel** switches between Stable and Beta; beta testers should choose Beta.

## Report a problem

1. Open **Diagnostics → Show Diagnostics Report…** and read it. It holds version numbers, counts, and timing numbers. It does not hold camera images, audio, landmarks, transcripts, window titles or file paths.
2. **Diagnostics → Export Diagnostics Report…** saves it as a file.
3. Send the file with: what you did, what you expected, what happened, your Mac model and macOS version. A screen recording of the app (not of the camera) helps.

After a crash, the report includes the crash record. Nothing is sent unless you turned on **Send Reports to My Server…** yourself.

## Leave the beta

Drag Tony Stark to the Trash and follow "Delete everything" in `docs/privacy.md`.
