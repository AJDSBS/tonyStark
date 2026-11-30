#!/usr/bin/env python3
"""Convert a consented Tony Stark capture ZIP into a 16 kHz VoiceCorpus."""

import argparse
import ast
import io
import json
import math
import os
import re
import wave
import zipfile
from pathlib import Path


def protocol():
    source = Path(__file__).resolve().parents[1] / "voice" / "generate-corpus.py"
    constants = {}
    for node in ast.parse(source.read_text()).body:
        if isinstance(node, ast.Assign) and isinstance(node.targets[0], ast.Name):
            name = node.targets[0].id
            if name in {"ENROLLMENT", "COMMANDS"}:
                constants[name] = ast.literal_eval(node.value)
    return constants["ENROLLMENT"], constants["COMMANDS"]


def load_archive(path, enrollment, commands, allow_simulated):
    with zipfile.ZipFile(path) as archive:
        entries = archive.infolist()
        names = {entry.filename for entry in entries}
        if len(entries) > 177 or len(entries) != len(names) or "manifest.json" not in names:
            raise ValueError("unexpected ZIP entries, duplicates, or missing manifest")
        if any(e.file_size > (1024**2 if e.filename == "manifest.json" else 300_000) for e in entries):
            raise ValueError("ZIP entry exceeds the capture size limit")
        metadata = json.loads(archive.read("manifest.json"))
        if metadata["schemaVersion"] != 1 or (metadata["simulated"] and not allow_simulated):
            raise ValueError("unsupported manifest or simulated recordings")
        consent = {(c["session"], c["speaker"]) for c in metadata["consents"] if c["timestamp"]}
        result = []
        declared = {"manifest.json"}
        for take in metadata["takes"]:
            item = take["item"]
            session, speaker, role = item["session"], item["speaker"], item["role"]
            prompt, condition, clip_id = item["prompt"], item["condition"], item["id"]
            bounds = (take["speechStart"], take["speechEnd"], take["duration"], take["snrDB"], take["rmsDBFS"])
            if not all(isinstance(x, (int, float)) and math.isfinite(x) for x in bounds):
                raise ValueError(f"{clip_id}: invalid timing or levels")
            if session not in (1, 2) or speaker not in ("owner", "other") or (session, speaker) not in consent:
                raise ValueError(f"{clip_id}: missing or invalid speaker consent")
            match = re.fullmatch(rf"s{session}-{speaker}-(enroll|quiet|background|far)-([1-9][0-9]?)", clip_id)
            if not match:
                raise ValueError(f"{clip_id}: unexpected take ID")
            kind, ordinal = match[1], int(match[2])
            command = item.get("command")
            if role == "enroll":
                if (speaker != "owner" or kind != "enroll" or condition != "quiet" or command is not None
                        or ordinal > len(enrollment) or prompt != enrollment[ordinal-1]):
                    raise ValueError(f"{clip_id}: enrollment does not match the shipped prompts")
            else:
                count = 20 if speaker == "owner" else 6
                if (role != ("owner" if speaker == "owner" else "impostor") or kind == "enroll"
                        or kind != condition or ordinal > count or command not in commands
                        or prompt != f"Jarvis, {command}."):
                    raise ValueError(f"{clip_id}: invalid command metadata")
            filename = f"audio/{clip_id}.wav"
            if filename in declared or take["file"] != filename or filename not in names:
                raise ValueError(f"{clip_id}: missing WAV, duplicate take, or unexpected path")
            declared.add(filename)
            audio = archive.read(filename)
            with wave.open(io.BytesIO(audio), "rb") as wav:
                frames = wav.getnframes()
                if ((wav.getnchannels(), wav.getsampwidth(), wav.getframerate(), wav.getcomptype())
                        != (1, 2, 16_000, "NONE") or not frames or len(wav.readframes(frames)) != 2 * frames):
                    raise ValueError(f"{clip_id}: expected complete 16 kHz mono PCM16 WAV")
            start, end, duration, _, _ = bounds
            if abs(frames / 16_000 - duration) > 1 / 16_000 or not 0 <= start <= end <= duration:
                raise ValueError(f"{clip_id}: invalid WAV duration or speech bounds")
            if not take["flags"] and round(end * 16_000) - round(start * 16_000) < 3_840:
                print(f"Warning: excluding {clip_id}: less than 240 ms of usable speech")
                take["flags"] = ["insufficient_speech"]
            result.append((take, audio))
        if names != declared:
            raise ValueError("ZIP includes files not declared by the recording kit")
        return result, metadata["simulated"]


def convert(archive, output, allow_simulated=False):
    enrollment, commands = protocol()
    takes, simulated = load_archive(archive, enrollment, commands, allow_simulated)
    ignored = [t["item"]["id"] for t, _ in takes if t["flags"]]
    if ignored:
        print(f"Excluded {len(ignored)} quality-flagged takes: {', '.join(ignored)}")
    good = [(t, a) for t, a in takes if not t["flags"]]
    reference = [(t, a) for t, a in good if t["item"]["role"] == "enroll" and t["item"]["session"] == 1]
    if len(reference) != len(enrollment):
        raise ValueError(f"session 1 needs all {len(enrollment)} unflagged owner enrollment prompts; found {len(reference)}")
    trials = [(t, a) for t, a in good if t["item"]["role"] != "enroll"]
    seeds = sorted({t["item"]["session"] for t, _ in trials if t["item"]["role"] == "owner"})
    if not seeds or any(t["item"]["session"] not in seeds for t, _ in trials):
        raise ValueError("each session with command recordings needs at least one usable owner command")
    output.mkdir(parents=True, exist_ok=False)
    (output / "audio").mkdir()
    clips = []
    for seed in seeds:
        eligible = reference + [(t, a) for t, a in trials if t["item"]["session"] == seed]
        for take, data in eligible:
            item = take["item"]
            role, speaker = item["role"], item["speaker"]
            clip_id = f"s{seed}-{item['id']}" if role == "enroll" else item["id"]
            filename = f"audio/{clip_id}.wav"
            (output / filename).write_bytes(data)
            a, b = take["speechStart"], take["speechEnd"]
            segments = [{"text": item["prompt"], "start": a, "end": b, "speaker": speaker}]
            if item.get("command"):
                cut = a + min(0.45, (b - a) * 0.35)
                segments = [{"text": "Jarvis", "start": a, "end": cut, "speaker": speaker},
                            {"text": item["command"], "start": cut, "end": b, "speaker": speaker}]
            clips.append({
                "id": clip_id, "file": filename, "role": role, "speaker": speaker,
                "owner": "owner" if role in {"owner", "enroll"} else None,
                "text": item["prompt"], "segments": segments, "speechStart": a, "speechEnd": b,
                "duration": take["duration"], "condition": item["condition"], "snrDb": take["snrDB"],
                "seed": seed, "set": "dev" if seed == 1 else "test",
                "captureSession": item["session"], "mic": take["mic"], "timestamp": take["timestamp"],
                "rmsDbFS": take["rmsDBFS"],
            })
    manifest = {"version": 1, "sampleRate": 16000, "seeds": seeds, "enrollmentPrompts": enrollment,
                "clips": clips, "generator": "tonystark-voice-capture", "simulated": simulated,
                "approximateWordTiming": True, "qualityExcluded": ignored}
    (output / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    for seed in seeds:
        titles = ("enroll", "owner", "impostor")
        counts = {role: sum(c["seed"] == seed and c["role"] == role for c in clips) for role in titles}
        print(f"Session {seed}: {counts['enroll']} enrollment, {counts['owner']} owner, {counts['impostor']} optional impostor clips")
    print(f"Bench corpus: {output}")
    print("Use speaker metrics only: sessions share the owner; there are no hard-impostor or replay trials.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("archive", type=Path)
    parser.add_argument("--out", required=True, type=Path, help="new corpus directory")
    parser.add_argument("--allow-simulated", action="store_true", help=argparse.SUPPRESS)
    args = parser.parse_args()
    os.umask(0o077)
    try:
        convert(args.archive, args.out, args.allow_simulated)
    except (KeyError, TypeError, AttributeError, ValueError, OSError, EOFError, wave.Error, zipfile.BadZipFile) as exc:
        parser.exit(1, f"Could not ingest capture: {exc}\n")
