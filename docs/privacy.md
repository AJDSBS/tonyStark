# Privacy

Tony Stark runs on your Mac. This page says what the app handles, what it keeps, what can leave the machine and when, and how to remove all of it. Each claim below can be checked; the last section shows how.

Parts of this page describe features that ship in later phases (voice, face tracking). They are marked **(planned)** until they are in a release. The rule for them is the same as for everything else: on this Mac only.

## What the app processes

| Data | What happens to it | Kept on disk? |
| --- | --- | --- |
| Camera frames | Handed to the on-device hand tracker (MediaPipe, bundled with the app) and discarded. | No. Frames are never written to disk. |
| Hand landmarks (21 points per hand) | Used live to recognize gestures. | Only if you turn on **Debug → Start landmark recording**. That file holds coordinates and timestamps, no images. |
| Microphone audio | Processed on this Mac for the wake word and your commands, only after you set up voice. | No audio is recorded. |
| Voice template | A numeric voice print so only you can give voice commands. | Yes, in this Mac's Keychain only. Delete it with **Voice → Delete my voice print** or the steps below. |
| Transcripts of commands | Used to run the command. | No. |
| Face landmarks **(planned)** | Used on this Mac to estimate where you sit relative to the screen. | No. |
| Calibration, gesture profile, settings | Make aiming and gestures fit you. | Yes, in the app's preferences. |

Nothing here is sent to a server. The app contains no analytics, no advertising identifiers, and no account system.

## What it keeps, and where

| Item | Location |
| --- | --- |
| Preferences, calibrations, profiles, update and reporting choices | `~/Library/Preferences/tech.studyd.tonystark.gestures.plist` (the app's defaults domain) |
| Timing log (numbers only), if you turn it on | `~/Library/Logs/TonyStark/timing.log` |
| Landmark recordings, if you make them | `~/Library/Application Support/TonyStark/Recordings/` |
| Crash records | `~/Library/Application Support/TonyStark/Crashes/` (at most 10) |
| Tracker choice record | `~/Library/Application Support/TonyStark/gpu-probe` |
| Voice models, if you set up voice | `~/Library/Application Support/TonyStark/Voice/` |
| Voice print | Keychain, service `ai.tonystark.voice`, this Mac only |

## What can leave the Mac

Only three things can, and each one is off until you act.

**1. Software updates (Sparkle).** The app can ask one fixed address, the update feed named in its `SUFeedURL`, whether a newer version exists, and then download it. The request is an ordinary HTTPS fetch of a file; it carries your IP address, as any web request does, and the app's version in the standard HTTP user-agent that Sparkle sends. The app does **not** enable Sparkle's optional system profile, so it does not send your Mac model, macOS version or other hardware details. Checks happen only when you choose **Check for Updates…**, or after you answer yes to the automatic-check question that appears on the second launch. Until you answer, nothing is checked. Update files are verified with an EdDSA signature and Apple's code signature before they are installed.

**2. Crash and diagnostics reports.** Off by default. See the next section.

**3. The voice model download.** Only when you press Download in **Voice → Set up voice…**, the app fetches the pinned Whisper files from huggingface.co over HTTPS (about 490 MB) and checks each one against its SHA-256. The requests carry nothing about you beyond your IP address and a standard user-agent. Voice uses no network after that.

Camera frames, audio, landmarks, voice templates, transcripts, window titles and file paths cannot be sent anywhere, because no code path builds a request that contains them.

## Crash and diagnostics reporting

When the app crashes it writes a small record on your Mac: which signal or exception name, the time, the app version, and addresses inside the app's own program file. It does not store memory contents, the exception message, camera data, or anything you were doing.

**Show Diagnostics Report…** in the Diagnostics menu displays exactly what a report contains, as JSON: app and macOS version, Mac model identifier, number of displays and cameras, the tracker backend, frame rate and latency percentiles as numbers, and the crash records. It is built from an allow list: each text field must match a strict pattern (letters, digits, dots and dashes, or a version number), and a value that does not match is dropped, not cleaned. A final pass removes your account name, home folder and computer name if they appear anywhere. **Export Diagnostics Report…** saves the same bytes so you can read them or attach them to a bug report yourself.

Sending is a separate choice. **Send Reports to My Server…** lets you enter an https address and agree; there is no address built into the app. The agreement is stored with its date, applies only to that address, and is cancelled if you change the address. **Stop Sending and Revoke Consent** turns it off. After a crash the next launch sends the same bytes the preview shows, once, and deletes the local records if the server accepts them.

## Permissions

| Permission | Why |
| --- | --- |
| Camera | To see your hands (and, **planned**, your position). |
| Accessibility | To move the pointer, click, scroll and move windows. |
| Microphone | For the wake word and voice commands. Asked only when you set up voice. |
| Speech Recognition | Not requested: Whisper recognizes speech inside the app, on this Mac. |

macOS keeps these grants against the app's bundle identifier, `tech.studyd.tonystark.gestures`, together with its code signature. Release builds are signed so that the grants survive updates.

## Delete everything

1. Quit Tony Stark and drag it to the Trash.
2. In Terminal:

```sh
defaults delete tech.studyd.tonystark.gestures
rm -rf ~/Library/Application\ Support/TonyStark ~/Library/Logs/TonyStark
rm -f ~/Library/Preferences/tech.studyd.tonystark.gestures.plist
tccutil reset All tech.studyd.tonystark.gestures
security delete-generic-password -s ai.tonystark.voice
```

The last command clears the Camera, Accessibility, Microphone and Speech Recognition grants. In Diagnostics, **Delete Saved Crash Reports** removes the crash records without touching anything else.

## Verify the claims yourself

- **Nothing is sent by default.** Run `sudo nettop -p $(pgrep TonyStark) -L 0 -J bytes_in,bytes_out` (or Little Snitch) while using every gesture for several minutes. With the app's defaults you should see no connections. Choose **Check for Updates…** and you should see exactly one host, the one in `SUFeedURL` (`defaults read` is not needed: `plutil -p "/Applications/Tony Stark.app/Contents/Info.plist" | grep SUFeedURL`).
- **No frames on disk.** `sudo fs_usage -w -f filesys $(pgrep TonyStark)` shows no image or video files being written.
- **What a report holds.** Read it in the app before you decide to send anything.
- **Source.** Diagnostics and update code is in `macos/Sources/Diagnostics`, `macos/Sources/Updates` and `macos/Sources/TonyStark`; the privacy tests are in `macos/Tests/DiagnosticsTests`.
