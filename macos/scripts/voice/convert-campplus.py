#!/usr/bin/env python3
"""Converts the pinned CAM++ speaker model to Core ML, the second voice print the app fuses with ECAPA.

Usage:
    python3 scripts/voice/convert-campplus.py --out CAMPlus.mlpackage [--check CORPUS]

Source: WeSpeaker's VoxCeleb CAM++ (Wespeaker/wespeaker-voxceleb-campplus-LM, Apache-2.0 model
card; trained on VoxCeleb 2, as ECAPA is), the ONNX file fetched by eval-ecapa.py's pinned,
hashed download. WeSpeaker computes Kaldi filterbanks outside the network, so this script puts
them inside: framing, DC removal, pre-emphasis, the Hamming window and the 512-point DFT are
one linear map per 25 ms frame, so they become a single strided convolution, followed by the
power spectrum, Kaldi's 80 mel bands, the log and mean normalisation over time. The network is
WeSpeaker's own PyTorch CAM++ (wespeaker/models/campplus.py and pooling_layers.py, Apache-2.0,
fetched at a pinned commit and checked by SHA-256) with the checkpoint from the same pinned model
revision, traced together with that front end: input
"waveform" (1 x samples, 16 kHz mono, -1...1, 0.5 to 10 s), output "embedding" (1 x 512, not
normalised). --check compares the traced program with the reference path (torchaudio's Kaldi
filterbank and onnxruntime) on clips of a corpus; on macOS it also runs the converted model.
Requirements: scripts/voice/requirements-offline.txt plus coremltools==9.0.
"""
import argparse
import hashlib
import importlib.util
import json
from pathlib import Path
import platform
import sys
import types
import urllib.request

import numpy as np
import torch


WESPEAKER_COMMIT = "63d7a13731c7d4b1bc876571649bd3b3ca106e0d"
SOURCES = {
    "pooling_layers.py": "6762deebeb3be70e1c71b1e012c942e30636cd68388bb4d7dde85bf0010481b1",
    "campplus.py": "b1d6a3c39cdb9d85db8d7a7fe1885c39f6644663fd465db2592d2a63ed3a0d08",
}
CHECKPOINT = ("avg_model.pt", "3ced11d16c68ee4d1b9b8aea2494f56516d7cc07782d451fb437480ad00a6ac7")


def fetch(url, path, digest):
    if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
        return path
    print(f"Downloading {path.name}…", flush=True)
    data = urllib.request.urlopen(url, timeout=600).read()
    if hashlib.sha256(data).hexdigest() != digest:
        raise SystemExit(f"{path.name}: checksum mismatch")
    path.write_bytes(data)
    return path


def fcm_forward(self, x):
    """FCM.forward with the final reshape written as a flatten, which Core ML converts without integer shape arithmetic."""
    out = torch.nn.functional.relu(self.bn1(self.conv1(x.unsqueeze(1))))
    out = torch.nn.functional.relu(self.bn2(self.conv2(self.layer2(self.layer1(out)))))
    return out.flatten(1, 2)


def segment_pooling(self, x, seg_len: int = 100, stype: str = "avg"):
    """CAMLayer.seg_pooling (average over 100-frame segments, the last one partial, spread back over its frames)
    without ceil-mode pooling: zero-padded segment sums divided by how many real frames each segment holds."""
    frames = x.shape[-1]
    segments = (frames + seg_len - 1) // seg_len
    padded = torch.cat([x, torch.zeros_like(x[..., :1]).expand(-1, -1, seg_len - 1)], dim=-1)[..., : segments * seg_len]
    ones = torch.cat([torch.ones_like(x[:1, :1, :]), torch.zeros_like(x[:1, :1, :1]).expand(-1, -1, seg_len - 1)], dim=-1)[..., : segments * seg_len]
    sums = padded.reshape(x.shape[0], x.shape[1], -1, seg_len).sum(-1, keepdim=True)
    counts = ones.reshape(1, 1, -1, seg_len).sum(-1, keepdim=True)
    return (sums / counts).expand(-1, -1, -1, seg_len).flatten(2)[..., :frames]


def load_network(cache, revision):
    """WeSpeaker's CAM++ class, imported from the pinned source files, with the pinned checkpoint."""
    for name in ["wespeaker", "wespeaker.models"]:
        sys.modules.setdefault(name, types.ModuleType(name))
    for name, digest in SOURCES.items():
        path = fetch(f"https://raw.githubusercontent.com/wenet-e2e/wespeaker/{WESPEAKER_COMMIT}/wespeaker/models/{name}", cache / name, digest)
        module_name = f"wespeaker.models.{path.stem}"
        spec = importlib.util.spec_from_file_location(module_name, path)
        module = importlib.util.module_from_spec(spec)
        sys.modules[module_name] = module
        setattr(sys.modules["wespeaker.models"], path.stem, module)
        spec.loader.exec_module(module)
    checkpoint = fetch(f"https://huggingface.co/Wespeaker/wespeaker-voxceleb-campplus-LM/resolve/{revision}/{CHECKPOINT[0]}",
                       cache / CHECKPOINT[0], CHECKPOINT[1])
    campplus = sys.modules["wespeaker.models.campplus"]
    campplus.FCM.forward = fcm_forward
    campplus.CAMLayer.seg_pooling = segment_pooling
    network = campplus.CAMPPlus(feat_dim=80, embed_dim=512, pooling_func="TSTP")
    state = torch.load(checkpoint, map_location="cpu", weights_only=True)
    network.load_state_dict({k: v for k, v in state.items() if not k.startswith("projection")})
    return network.eval()


def load_eval():
    spec = importlib.util.spec_from_file_location("eval_ecapa", Path(__file__).with_name("eval-ecapa.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class KaldiFbank(torch.nn.Module):
    """torchaudio.compliance.kaldi.fbank(num_mel_bins=80, dither=0, window_type="hamming") on int16-scaled audio, then mean normalisation."""

    def __init__(self):
        super().__init__()
        import torchaudio
        length, shift, size = 400, 160, 512
        n = np.arange(length)
        frame = np.eye(length)
        frame = frame - frame.mean(axis=1, keepdims=True)
        shifted = np.concatenate([frame[:, :1], frame[:, :-1]], axis=1)
        frame = frame - 0.97 * shifted
        frame = frame * (0.54 - 0.46 * np.cos(2 * np.pi * n / (length - 1)))
        k = np.arange(size // 2 + 1)
        angle = 2 * np.pi * np.outer(n, k) / size
        real, imag = frame @ np.cos(angle), -(frame @ np.sin(angle))
        kernel = np.concatenate([real, imag], axis=1).T * 32768.0
        self.register_buffer("kernel", torch.from_numpy(kernel[:, None, :].astype(np.float32)))
        self.shift = shift
        self.bins = size // 2 + 1
        banks, _ = torchaudio.compliance.kaldi.get_mel_banks(80, size, 16000.0, 20.0, 0.0, 100.0, -500.0, 1.0)
        banks = torch.nn.functional.pad(banks, (0, 1))
        self.register_buffer("mel", banks.T.contiguous().float())

    def forward(self, waveform):
        spectrum = torch.nn.functional.conv1d(waveform.unsqueeze(1), self.kernel, stride=self.shift)
        real, imag = spectrum[:, : self.bins, :], spectrum[:, self.bins:, :]
        power = (real * real + imag * imag).transpose(1, 2)
        feats = torch.log(torch.clamp(torch.matmul(power, self.mel), min=1.1920928955078125e-07))
        return feats - feats.mean(dim=1, keepdim=True)


class Encoder(torch.nn.Module):
    def __init__(self, cache, revision):
        super().__init__()
        self.features = KaldiFbank()
        self.model = load_network(cache, revision)
        self.eval()

    def forward(self, waveform):
        return self.model(self.features(waveform)).reshape(1, -1)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--fp16", action="store_true")
    parser.add_argument("--check", type=Path, help="corpus whose clips are compared with the reference path")
    args = parser.parse_args()
    import coremltools as ct
    ev = load_eval()
    cache = ev.fetch_campplus(Path(ev.os.environ.get("TONYSTARK_VOICE_CACHE", Path.home() / ".cache" / "tonystark-voice")) / "campplus")
    encoder = Encoder(cache, ev.CAMPLUS_REVISION)
    example = torch.zeros(1, 32000)
    with torch.no_grad():
        traced = torch.jit.trace(encoder, example)
    if args.check:
        reference = ev.load_campplus(cache)
        manifest = json.loads((args.check / "manifest.json").read_text())
        clips = [c for c in manifest["clips"] if c["role"] != "negative"][:40]
        worst = 1.0
        for clip in clips:
            samples, rate = ev.read(args.check / clip["file"])
            a = max(0, int((clip["speechStart"] - 0.2) * rate)); b = min(len(samples), int((clip["speechEnd"] + 0.2) * rate))
            x = samples[a:b][:160000]
            want = reference(x)
            with torch.no_grad():
                got = traced(torch.from_numpy(x).unsqueeze(0)).numpy().ravel()
            worst = min(worst, float(np.dot(want, got / np.linalg.norm(got))))
        print(f"{len(clips)} clips: worst cosine of the traced program to the reference, {worst:.6f}")
        if worst < 0.999:
            sys.exit("traced model disagrees with the reference")
    mlmodel = ct.convert(
        traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14,
        inputs=[ct.TensorType(name="waveform", shape=(1, ct.RangeDim(8000, 160000, default=32000)), dtype=np.float32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        compute_precision=ct.precision.FLOAT16 if args.fp16 else ct.precision.FLOAT32)
    mlmodel.short_description = f"CAM++ speaker embedding, {ev.CAMPLUS_MODEL}, Apache-2.0"
    mlmodel.save(str(args.out))
    print(f"saved {args.out}")
    if args.check and platform.system() == "Darwin":
        worst = 1.0
        for clip in clips:
            samples, rate = ev.read(args.check / clip["file"])
            a = max(0, int((clip["speechStart"] - 0.2) * rate)); b = min(len(samples), int((clip["speechEnd"] + 0.2) * rate))
            x = samples[a:b][:160000]
            out = mlmodel.predict({"waveform": x.reshape(1, -1).astype(np.float32)})["embedding"].ravel()
            worst = min(worst, float(np.dot(reference(x), out / np.linalg.norm(out))))
        print(f"Core ML worst cosine to the reference: {worst:.6f}")
        if worst < 0.99:
            sys.exit("converted model disagrees with the reference")


if __name__ == "__main__":
    main()
