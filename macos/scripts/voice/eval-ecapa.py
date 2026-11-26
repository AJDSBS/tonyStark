#!/usr/bin/env python3
"""Real speaker embeddings (ECAPA-TDNN fused with CAM++) for every clip of a synthetic voice corpus, on CPU.

Usage:
    python3 scripts/voice/eval-ecapa.py --corpus voice-corpus --out embeddings-ecapa.json

The output feeds the same Swift scoring, calibration and gates as the portable embedder:
    tonystark-bench --suite voice --corpus voice-corpus --embeddings embeddings-ecapa.json

Models, each pinned to a Hugging Face revision and verified by SHA-256:
- speechbrain/spkrec-ecapa-voxceleb (Apache-2.0; trained on VoxCeleb 1+2). Features, sentence
  mean normalisation and the embedding model are exactly SpeechBrain's
  EncoderClassifier.encode_batch path (normalize=False), which is what SpeechBrain's own
  verification uses.
- Wespeaker/wespeaker-voxceleb-campplus-LM (Apache-2.0; trained on VoxCeleb 2), run with
  onnxruntime on torchaudio's Kaldi filterbank with mean normalisation, as WeSpeaker does.
--model ecapa (the default, what the app ships) writes ECAPA alone. --model fused writes each
clip's two L2-normalised embeddings concatenated and scaled by 1/sqrt(2), exactly as Voice's
ConcatenatedSpeakerEmbedder does, so a cosine is the mean of the two models' cosines. Fused
scored better on the development seeds but failed CI's seed-1 FAR gate, so it is not shipped
(Sources/Voice/README.md, Choosing the operating point).
Each clip is cropped to its speech plus 0.2 s on each side, the span the app's voice activity
detector hands over.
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
CAMPLUS_REVISION = "c5e01c6fcffcce160861e7e79782828320192b5c"
CAMPLUS_FILE = "voxceleb_CAM++_LM.onnx"
CAMPLUS_SHA256 = "1068e4ac3a76bb9c769e6816ef30bf89363f6e966f1d938210cb8ed4038f8e93"
CAMPLUS_MODEL = f"Wespeaker/wespeaker-voxceleb-campplus-LM@{CAMPLUS_REVISION}"
FUSED_MODEL = f"{MODEL}+{CAMPLUS_MODEL}"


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


def fetch_campplus(cache):
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / CAMPLUS_FILE
    if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == CAMPLUS_SHA256:
        return cache
    print(f"Downloading {CAMPLUS_FILE}…", flush=True)
    url = f"https://huggingface.co/Wespeaker/wespeaker-voxceleb-campplus-LM/resolve/{CAMPLUS_REVISION}/{CAMPLUS_FILE.replace('+', '%2B')}"
    data = urllib.request.urlopen(url, timeout=600).read()
    if hashlib.sha256(data).hexdigest() != CAMPLUS_SHA256:
        raise SystemExit(f"{CAMPLUS_FILE}: checksum mismatch")
    path.write_bytes(data)
    return cache


def load_campplus(cache, threads=1):
    import onnxruntime
    import torchaudio
    options = onnxruntime.SessionOptions()
    options.intra_op_num_threads = threads
    session = onnxruntime.InferenceSession(str(cache / CAMPLUS_FILE), options, providers=["CPUExecutionProvider"])
    name = session.get_inputs()[0].name

    def embed(samples):
        wav = torch.from_numpy(np.asarray(samples, dtype=np.float32)).unsqueeze(0) * 32768.0
        feats = torchaudio.compliance.kaldi.fbank(wav, num_mel_bins=80, frame_length=25, frame_shift=10, dither=0.0,
                                                  sample_frequency=16000, window_type="hamming")
        feats = feats - feats.mean(dim=0)
        vector = session.run(None, {name: feats.unsqueeze(0).numpy()})[0].ravel().astype(np.float64)
        return vector / np.linalg.norm(vector)
    return embed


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


AUGMENTATIONS = ["noise 20 dB", "noise 10 dB", "reverb 0.4 s", "quiet -15 dB + noise 25 dB", "reverb 0.25 s + noise 15 dB"]


def pink(n, rng):
    spectrum = np.fft.rfft(rng.standard_normal(n))
    spectrum /= np.sqrt(np.maximum(np.arange(len(spectrum)), 1))
    noise = np.fft.irfft(spectrum, n)
    return noise / (np.std(noise) + 1e-12)


def with_noise(x, snr, rng):
    return x + pink(len(x), rng) * np.sqrt(np.mean(x ** 2) / 10 ** (snr / 10))


def with_reverb(x, rt60, rate, rng):
    t = np.arange(int(rt60 * rate)) / rate
    response = rng.standard_normal(len(t)) * np.exp(-6.9 * t / rt60)
    response[0] = 1.0
    wet = np.convolve(x, response)[: len(x)]
    return wet * np.sqrt(np.mean(x ** 2) / (np.mean(wet ** 2) + 1e-12))


def augment(x, rate, k, seed):
    """Copies of a clip under the conditions commands are spoken in: noise, reverb, a quiet voice."""
    rng = np.random.default_rng(seed)
    if k == 0: return with_noise(x, 20, rng)
    if k == 1: return with_noise(x, 10, rng)
    if k == 2: return with_reverb(x, 0.4, rate, rng)
    if k == 3: return with_noise(x * 10 ** (-15 / 20), 25, rng)
    return with_noise(with_reverb(x, 0.25, rate, rng), 15, rng)


def read(path):
    with wave.open(str(path), "rb") as w:
        return np.frombuffer(w.readframes(w.getnframes()), dtype="<i2").astype(np.float32) / 32768.0, w.getframerate()


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--corpus", required=True, type=Path)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--threads", type=int, default=os.cpu_count())
    parser.add_argument("--augment", type=int, default=0, choices=range(len(AUGMENTATIONS) + 1),
                        help="also embed this many augmented copies of each enrollment clip, keyed <id>~aug<k>")
    parser.add_argument("--augment-roles", default="enroll", help="comma-separated roles whose clips get augmented copies")
    parser.add_argument("--only-augmented", action="store_true", help="embed only clips of the augmented roles (and their copies)")
    parser.add_argument("--model", default="ecapa", choices=["ecapa", "fused"])
    parser.add_argument("--cache", type=Path, default=Path(os.environ.get("TONYSTARK_VOICE_CACHE", Path.home() / ".cache" / "tonystark-voice")))
    args = parser.parse_args()
    torch.set_num_threads(args.threads)
    ecapa = load_model(fetch(args.cache / "ecapa"))
    if args.model == "fused":
        campplus = load_campplus(fetch_campplus(args.cache / "campplus"), args.threads)
        embed = lambda samples: np.concatenate([ecapa(samples), campplus(samples)]) / np.sqrt(2)
    else:
        embed = ecapa
    manifest = json.loads((args.corpus / "manifest.json").read_text())
    out, seconds, started = {}, 0.0, time.time()
    roles = set(args.augment_roles.split(","))
    clips = [c for c in manifest["clips"] if c["role"] != "negative" and (c["role"] in roles or not args.only_augmented)]
    for index, clip in enumerate(clips):
        samples, rate = read(args.corpus / clip["file"])
        a = max(0, int((clip["speechStart"] - 0.2) * rate)); b = min(len(samples), int((clip["speechEnd"] + 0.2) * rate))
        out[clip["id"]] = [round(float(v), 6) for v in embed(samples[a:b])]
        seconds += (b - a) / rate
        if clip["role"] in roles:
            for k in range(args.augment):
                copy = augment(samples[a:b].astype(np.float64), rate, k, seed=1000 * index + k).astype(np.float32)
                out[f"{clip['id']}~aug{k}"] = [round(float(v), 6) for v in embed(copy)]
    elapsed = time.time() - started
    args.out.write_text(json.dumps({"model": FUSED_MODEL if args.model == "fused" else MODEL, "dimension": len(next(iter(out.values()))), "device": f"cpu ({args.threads} threads, torch {torch.__version__})",
                                    "embeddings": out}))
    print(f"{len(out)} clips, {seconds / 60:.1f} min of speech, {elapsed:.1f} s on CPU ({1000 * elapsed / max(1, len(out)):.0f} ms per clip, "
          f"real-time factor {elapsed / max(seconds, 1e-9):.3f})")


if __name__ == "__main__":
    main()
