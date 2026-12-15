# Voice

"Jarvis, close this window." Voice control that only obeys the enrolled owner, and only
while their face is in view. Everything runs on the Mac; no audio leaves it.

## Pipeline

```
microphone (AVAudioEngine, 16 kHz) → VAD → wake word → command transcript → speaker check
   → face presence over the whole utterance → grammar + hand pointing → risk tier → confirm gesture?
   → the same command executor gestures use → spoken reply + holographic feedback
```

| Stage | Type | Notes |
| --- | --- | --- |
| Voice activity | `VoiceActivityDetector` | 300–3800 Hz energy against an adaptive noise floor; decides end of speech after 0.15 s of silence when the words form a complete command that cannot be extended, 0.3 s when it can be extended, 0.5 s otherwise. After 0.12 s the final transcript and the voice print are computed ahead of the endpoint and dropped if speech resumes |
| Wake word | `KeywordSpotter` (`WakeWordDetector`) | Transcribes each utterance and accepts it only when it starts with "Jarvis" (or "hey/ok Jarvis"). Whisper's d-initial mishearings (Darvis, Dervis, Darvish) count as the wake word, but only as the first word; near misses such as Travis, Davis, Jarvik, service are rejected. See LICENSING.md for why there is no keyword model |
| Speech to text | `SpeechTranscriber`; `WhisperTranscriber` on macOS | WhisperKit, `openai_whisper-small.en` on the Neural Engine, re-decoded every 0.3 s for partials |
| Speaker | `SpeakerEmbedder`; `CoreMLSpeakerEmbedder` on macOS | ECAPA-TDNN (192-d). AS-norm scoring against a shipped cohort of 360 synthetic voice prints (`ECAPACohort.swift`); the owner's threshold is the cohort mean + 2.9 sd. A voice just under it (within 0.8 sd), face in view, saying a non-risky command, is asked once to say it again and held to the same bar. Enrollment fails rather than lowering the bar |
| Presence | `FacePresenceProviding` (Perception/FacePresence.swift) | A confident, fresh face reading at every 0.25 s from 0.25 s before the utterance to 0.3 s after it |
| Authorisation | `CommandAuthorizer` | The only gate to the executor, the optional LLM included. Strict by default: no face or no camera, nothing runs |
| Grammar | `CommandGrammar` | Rule table with synonyms, fillers, numbers, app names and deictic slots; ambiguous readings are asked about, not guessed |
| Pointing | `DeicticResolver` | "this"/"there" resolve to where the pointer rested around the moment the word was said. Hand-driven cursor samples win over mouse samples when both exist; the mouse is the fallback |
| Confirmation | `ConfirmationSource` | Risky commands (close, quit, delete, send, plugins) wait 7 s for the confirm gesture: open palm yes, fist no |
| Control surface | `VoiceControlAction` | Owner-only "hands off", "hands on" and "show commands" act on the gesture control surface rather than the computer |

Risk tiers, from `RiskTable`: **safe** (media, volume, scroll, Mission Control, show desktop),
**standard** (apps, tabs, windows, editing shortcuts, clicks, dismiss, Spaces, zoom, rotate), **risky**
(close window or tab, quit app, delete, send, plugin commands). Guests, in an owner-started guest session,
get safe commands only by default and never risky ones.

## Enrollment

`EnrollmentSession` (protocol `EnrollmentViewModel`) runs ten prompts, three with the wake
word. Each recording is checked for level, SNR ≥ 15 dB, clipping, length and agreement with
the earlier phrases; the advice says what to fix. The template (embeddings and the calibrated
threshold, never audio) goes to the Keychain, this device only.

## In the app

The **Voice** menu in the menu bar (`TonyStark/VoiceMenu.swift`) and **Set up owner voice…** in the
controller/Setup menu are the ways in. The menu's first line is the status: not set up, needs models,
needs enrollment, microphone denied, loading, listening, or listening but paused because the camera is
off or no face is seen.

- **Set up voice…** (**Re-enroll owner voice…** once enrolled) opens `VoiceSetupWindow`:
  1. Models. Whisper is downloaded only when the owner presses Download, with a progress bar,
     and each file is checked against its pinned SHA-256. The speaker model has no hosted copy
     yet. The owner chooses the `ECAPA.mlpackage` that `convert-ecapa.py` makes; its
     `weight.bin` must match a pinned SHA-256 (the conversion is byte-identical across runs),
     then Core ML loads it once.
  2. Microphone. The permission is requested here, never at launch. Apple's Speech Recognition
     is not used (Whisper runs in the app), so its permission is not requested.
  3. Enrollment. The ten phrases in large type, with a level meter, phrase n of 10, ✓ or ✗ and
     the reason per phrase, Read it again, an optional "Read each phrase aloud", and Cancel.
     Return presses the main button. Recording stops by itself after a second of quiet. The
     summary shows the calibrated threshold. A re-enrollment replaces the old voice print only
     when it finishes.
- **Delete my voice print** removes the Keychain template and stops voice.
- **Start listening / Stop listening**; the choice is kept across launches.
- **Guest session** → Allow guests for 10, 30 or 60 minutes (safe commands only), End guest session.
- **Strictness**: Face required (default), Face required with safe commands when the camera is
  off, Voice only with no face check.
- **Confirm pending command (Return)** and **Decline pending command (Esc)**.

At launch, voice starts only if an owner is enrolled and listening was left on. Otherwise
nothing asks for a permission and nothing touches the network.

**Confirm gesture.** While a risky command waits (7 s), the camera pipeline consumes the answer as a
gesture rather than as a click: hold an open palm to confirm or a fist to decline. Return confirms and
Esc declines from any app as the accessible alternative. The two keys are registered as global hot keys
only for that wait, so the key press is not passed on to the frontmost app, and they are released before
the command runs (a confirmed "send" presses Return itself). The two menu items do the same.

The HUD status line shows each result: "Heard: …", "Not the owner's voice", "Face not seen",
"Needs confirm", "Done", plus what Jarvis said aloud. Wake, heard text, control-surface results and
refusals also become `HologramEvent.voiceStatus` toasts, so voice uses the same visual feedback surface
as gestures instead of living only in a menu.

## Unified input behavior

- Voice commands resolve to the shared `Command` vocabulary and the app passes them through
  `VoiceCommandExecutorAdapter` into the same plugin-dispatching executor the hand-driven radial menu uses.
  This is deliberate: a spoken plugin phrase cannot fall through to the desktop executor as an unsupported
  command.
- Direct shared desktop verbs include scroll, click, Mission Control, dismiss, previous/next Space,
  zoom in/out and rotate left/right in the front app, beside the spoken app/media/editing/window grammar. These are keyboard shortcuts, not deictic window operations, so "zoom in on this" is intentionally not a command.
- "Hands off" and "hands on" are meta requests, not ordinary commands. They remain owner-only even in a
  guest session. In the camera-off compatibility mode, help and pausing follow safe-command presence policy;
  re-arming a control input remains a standard owner decision. Resuming still runs the normal
  camera/calibration/Accessibility readiness checks and reports the real failure aloud.
- A guest may use safe computer commands only inside an owner-granted guest session; a guest can never pause,
  resume or reconfigure the owner's gesture control surface.

## Measuring it

```sh
cd macos
python3 -m venv ~/.venv-voice && . ~/.venv-voice/bin/activate
pip install -r scripts/voice/requirements-corpus.txt          # plus: apt install espeak-ng
python scripts/voice/generate-corpus.py --out voice-corpus --seeds 1,2,3
pip install --index-url https://download.pytorch.org/whl/cpu torch==2.5.1 torchaudio==2.5.1
pip install -r scripts/voice/requirements-offline.txt
python scripts/voice/eval-ecapa.py --corpus voice-corpus --out ecapa.json
python scripts/voice/eval-asr.py --corpus voice-corpus --out whisper.json   # optional, slow on CPU
swift build -c release --product tonystark-bench
.build/release/tonystark-bench --suite voice --corpus voice-corpus --embeddings ecapa.json \
    [--transcripts whisper.json] --thresholds Benchmarks/thresholds-voice.json --out bench-results
```

The corpus is synthetic: 904 Piper LibriTTS-R voices split into owners, impostors and cohort
per seed, espeak-ng voices as extra impostors, pitch/formant-shifted owners as hard impostors,
loudspeaker replays, rooms (RT60), pink, babble and music noise at set SNRs, near-miss and
mid-sentence wake words, and long negative streams. Seeds 0, 4 and 5 are for development:
they tuned the constants and produced the shipped cohort. Seeds 1–3 are held out. CI runs seed 1. Without `--transcripts`, recognition comes from
`ASRErrorModel` (12% word errors with confusable substitutions) rather than a recognizer.

Other scripts: `convert-ecapa.py` (Core ML conversion, checked against SpeechBrain),
`ecapa-cohort.py` (writes `Sources/Voice/ECAPACohort.swift` from development seeds), `whisperkit-manifest.py`
(writes the pinned, hashed `Sources/VoiceMac/WhisperManifest.swift`).

## Choosing the operating point (Phase 7)

This rule was written down before seeds 10–12 were generated or scored. The threshold multiplier
z (cohort mean + z·sd under AS-norm against the top 40 cohort scores) is the smallest value on
a 0.1 grid, no lower than Phase 6's 2.9, for which the pooled impostor FAR over development seeds
0 and 4–9 is at most 0.8% and no single development seed is above 0.8%. The candidate
configuration (ECAPA + CAM++ fused, sixteen enrollment phrases) gives 0.18% pooled and at most
0.51% on one seed at z = 2.9, so z stays at 2.9. Seeds 1–3 had already been scored with the
candidate (seed 1 FAR 3.0%, over CI's 2.5% gate), so they are reported as seen but not used for
selection. Seeds 10–12 are the judge, and the cohort comes from development seeds 0, 4 and 5 only.
If seed 1, which CI gates, fails any existing gate with the candidate, the app keeps Phase 6's
operating point (ECAPA, ten phrases), and the candidate's numbers are reported but not shipped.

Result. With the candidate, seed 1 failed three existing gates (impostor FAR 3.0%, piper
impostor FAR 4.2%, impostor commands executed 2.3%), so the app keeps ECAPA with ten phrases.
Speaker numbers on fresh seeds 10–12, pooled, with Wilson 95% intervals (CPU, synthetic voices):

| | Owner FRR | Impostor FAR | EER |
| --- | --- | --- | --- |
| Shipped: ECAPA, ten phrases | 25.5% (20.1–31.7) | 0.17% (0.05–0.61) | 5.1% |
| Candidate: ECAPA + CAM++, sixteen phrases | 22.7% (17.6–28.7) | 0.25% (0.09–0.74) | 3.2% |
| Shipped, on seen seeds 1–3 | 31.5% (25.7–38.0) | 0.76% (0.40–1.43) | 4.6% |
| Candidate, on seen seeds 1–3 | 21.8% (16.8–27.7) | 1.18% (0.70–1.97) | 4.5% |

Neither is near the 3% FRR at 1% FAR target, and on seeds 10–12 the two FRR intervals overlap.
The liveness defences (`ReplayDetector`, `LipSync`, `LivenessPolicy`) do not depend on the speaker
model. `VoicePipeline.replayDetector`, `.lips` and `.adaptation` are off unless the app sets them.
Template adaptation learned from a pitch-shifted copy of the owner on one owner in each of seeds 2
and 12, so it should stay off until real voices show it is safe.

## What the simulator cannot show

Real voices are far more distinct than Piper's synthetic speakers (cross-speaker cosine
p99 0.47), so speaker numbers here are pessimistic for strangers and optimistic for siblings,
colds and whispering. It cannot measure Neural Engine latency or power, real microphones and
rooms, AVAudioEngine timing, the Keychain, Accessibility behaviour of real apps, or people
talking to each other near the Mac. Every number in the scorecard ran on CPU.
