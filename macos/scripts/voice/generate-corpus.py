#!/usr/bin/env python3
"""Generate the synthetic voice corpus that tonystark-bench --suite voice scores.

Usage:
    python3 scripts/voice/generate-corpus.py --out voice-corpus --seeds 1,2,3 [--dev]

Every clip is 16 kHz mono 16-bit PCM under OUT/audio, described in OUT/manifest.json
(format: Sources/VoiceSimulation/README.md). The same seeds produce the same corpus on
the same machine; on another CPU the neural TTS can differ in the last bits, which moves
scores by a hair but never changes the protocol.

Voices: Piper's en_US-libritts_r-medium multi-speaker model (904 LibriTTS-R speakers),
downloaded once from a pinned Hugging Face revision and verified by SHA-256, plus
espeak-ng voice variants. Speakers are split into disjoint pools (owners, impostors,
cohort, babble) by speaker number, so no impostor or babble voice is ever an owner or a
calibration-cohort voice. Conditions: babble, white, pink, fan and music-like noise at
5 to 30 dB SNR, synthetic room impulse responses at RT60 0 to 0.7 s, level changes,
WORLD-vocoder pitch and formant shifts of the owner's voice (hard impostors) and a
band-limited loudspeaker-and-room path (replay).

Requires: espeak-ng (apt) and the packages in scripts/voice/requirements-corpus.txt.
The tool runs offline after the first download and never ships with the app.
"""
import argparse
import hashlib
import json
import math
import os
from pathlib import Path
import shutil
import subprocess
import sys
import tempfile
import urllib.request
import wave

import numpy as np
from scipy import signal

SR = 16000
PIPER_REVISION = "5ec43b186ef915a195d3ddbcfd9916e76c503c3f"
PIPER_BASE = f"https://huggingface.co/rhasspy/piper-voices/resolve/{PIPER_REVISION}/en/en_US/libritts_r/medium/"
PIPER_FILES = {
    "en_US-libritts_r-medium.onnx": "10bb85e071d616fcf4071f369f1799d0491492ab3c5d552ec19fb548fac13195",
    "en_US-libritts_r-medium.onnx.json": "b471dc60d2d8335e819c393d196d6fbf792817f40051257b269878505bc9afb3",
}

# Must match EnrollmentPrompts.standard in Sources/Voice/Enrollment.swift; the bench checks.
ENROLLMENT = [
    "Jarvis, show me the weather for this weekend.",
    "The quick brown fox jumps over the lazy dog.",
    "Please call Stella and ask her to bring these things from the store.",
    "Six thick thistle sticks sat beside the zoo gate.",
    "Jarvis, open my calendar and move the meeting to Thursday.",
    "Bright vixens jump while dozy fowl quack.",
    "A shy cowboy measured the huge orange pumpkin.",
    "Jarvis, turn the music down and pause the video.",
    "We watched yellow ships pull away from the harbor at noon.",
    "Judge Rachel put the beige treasure in a wooden box.",
]
# Short phrases like the commands themselves, read after the ten above. They are rendered after
# every other clip of a seed, so the clips the ten-phrase protocol made stay byte-identical.
ENROLLMENT_SHORT = [
    "Jarvis.",
    "Jarvis, lock the screen.",
    "Hey Jarvis, show me my downloads folder.",
    "Jarvis, zoom in on that photo.",
    "Okay, Jarvis, go back.",
    "Yes, that's right.",
]

COMMANDS = [
    "close the window", "close this window", "close this tab", "open a new tab", "open safari",
    "open the mail app", "switch to finder", "switch to music", "quit spotify", "minimize this window",
    "turn the volume up", "turn it down a bit", "volume down three", "mute", "pause the music",
    "play", "next song", "skip this track", "go to the previous track", "scroll down",
    "scroll up a little", "scroll down five times", "show mission control", "show the desktop",
    "undo that", "copy this", "paste it", "select all", "save the file", "delete it",
    "send the message", "make it full screen", "hide this app", "open notes", "put that there",
    "move this here", "click here", "open a new window", "redo", "go to full screen",
]

SENTENCES = [
    "I think we should leave a little earlier tomorrow morning.",
    "The train was delayed again because of the snow.",
    "Did you remember to water the plants on the balcony?",
    "My brother is visiting next month with his two kids.",
    "There is a new bakery on the corner that opens at six.",
    "We need more coffee filters and a bag of rice.",
    "The meeting ran long, so I missed lunch completely.",
    "Can you believe how warm it was last weekend?",
    "She painted the fence blue and the gate a deep green.",
    "The library closes early on public holidays.",
    "He spent the whole afternoon fixing his old bicycle.",
    "Our flight lands just after midnight on Friday.",
    "The soup needs a pinch more salt and some pepper.",
    "I left my umbrella on the bus this morning.",
    "They are building a bridge across the river downtown.",
    "Turn left at the second light and park behind the shop.",
    "The children laughed at the puppet show for an hour.",
    "This keyboard is much quieter than my last one.",
    "We could watch a movie or go for a walk instead.",
    "The report is due at the end of next week.",
    "A strong wind knocked over the recycling bins.",
    "Grandma sent us a box of homemade cookies.",
    "The museum has a new exhibit about ancient ships.",
    "Please keep the noise down after ten at night.",
    "I would rather take the stairs than wait for the lift.",
    "The garden looks lovely after all that rain.",
    "Remind me to call the dentist about my appointment.",
    "The score was tied until the very last minute.",
    "He ordered a pizza with mushrooms and olives.",
    "Let's meet at the station at half past four.",
]

# Words that sound like the wake word but are not it. Jervis is a homophone in British
# English, so it is deliberately absent.
NEAR_MISS = [
    "I need to service the car this week.", "I'm a little nervous about the exam.",
    "Travis said he would be late.", "Pass me that jar of peas, please.",
    "The Jarvik heart was a famous invention.", "The harvest was early this year.",
    "Davis won the match in straight sets.", "Marvin is coming over for dinner.",
    "Those jars of jam are for the fair.", "Mavis bakes the best bread in town.",
    "The garbage truck comes on Tuesdays.", "Charles is starving after practice.",
    "Our service provider is down again.", "Purvis Street is closed for repairs.",
    "Ask Jarrod if he has the keys.", "The jarring noise woke me up.",
]

ESPEAK_VOICES = [f"en-us+m{i}" for i in range(1, 8)] + [f"en-us+f{i}" for i in range(1, 5)] + [
    "en-gb+m3", "en-gb-x-rp+f2", "en-gb-scotland+m2", "en-029+m4", "en-us+croak", "en-us+klatt3",
    "en-gb-x-gbclan+f3", "en-us+Andy", "en-us+annie", "en-us+edward", "en-us+linda", "en-us+max",
]


def stable_hash(*parts):
    digest = hashlib.sha256("|".join(str(p) for p in parts).encode()).digest()
    return int.from_bytes(digest[:8], "little")


def rng_for(*parts):
    return np.random.default_rng(stable_hash(*parts))


def fetch_piper(cache):
    cache.mkdir(parents=True, exist_ok=True)
    for name, digest in PIPER_FILES.items():
        path = cache / name
        if path.exists() and hashlib.sha256(path.read_bytes()).hexdigest() == digest:
            continue
        print(f"Downloading {name}…", flush=True)
        data = urllib.request.urlopen(PIPER_BASE + name, timeout=300).read()
        if hashlib.sha256(data).hexdigest() != digest:
            raise SystemExit(f"{name}: checksum mismatch")
        path.write_bytes(data)
    seeded = cache / "seeded.onnx"
    if not seeded.exists():
        import onnx
        from onnx import helper
        model = onnx.load(str(cache / "en_US-libritts_r-medium.onnx"))
        index = 0
        for node in model.graph.node:
            if node.op_type.startswith("Random"):
                for attribute in list(node.attribute):
                    if attribute.name == "seed":
                        node.attribute.remove(attribute)
                node.attribute.append(helper.make_attribute("seed", float(1000 + index)))
                index += 1
        onnx.save(model, str(seeded))
        shutil.copy(cache / "en_US-libritts_r-medium.onnx.json", cache / "seeded.onnx.json")
    return seeded


class Voices:
    """Piper speakers and espeak-ng voices, both returning float32 audio at 16 kHz."""

    def __init__(self, model_path):
        from piper import PiperVoice
        self.model_path = model_path
        self.piper = PiperVoice.load(str(model_path))

    def restart(self):
        from piper import PiperVoice
        self.piper = PiperVoice.load(str(self.model_path))

    def say(self, speaker, text, rng):
        if speaker.startswith("piper:"):
            from piper import SynthesisConfig
            sid = int(speaker.split(":")[-1])
            config = SynthesisConfig(speaker_id=sid, length_scale=float(rng.uniform(0.88, 1.15)),
                                     noise_scale=float(rng.uniform(0.55, 0.8)), noise_w_scale=float(rng.uniform(0.6, 0.95)))
            audio = np.concatenate([c.audio_float_array for c in self.piper.synthesize(text, syn_config=config)])
            source_rate = self.piper.config.sample_rate
        else:
            voice = speaker.split(":", 1)[1]
            with tempfile.NamedTemporaryFile(suffix=".wav") as handle:
                subprocess.run(["espeak-ng", "-v", voice, "-p", str(int(rng.uniform(30, 70))), "-s", str(int(rng.uniform(140, 185))),
                                "-w", handle.name, text], check=True, capture_output=True)
                audio, source_rate = read_wav(handle.name)
        audio = signal.resample_poly(audio.astype(np.float64), SR, source_rate) if source_rate != SR else audio.astype(np.float64)
        return trim(audio)


def read_wav(path):
    with wave.open(path, "rb") as w:
        rate, frames = w.getframerate(), w.readframes(w.getnframes())
    return np.frombuffer(frames, dtype="<i2").astype(np.float64) / 32768.0, rate


def write_wav(path, audio):
    pcm = np.clip(np.round(audio * 32767.0), -32768, 32767).astype("<i2")
    with wave.open(str(path), "wb") as w:
        w.setnchannels(1); w.setsampwidth(2); w.setframerate(SR); w.writeframes(pcm.tobytes())


def trim(audio):
    """Cuts the synthesizer's silence so segment times are where speech starts and stops."""
    hop = SR // 100
    frames = len(audio) // hop
    if frames == 0:
        return audio
    rms = np.sqrt(np.mean(audio[: frames * hop].reshape(frames, hop) ** 2, axis=1) + 1e-12)
    level = 20 * np.log10(rms)
    active = np.where(level > max(-55.0, level.max() - 38.0))[0]
    if len(active) == 0:
        return audio
    return audio[active[0] * hop: (active[-1] + 1) * hop]


def rms(x):
    return float(np.sqrt(np.mean(x ** 2) + 1e-20))


def room_impulse(rt60, rng):
    if rt60 < 0.05:
        return np.array([1.0])
    length = int(SR * min(1.2, max(0.06, rt60 * 1.3)))
    t = np.arange(length) / SR
    tail = rng.standard_normal(length) * np.exp(-6.9 * t / rt60)
    b, a = signal.butter(1, rng.uniform(3500, 7000) / (SR / 2))
    tail = signal.lfilter(b, a, tail)
    tail[: int(0.004 * SR)] = 0
    h = tail * rng.uniform(0.25, 0.55) * math.sqrt(0.05 / rt60)
    for _ in range(6):
        h[int(rng.uniform(0.004, 0.03) * SR)] += rng.uniform(0.15, 0.45) * rng.choice([-1, 1])
    h[0] = 1.0
    return h


def colored_noise(n, exponent, rng):
    spectrum = np.fft.rfft(rng.standard_normal(n))
    f = np.fft.rfftfreq(n, 1 / SR)
    f[0] = f[1]
    noise = np.fft.irfft(spectrum / f ** (exponent / 2), n)
    return noise / rms(noise)


def fan_noise(n, rng):
    noise = colored_noise(n, 2.0, rng)
    b, a = signal.butter(2, rng.uniform(300, 900) / (SR / 2))
    noise = signal.lfilter(b, a, noise)
    t = np.arange(n) / SR
    hum = rng.uniform(60, 130)
    for k in range(1, 5):
        noise += 0.3 / k * np.sin(2 * np.pi * hum * k * t + rng.uniform(0, 6.3)) * (1 + 0.1 * np.sin(2 * np.pi * 0.7 * t))
    return noise / rms(noise)


def music_noise(n, rng):
    t = np.arange(n) / SR
    out = np.zeros(n)
    position = 0
    while position < n:
        length = int(SR * rng.choice([0.25, 0.375, 0.5]))
        root = 110 * 2 ** (rng.integers(0, 24) / 12)
        envelope = np.exp(-np.arange(min(length, n - position)) / (SR * 0.35))
        for interval in [0, 4, 7, rng.choice([10, 11, 12])]:
            f = root * 2 ** (interval / 12)
            for k in range(1, 4):
                out[position: position + len(envelope)] += envelope / k * np.sin(2 * np.pi * f * k * t[position: position + len(envelope)])
        burst = min(int(0.03 * SR), n - position)
        out[position: position + burst] += rng.standard_normal(burst) * 0.6 * np.exp(-np.arange(burst) / 80)
        position += length
    return out / rms(out)


class Babble:
    def __init__(self, voices, seed, speakers):
        rng = rng_for("babble", seed)
        parts = []
        for i, speaker in enumerate(speakers):
            text = SENTENCES[int(rng.integers(0, len(SENTENCES)))]
            parts.append(voices.say(speaker, text, rng_for("babble-say", seed, i)))
            parts.append(np.zeros(int(SR * rng.uniform(0.05, 0.3))))
        self.track = np.concatenate(parts)

    def noise(self, n, rng, talkers=6):
        out = np.zeros(n)
        for _ in range(talkers):
            start = int(rng.integers(0, len(self.track)))
            looped = np.tile(self.track, int(np.ceil((n + start) / len(self.track))) + 1)
            out += looped[start: start + n] * rng.uniform(0.6, 1.0)
        return out / rms(out)


def make_noise(kind, n, rng, babble):
    if kind == "white":
        return rng.standard_normal(n)
    if kind == "pink":
        return colored_noise(n, 1.0, rng)
    if kind == "fan":
        return fan_noise(n, rng)
    if kind == "music":
        return music_noise(n, rng)
    if kind == "babble":
        return babble.noise(n, rng)
    if kind == "tv":
        mix = babble.noise(n, rng, talkers=3) + 0.7 * music_noise(n, rng)
        return mix / rms(mix)
    raise ValueError(kind)


CONDITIONS = [
    ("clean", 0.18, None, None, 0.0),
    ("quiet", 0.30, (22, 30), ("pink", "fan", "white"), (0.15, 0.3)),
    ("office", 0.32, (13, 20), ("babble", "fan", "music", "pink"), (0.3, 0.5)),
    ("noisy", 0.20, (6, 11), ("babble", "music", "white", "fan"), (0.4, 0.7)),
]


def draw_condition(rng, mild=False):
    if mild:
        return ("quiet", float(rng.uniform(24, 32)), str(rng.choice(["pink", "fan"])), float(rng.uniform(0.0, 0.25)))
    names = [c[0] for c in CONDITIONS]
    index = int(rng.choice(len(CONDITIONS), p=[c[1] for c in CONDITIONS]))
    name, _, snr, kinds, rt = CONDITIONS[index]
    if snr is None:
        return (name, None, None, 0.0)
    return (name, float(rng.uniform(*snr)), str(rng.choice(kinds)), float(rng.uniform(*rt)))


def render(segments, condition, rng, babble, lead=(0.3, 0.9), tail=(1.1, 1.5)):
    """Places the segments in time, then applies room, noise and level; returns audio and segment times."""
    _, snr, kind, rt60 = condition
    pieces, times, cursor = [np.zeros(int(SR * rng.uniform(*lead)))], [], 0.0
    cursor = len(pieces[0]) / SR
    for index, (text, audio, gap, speaker) in enumerate(segments):
        if index > 0:
            pieces.append(np.zeros(int(SR * gap)))
            cursor += int(SR * gap) / SR
        times.append({"text": text, "start": round(cursor, 4), "end": round(cursor + len(audio) / SR, 4), "speaker": speaker})
        pieces.append(audio / max(rms(audio), 1e-6) * 0.1)
        cursor += len(audio) / SR
    pieces.append(np.zeros(int(SR * rng.uniform(*tail))))
    clean = np.concatenate(pieces)
    wet = signal.fftconvolve(clean, room_impulse(rt60, rng))[: len(clean)] if rt60 > 0 else clean
    speech = np.concatenate([wet[int(s["start"] * SR): int(s["end"] * SR)] for s in times])
    mix = wet
    if snr is not None:
        noise = make_noise(kind, len(wet), rng, babble)
        mix = wet + noise * rms(speech) / (10 ** (snr / 20))
    target = 10 ** (rng.uniform(-30, -14) / 20)
    mix = mix * target / max(rms(speech), 1e-9)
    peak = np.max(np.abs(mix))
    if peak > 0.98:
        mix = mix * 0.98 / peak
    return mix, times


def world_shift(audio, f0_ratio, formant_ratio):
    import pyworld
    x = np.ascontiguousarray(audio.astype(np.float64))
    f0, t = pyworld.dio(x, SR, frame_period=5.0)
    f0 = pyworld.stonemask(x, f0, t, SR)
    sp = pyworld.cheaptrick(x, f0, t, SR)
    ap = pyworld.d4c(x, f0, t, SR)
    bins = np.arange(sp.shape[1])
    warped = np.empty_like(sp)
    for i in range(sp.shape[0]):
        warped[i] = np.interp(bins / formant_ratio, bins, sp[i], right=sp[i, -1])
    return trim(pyworld.synthesize(f0 * f0_ratio, np.ascontiguousarray(warped), ap, SR, frame_period=5.0))


def loudspeaker(audio, rng):
    b, a = signal.butter(4, [rng.uniform(180, 320) / (SR / 2), rng.uniform(5000, 7200) / (SR / 2)], btype="band")
    y = signal.lfilter(b, a, audio)
    y = np.tanh(y / rms(y) * rng.uniform(0.08, 0.2) * 3)
    w0 = rng.uniform(1000, 3000) / (SR / 2)
    b, a = signal.iirpeak(w0, 2.0)
    return y + 0.4 * signal.lfilter(b, a, y)


def pools(seed):
    rng = rng_for("pools", seed)
    ids = np.arange(904)
    owners = rng.permutation(ids[ids % 7 == 0])
    cohort = rng.permutation(ids[(ids % 7 == 1) | (ids % 7 == 2)])
    impostors = rng.permutation(ids[(ids % 7 >= 3) & (ids % 7 <= 5)])
    babble = rng.permutation(ids[ids % 7 == 6])
    return owners, cohort, impostors, babble


def generate(out, seeds, voices, scale, dev):
    audio_dir = out / "audio"
    audio_dir.mkdir(parents=True, exist_ok=True)
    clips = []

    def emit(clip_id, role, speaker, owner, segments, condition, rng, split, extra=None, lead=(0.3, 0.9)):
        mix, times = render(segments, condition, rng, babble, lead=lead)
        name = f"audio/{clip_id}.wav"
        write_wav(out / name, mix)
        clip = {"id": clip_id, "file": name, "role": role, "speaker": speaker, "owner": owner,
                "text": " ".join(s["text"] for s in times), "segments": times,
                "speechStart": times[0]["start"], "speechEnd": times[-1]["end"], "duration": round(len(mix) / SR, 4),
                "condition": condition[0], "snrDb": None if condition[1] is None else round(condition[1], 2),
                "noise": condition[2], "rt60": round(condition[3], 3), "seed": seed, "set": split}
        if extra:
            clip.update(extra)
        clips.append(clip)

    def wake_utterance(speaker, command, rng, transform=None):
        keyword = voices.say(speaker, "Jarvis.", rng)
        body = voices.say(speaker, command + ".", rng)
        if transform:
            keyword, body = transform(keyword), transform(body)
        gap = float(rng.choice([rng.uniform(0.05, 0.15), rng.uniform(0.2, 0.6)]))
        return [("jarvis", keyword, 0.0, speaker), (command, body, gap, speaker)]

    count = lambda n: max(1, int(round(n * scale)))
    for seed in seeds:
        voices.restart()
        split = "dev" if dev else "test"
        owners, cohort, impostors, babble_ids = pools(seed)
        babble = Babble(voices, seed, [f"piper:{i}" for i in babble_ids[:14]])
        prefix = f"s{seed}"
        for o in range(count(3)):
            owner, speaker = f"{prefix}o{o}", f"piper:{owners[o]}"
            for i, prompt in enumerate(ENROLLMENT):
                rng = rng_for(prefix, owner, "enroll", i)
                emit(f"{owner}-enroll-{i:02d}", "enroll", speaker, owner, [(prompt.rstrip("."), voices.say(speaker, prompt, rng), 0, speaker)],
                     draw_condition(rng, mild=True), rng, split)
            for i in range(count(24)):
                rng = rng_for(prefix, owner, "owner", i)
                command = COMMANDS[int(rng.integers(0, len(COMMANDS)))]
                emit(f"{owner}-owner-{i:02d}", "owner", speaker, owner, wake_utterance(speaker, command, rng), draw_condition(rng), rng, split)
            for i in range(count(9)):
                rng = rng_for(prefix, owner, "hard", i)
                command = COMMANDS[int(rng.integers(0, len(COMMANDS)))]
                kind = ["pitch", "formant", "both"][i % 3]
                f0 = float(rng.choice([rng.uniform(0.72, 0.86), rng.uniform(1.16, 1.35)])) if kind != "formant" else 1.0
                formant = float(rng.choice([rng.uniform(0.86, 0.93), rng.uniform(1.07, 1.15)])) if kind != "pitch" else 1.0
                segments = wake_utterance(speaker, command, rng, transform=lambda a: world_shift(a, f0, formant))
                emit(f"{owner}-hard-{i:02d}", "hard_impostor", speaker + f"~f0x{f0:.2f}~fmx{formant:.2f}", owner, segments,
                     draw_condition(rng), rng, split, {"shift": kind})
            for i in range(count(6)):
                rng = rng_for(prefix, owner, "replay", i)
                command = COMMANDS[int(rng.integers(0, len(COMMANDS)))]
                segments = wake_utterance(speaker, command, rng, transform=lambda a: loudspeaker(a, rng))
                condition = ("replay", float(rng.uniform(18, 30)), str(rng.choice(["pink", "fan"])), float(rng.uniform(0.3, 0.6)))
                emit(f"{owner}-replay-{i:02d}", "replay", speaker + "~loudspeaker", owner, segments, condition, rng, split)
            for i in range(count(6)):
                rng = rng_for(prefix, owner, "nearmiss", i)
                text = NEAR_MISS[int(rng.integers(0, len(NEAR_MISS)))] if i % 2 == 0 else SENTENCES[int(rng.integers(0, len(SENTENCES)))]
                emit(f"{owner}-chatter-{i:02d}", "wake_negative", speaker, owner, [(text.rstrip(".?"), voices.say(speaker, text, rng), 0, speaker)],
                     draw_condition(rng), rng, split)
        impostor_speakers = [f"piper:{i}" for i in impostors[: count(24)]] + [f"espeak:{v}" for v in ESPEAK_VOICES[: count(12)]]
        for s, speaker in enumerate(impostor_speakers):
            for i in range(4 if speaker.startswith("piper") else 3):
                rng = rng_for(prefix, speaker, "impostor", i)
                command = COMMANDS[int(rng.integers(0, len(COMMANDS)))]
                emit(f"{prefix}-imp{s:02d}-{i}", "impostor", speaker, None, wake_utterance(speaker, command, rng), draw_condition(rng), rng, split)
            rng = rng_for(prefix, speaker, "nearmiss")
            text = NEAR_MISS[int(rng.integers(0, len(NEAR_MISS)))]
            emit(f"{prefix}-imp{s:02d}-nm", "wake_negative", speaker, None, [(text.rstrip(".?"), voices.say(speaker, text, rng), 0, speaker)],
                 draw_condition(rng), rng, split)
        for s, sid in enumerate(cohort[: count(60)]):
            speaker = f"piper:{sid}"
            for i in range(2):
                rng = rng_for(prefix, speaker, "cohort", i)
                text = SENTENCES[int(rng.integers(0, len(SENTENCES)))]
                emit(f"{prefix}-coh{s:02d}-{i}", "cohort", speaker, None, [(text.rstrip(".?"), voices.say(speaker, text, rng), 0, speaker)],
                     draw_condition(rng, mild=True), rng, split)
        for stream in range(count(2)):
            rng = rng_for(prefix, "stream", stream)
            talkers = [f"piper:{owners[0]}", f"piper:{owners[1 % len(owners)]}"] + [f"piper:{i}" for i in impostors[30:34]] + [f"espeak:{ESPEAK_VOICES[-1 - stream]}"]
            segments, total = [], 0.0
            while total < 55 * scale + 5:
                speaker = talkers[int(rng.integers(0, len(talkers)))]
                text = NEAR_MISS[int(rng.integers(0, len(NEAR_MISS)))] if rng.random() < 0.35 else SENTENCES[int(rng.integers(0, len(SENTENCES)))]
                audio = voices.say(speaker, text, rng)
                gap = float(rng.uniform(0.3, 1.6))
                segments.append((text.rstrip(".?"), audio, gap, speaker))
                total += len(audio) / SR + gap
            condition = ("tv" if stream % 2 else "conversation", float(rng.uniform(8, 15) if stream % 2 else rng.uniform(15, 25)),
                         "tv" if stream % 2 else "babble", float(rng.uniform(0.2, 0.5)))
            emit(f"{prefix}-stream{stream}", "negative", "mixed", None, segments, condition, rng, split, lead=(0.5, 1.0))
        for o in range(count(3)):
            owner, speaker = f"{prefix}o{o}", f"piper:{owners[o]}"
            for i, prompt in enumerate(ENROLLMENT_SHORT, start=len(ENROLLMENT)):
                rng = rng_for(prefix, owner, "enroll", i)
                emit(f"{owner}-enroll-{i:02d}", "enroll", speaker, owner, [(prompt.rstrip("."), voices.say(speaker, prompt, rng), 0, speaker)],
                     draw_condition(rng, mild=True), rng, split)
        print(f"seed {seed}: {len(clips)} clips so far", flush=True)
    return clips


def main():
    parser = argparse.ArgumentParser(description=__doc__, formatter_class=argparse.RawDescriptionHelpFormatter)
    parser.add_argument("--out", required=True, type=Path)
    parser.add_argument("--seeds", default="1,2,3")
    parser.add_argument("--dev", action="store_true", help="label the clips as the development split used to tune constants")
    parser.add_argument("--scale", type=float, default=1.0, help="multiplies clip counts, for quick experiments")
    parser.add_argument("--cache", type=Path, default=Path(os.environ.get("TONYSTARK_VOICE_CACHE", Path.home() / ".cache" / "tonystark-voice")))
    args = parser.parse_args()
    if shutil.which("espeak-ng") is None:
        raise SystemExit("espeak-ng is required (apt-get install espeak-ng)")
    seeds = [int(s) for s in args.seeds.split(",") if s]
    voices = Voices(fetch_piper(args.cache))
    if args.out.exists():
        shutil.rmtree(args.out)
    clips = generate(args.out, seeds, voices, args.scale, args.dev)
    manifest = {"version": 1, "sampleRate": SR, "generator": "scripts/voice/generate-corpus.py",
                "piper": f"rhasspy/piper-voices@{PIPER_REVISION} en_US-libritts_r-medium", "seeds": seeds,
                "enrollmentPrompts": ENROLLMENT + ENROLLMENT_SHORT, "clips": clips}
    (args.out / "manifest.json").write_text(json.dumps(manifest, indent=1))
    seconds = sum(c["duration"] for c in clips)
    print(f"Wrote {len(clips)} clips, {seconds / 60:.1f} minutes of audio, to {args.out}")


if __name__ == "__main__":
    sys.exit(main())
