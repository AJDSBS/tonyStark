#!/usr/bin/env python3
"""Real speech recognition over every clip of a synthetic voice corpus, on CPU.

Usage:
    python3 scripts/voice/eval-asr.py --corpus voice-corpus --out transcripts.json [--model small.en]

The output replaces the ASR error model in the voice bench, so wake-word recall, false wakes
and command routing are measured on what a real Whisper model heard:
    tonystark-bench --suite voice --corpus voice-corpus --transcripts transcripts.json

Model: OpenAI Whisper (MIT) in the CTranslate2 conversion by Systran (MIT), pinned to a
Hugging Face revision. The app runs the same weights family through WhisperKit on the
Neural Engine; this script is the CPU stand-in, so its latency is not the app's latency.
Each speech segment of a clip is transcribed on its own, padded by 0.2 s like the span the
voice activity detector hands over, and its word times are moved back onto the clip. Whisper
stretches the first word over any leading silence, so transcribing whole clips would put
"Jarvis" too early and end it too late. The app streams partials, which this does not model.
Requirements: scripts/voice/requirements-offline.txt. Not shipped with the app.
"""
import argparse
import json
import os
from pathlib import Path
import re
import time
import wave

import numpy as np

MODELS = {
    "small.en": ("Systran/faster-whisper-small.en", "d1d751a5f8271d482d14ca55d9e2deeebbae577f"),
    "base.en": ("Systran/faster-whisper-base.en", "3d3d5dee26484f91867d81cb899cfcf72b96be6c"),
}
PROMPT = "Jarvis,"


def read(path):
    with wave.open(str(path), "rb") as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0, w.getframerate()


def words(text):
    return re.findall(r"[a-z0-9']+", text.lower())


def edit_distance(a, b):
    row = list(range(len(b) + 1))
    for i, x in enumerate(a, 1):
        prev, row[0] = row[0], i
        for j, y in enumerate(b, 1):
            prev, row[j] = row[j], min(row[j] + 1, row[j - 1] + 1, prev + (x != y))
    return row[-1]


def main():
    from faster_whisper import WhisperModel
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--model", default="small.en", choices=sorted(MODELS))
    parser.add_argument("--threads", type=int, default=os.cpu_count())
    parser.add_argument("--prompt", action="store_true", help=f"bias the decoder with the initial prompt {PROMPT!r}")
    args = parser.parse_args()
    repo, revision = MODELS[args.model]
    model = WhisperModel(repo, device="cpu", compute_type="int8", cpu_threads=args.threads, revision=revision)
    manifest = json.loads((args.corpus / "manifest.json").read_text())
    out, seconds, started, errors, reference = {}, 0.0, time.time(), 0, 0
    for clip in manifest["clips"]:
        if clip["role"] == "enroll":
            continue
        samples, rate = read(args.corpus / clip["file"])
        heard = []
        for segment in clip["segments"]:
            a = max(0, int((segment["start"] - 0.2) * rate)); b = min(len(samples), int((segment["end"] + 0.2) * rate))
            decoded, _ = model.transcribe(samples[a:b], language="en", beam_size=5, word_timestamps=True,
                                          condition_on_previous_text=False, vad_filter=False,
                                          initial_prompt=PROMPT if args.prompt else None)
            heard += [(w, a / rate) for s in decoded for w in (s.words or [])]
            seconds += (b - a) / rate
        text = "".join(w.word for w, _ in heard).strip()
        out[clip["id"]] = {"text": text, "words": [{"word": w.word.strip(), "start": round(w.start + offset, 3),
                                                    "end": round(w.end + offset, 3), "probability": round(w.probability, 4)}
                                                   for w, offset in heard]}
        said = words(clip["text"])
        errors += edit_distance(said, words(text)); reference += len(said)
    elapsed = time.time() - started
    name = f"whisper-{args.model}@{revision[:8]} (faster-whisper int8, cpu {args.threads} threads{', prompted' if args.prompt else ''})"
    args.out.write_text(json.dumps({"model": name, "transcripts": out}))
    print(f"{len(out)} clips, {seconds / 60:.1f} min of speech, WER {errors / max(1, reference):.3f}, "
          f"{elapsed:.0f} s on CPU (real-time factor {elapsed / max(seconds, 1e-9):.3f})")


if __name__ == "__main__":
    main()
