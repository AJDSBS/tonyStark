# Voice: licences of what it uses

Everything that runs in the app is MIT or Apache-2.0. The GPL and CC BY-NC tools below are
either test tooling that never ships or were rejected.

## Shipped with or downloaded by the app

| Component | Use | Licence | Notes |
| --- | --- | --- | --- |
| [WhisperKit](https://github.com/argmaxinc/WhisperKit) 1.1.1 (commit 1bbc57cb) | On-device speech to text, wake-word spotting | MIT | Swift package, macOS build only |
| [argmaxinc/whisperkit-coreml](https://huggingface.co/argmaxinc/whisperkit-coreml) @0f63a780, `openai_whisper-small.en` | Core ML Whisper weights, downloaded on first use and checked by SHA-256 | MIT | 486.5 MB |
| [openai/whisper-small.en](https://huggingface.co/openai/whisper-small.en) @e8727524, tokenizer files | Tokenizer for the above | MIT (OpenAI Whisper) | 2.4 MB |
| [speechbrain/spkrec-ecapa-voxceleb](https://huggingface.co/speechbrain/spkrec-ecapa-voxceleb) @0f99f2d0 | Speaker embeddings (ECAPA-TDNN), converted to Core ML by `scripts/voice/convert-ecapa.py` | Apache-2.0 | Trained on VoxCeleb 1+2. The weights are a derived work of that training only; no VoxCeleb audio is used or shipped. No hosted Core ML build exists yet |
| `Sources/Voice/ECAPACohort.swift` | 360 cohort embeddings (143 voices, development seeds 0, 4, 5) for threshold calibration | Generated here from synthetic voices (see below) | Embeddings of Piper LibriTTS-R voices; carry the CC BY 4.0 attribution below |
| AVFoundation, Core ML, Security, AppKit | Microphone, inference, Keychain, speech output | Apple SDK | |

## Test tooling only (never shipped)

| Component | Use | Licence |
| --- | --- | --- |
| [piper-tts](https://pypi.org/project/piper-tts/1.3.0/) 1.3.0 (OHF-Voice/piper1-gpl) | Synthetic test speech | GPL-3.0-or-later |
| [rhasspy/piper-voices](https://huggingface.co/rhasspy/piper-voices) @5ec43b18, `en_US-libritts_r-medium` | 904-speaker voice model | MIT (repository); dataset LibriTTS-R CC BY 4.0 (model card) |
| espeak-ng 1.51 | Phonemes for Piper; extra robotic impostor voices | GPL-3.0-or-later |
| SpeechBrain 1.0.3, PyTorch 2.5.1 (CPU) | ECAPA embeddings for the bench | Apache-2.0, BSD-3-Clause |
| faster-whisper 1.2.1, CTranslate2 4.9.1, Systran/faster-whisper-small.en @d1d751a5 | Real recognizer pass over the corpus | MIT |
| coremltools 9.0 | ECAPA conversion | BSD-3-Clause |
| numpy, scipy, pyworld, onnx, onnxruntime | Corpus DSP and Piper runtime | BSD / MIT |

Attribution for the synthetic voices: LibriTTS-R by Koizumi et al., CC BY 4.0
(http://www.openslr.org/141/), via Piper's `libritts_r` voice.

## Wake-word engines considered and rejected

- **openWakeWord** has an Apache-2.0 engine, but every pre-trained model, `hey_jarvis`
  included, is CC BY-NC-SA 4.0 because of its training data
  ([README](https://github.com/dscripka/openWakeWord#license),
  [issue 338](https://github.com/dscripka/openWakeWord/issues/338)). Non-commercial terms rule it
  out for an app that may be sold. A model trained by us would need its own clean data.
- **Porcupine** (Picovoice) ships "Jarvis" as a built-in keyword, but needs an AccessKey checked
  against Picovoice's servers; its free tier is non-commercial
  ([pricing](https://picovoice.ai/pricing/)), and Picovoice told free-tier users that their keys
  stop working after 30 June 2026 ([Home Assistant forum](https://community.home-assistant.io/t/fyi-picovoice-confirmed-free-tier-accesskeys-will-stop-working-after-june-30-2026/1012744)).
  Commercial plans start at $6,000 a year. A network licence check also breaks the on-device rule.

**Decision:** the wake word is found by the voice activity detector plus the on-device
recognizer (`KeywordSpotter`): every utterance is transcribed and accepted only if it starts
with "Jarvis". Nothing new to license, and the same model serves commands. The cost is power:
the recognizer runs on every utterance, not just after a cheap keyword model fires. A dedicated
keyword model can replace it behind `WakeWordDetector` once one with clean terms exists.
