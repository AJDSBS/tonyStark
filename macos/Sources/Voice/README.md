# Voice

"Jarvis, close this window." Voice control that only obeys the enrolled owner, and only
while their face is in view. Everything runs on the Mac; no audio leaves it.

## Pipeline

```
microphone (AVAudioEngine, 16 kHz) → VAD → wake word → command transcript → speaker check
   → face presence over the whole utterance → grammar → risk tier → confirm gesture? → execute → spoken reply
```

| Stage | Type | Notes |
| --- | --- | --- |
| Voice activity | `VoiceActivityDetector` | 300–3800 Hz energy against an adaptive noise floor; decides end of speech (0.5 s of silence, 0.25 s when the words already form a command that cannot be extended) |
| Wake word | `KeywordSpotter` (`WakeWordDetector`) | Transcribes each utterance and accepts it only when it starts with "Jarvis" (or "hey/ok Jarvis"). Near misses such as Travis, Jarvik, service are rejected. See LICENSING.md for why there is no keyword model |
| Speech to text | `SpeechTranscriber`; `WhisperTranscriber` on macOS | WhisperKit, `openai_whisper-small.en` on the Neural Engine, re-decoded every 0.3 s for partials |
| Speaker | `SpeakerEmbedder`; `CoreMLSpeakerEmbedder` on macOS | ECAPA-TDNN (192-d). Threshold calibrated per owner at the 99.5% quantile of a cohort, AS-norm scoring; enrollment fails rather than lowering the bar |
| Presence | `FacePresenceProviding` (Perception/FacePresence.swift) | A confident, fresh face reading at every 0.25 s from 0.25 s before the utterance to 0.3 s after it |
| Authorisation | `CommandAuthorizer` | The only gate to the executor, the optional LLM included. Strict by default: no face or no camera, nothing runs |
| Grammar | `CommandGrammar` | Rule table with synonyms, fillers, numbers, app names and deictic slots; ambiguous readings are asked about, not guessed |
| Pointing | `DeicticResolver` | "this"/"there" resolve to where the pointer rested around the moment the word was said |
| Confirmation | `ConfirmationSource` | Risky commands (close, quit, delete, send) wait 7 s for the confirm gesture |

Risk tiers, from `RiskTable`: **safe** (media, volume, scroll, Mission Control, show desktop),
**standard** (apps, tabs, windows, editing shortcuts, clicks), **risky** (close window or tab,
quit app, delete, send). Guests, in an owner-started guest session, get safe commands only by
default and never risky ones.

## Enrollment

`EnrollmentSession` (protocol `EnrollmentViewModel`) runs ten prompts, three with the wake
word. Each recording is checked for level, SNR ≥ 15 dB, clipping, length and agreement with
the earlier phrases; the advice says what to fix. The template (embeddings and the calibrated
threshold, never audio) goes to the Keychain, this device only. The setup flow in Onboarding
should host it: `VoiceController.makeEnrollment()`.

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
mid-sentence wake words, and long negative streams. Seed 0 (`--dev`) tuned the constants;
seeds 1–3 are held out. CI runs seed 1. Without `--transcripts`, recognition comes from
`ASRErrorModel` (12% word errors with confusable substitutions) rather than a recognizer.

Other scripts: `convert-ecapa.py` (Core ML conversion, checked against SpeechBrain),
`ecapa-cohort.py` (writes `Sources/VoiceMac/ECAPACohort.swift`), `whisperkit-manifest.py`
(writes the pinned, hashed `Sources/VoiceMac/WhisperManifest.swift`).

## What the simulator cannot show

Real voices are far more distinct than Piper's synthetic speakers (cross-speaker cosine
p99 0.47), so speaker numbers here are pessimistic for strangers and optimistic for siblings,
colds and whispering. It cannot measure Neural Engine latency or power, real microphones and
rooms, AVAudioEngine timing, the Keychain, Accessibility behaviour of real apps, or people
talking to each other near the Mac. Every number in the scorecard ran on CPU.
