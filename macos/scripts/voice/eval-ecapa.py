#!/usr/bin/env python3
"""Real ECAPA-TDNN speaker embeddings for every clip of a synthetic voice corpus, on CPU.

Usage:
    python3 scripts/voice/eval-ecapa.py --corpus voice-corpus --out embeddings-ecapa.json

The output feeds the same Swift scoring, calibration and gates as the portable embedder:
    tonystark-bench --suite voice --corpus voice-corpus --embeddings embeddings-ecapa.json

Model: speechbrain/spkrec-ecapa-voxceleb (Apache-2.0; trained on VoxCeleb 1+2), pinned to
a Hugging Face revision and verified by SHA-256. Features, sentence mean normalisation and
the embedding model are exactly SpeechBrain's EncoderClassifier.encode_batch path
(normalize=False), which is what SpeechBrain's own verification uses. Each clip is cropped
to its speech plus 0.2 s on each side, the span the app's voice activity detector hands over.
Requirements: scripts/voice/requirements-offline.txt. Not shipped with the app.
"""
import argparse
import hashlib
import json
import os
from pathlib import Path
import time
import urllib.request
import wave

import numpy as np
import torch

REVISION = "0f99f2d0ebe89ac095bcc5903c4dd8f72b367286"
FILES = {
    "embedding_model.ckpt": "0575cb64845e6b9a10db9bcb74d5ac32b326b8dc90352671d345e2ee3d0126a2",
    "hyperparams.yaml": "6f78854fa04ba59e761437b76a2575d3aba5e5016de3e9b69f0c9a5077fb1a41",
}
MODEL = f"speechbrain/spkrec-ecapa-voxceleb@{REVISION}"


def fetch(cache):
    cache.mkdir(parents=True, exist_ok=True)
    for name, digest in FILES.items():
        path = cache / name
        if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
            continue
        print(f"Downloading {name}…", flush=True)
        data = urllib.request.urlopen(f"https://huggingface.co/speechbrain/spkrec-ecapa-voxceleb/resolve/{REVISION}/{name}", timeout=600).read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise SystemExit(f"{name}: checksum mismatch")
        path.write_bytes(data)
    return cache


def load_model(cache):
    from speechbrain.lobes.features import Fbank
    from speechbrain.lobes.models.ECAPA_TDNN import ECAPA_TDNN
    from speechbrain.processing.features import InputNormalization
    features = Fbank(n_mels=80)
    normalize = InputNormalization(norm_type="sentence", std_norm=False)
    model = ECAPA_TDNN(input_size=80, channels=[1024, 1024, 1024, 1024, 3072], kernel_sizes=[5, 3, 3, 3, 1],
                       dilations=[1, 2, 3, 4, 1], attention_channels=128, lin_neurons=192)
    model.load_state_dict(torch.load(cache / "embedding_model.ckpt", map_location="cpu", weights_only=True))
    model.eval()

    def embed(samples):
        with torch.no_grad():
            wav = torch.from_numpy(samples).float().unsqueeze(0)
            lengths = torch.ones(1)
            feats = normalize(features(wav), lengths)
            vector = model(feats, lengths).squeeze().numpy().astype(np.float64)
        return vector / np.linalg.norm(vector)
    return embed


def read(path):
    with wave.open(str(path), "rb") as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0, w.getframerate()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--threads", type=int, default=os.cpu_count())
    parser.add_argument("--cache", type=Path, default=Path(os.environ.get("TONYSTARK_VOICE_CACHE", Path.home() / ".cache" / "tonystark-voice")) / "ecapa")
    args = parser.parse_args()
    torch.set_num_threads(args.threads)
    embed = load_model(fetch(args.cache))
    manifest = json.loads((args.corpus / "manifest.json").read_text())
    out, seconds, started = {}, 0.0, time.time()
    clips = [c for c in manifest["clips"] if c["role"] != "negative"]
    for clip in clips:
        samples, rate = read(args.corpus / clip["file"])
        a = max(0, int((clip["speechStart"] - 0.2) * rate)); b = min(len(samples), int((clip["speechEnd"] + 0.2) * rate))
        out[clip["id"]] = [round(float(v), 6) for v in embed(samples[a:b])]
        seconds += (b - a) / rate
    elapsed = time.time() - started
    args.out.write_text(json.dumps({"model": MODEL, "dimension": 192, "device": f"cpu ({args.threads} threads, torch {torch.__version__})",
                                    "embeddings": out}))
    print(f"{len(out)} clips, {seconds / 60:.1f} min of speech, {elapsed:.1f} s on CPU ({1000 * elapsed / max(1, len(out)):.0f} ms per clip, "
          f"real-time factor {elapsed / max(seconds, 1e-9):.3f})")


if __name__ == "__main__":
    main()
