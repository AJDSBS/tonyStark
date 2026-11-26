#!/usr/bin/env python3
"""Converts the pinned ECAPA-TDNN speaker model to Core ML for the app.

Usage:
    python3 scripts/voice/convert-ecapa.py --out ECAPA.mlpackage [--check CORPUS]

The whole SpeechBrain encode path (80-band filterbank, sentence mean normalisation, ECAPA-TDNN)
is traced into one program: input "waveform" (1 x samples, 16 kHz mono, 0.5 to 10 s), output
"embedding" (1 x 192, not normalised; the app normalises). Weights stay float32 by default
(--fp16 halves the size). The source checkpoint is fetched by eval-ecapa.py's pinned, hashed
download. --check compares the traced program with SpeechBrain on clips of a corpus; on macOS
it also runs the converted model. Core ML prediction is not available on Linux, so a
conversion made there is checked only up to the traced program.
Requirements: scripts/voice/requirements-offline.txt plus coremltools==9.0.
"""
import argparse
import importlib.util
import json
from pathlib import Path
import platform
import sys

import numpy as np
import torch


def load_eval():
    spec = importlib.util.spec_from_file_location("eval_ecapa", Path(__file__).with_name("eval-ecapa.py"))
    module = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(module)
    return module


class Encoder(torch.nn.Module):
    def __init__(self, cache):
        super().__init__()
        from speechbrain.lobes.features import Fbank
        from speechbrain.lobes.models.ECAPA_TDNN import ECAPA_TDNN
        self.features = Fbank(n_mels=80)
        self.model = ECAPA_TDNN(input_size=80, channels=[1024, 1024, 1024, 1024, 3072], kernel_sizes=[5, 3, 3, 3, 1],
                                dilations=[1, 2, 3, 4, 1], attention_channels=128, lin_neurons=192)
        self.model.load_state_dict(torch.load(cache / "embedding_model.ckpt", map_location="cpu", weights_only=True))
        self.eval()

    def forward(self, waveform):
        feats = self.features(waveform)
        feats = feats - feats.mean(dim=1, keepdim=True)
        return self.model(feats).reshape(1, 192)


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--fp16", action="store_true")
    parser.add_argument("--check", type=Path, help="corpus whose clips are compared with SpeechBrain")
    args = parser.parse_args()
    import coremltools as ct
    ev = load_eval()
    cache = ev.fetch(Path(ev.os.environ.get("TONYSTARK_VOICE_CACHE", Path.home() / ".cache" / "tonystark-voice")) / "ecapa")
    encoder = Encoder(cache)
    example = torch.zeros(1, 32000)
    with torch.no_grad():
        traced = torch.jit.trace(encoder, example)
    mlmodel = ct.convert(
        traced, convert_to="mlprogram", minimum_deployment_target=ct.target.macOS14,
        inputs=[ct.TensorType(name="waveform", shape=(1, ct.RangeDim(8000, 160000, default=32000)), dtype=np.float32)],
        outputs=[ct.TensorType(name="embedding", dtype=np.float32)],
        compute_precision=ct.precision.FLOAT16 if args.fp16 else ct.precision.FLOAT32)
    mlmodel.short_description = f"ECAPA-TDNN speaker embedding, {ev.MODEL}, Apache-2.0"
    mlmodel.save(str(args.out))
    print(f"saved {args.out}")
    if not args.check:
        return
    reference = ev.load_model(cache)
    manifest = json.loads((args.check / "manifest.json").read_text())
    clips = [c for c in manifest["clips"] if c["role"] != "negative"][:40]
    worst_traced, worst_coreml = 1.0, None
    for clip in clips:
        samples, rate = ev.read(args.check / clip["file"])
        a = max(0, int((clip["speechStart"] - 0.2) * rate)); b = min(len(samples), int((clip["speechEnd"] + 0.2) * rate))
        x = samples[a:b][:160000]
        want = reference(x)
        with torch.no_grad():
            got = traced(torch.from_numpy(x).unsqueeze(0)).numpy().ravel()
        worst_traced = min(worst_traced, float(np.dot(want, got / np.linalg.norm(got))))
        if platform.system() == "Darwin":
            out = mlmodel.predict({"waveform": x.reshape(1, -1).astype(np.float32)})["embedding"].ravel()
            cosine = float(np.dot(want, out / np.linalg.norm(out)))
            worst_coreml = cosine if worst_coreml is None else min(worst_coreml, cosine)
    print(f"{len(clips)} clips: worst cosine to SpeechBrain, traced {worst_traced:.6f}"
          + (f", Core ML {worst_coreml:.6f}" if worst_coreml is not None else ", Core ML not run (needs macOS)"))
    if worst_traced < 0.999 or (worst_coreml is not None and worst_coreml < 0.99):
        sys.exit("converted model disagrees with SpeechBrain")


if __name__ == "__main__":
    main()
