"""Frozen synthetic samples for the isolated fixture. No speaker or microphone.

Use --create only with an empty destination and the matching macOS voices.
A regenerated audio file must have the exact recorded size and SHA-256.
"""

import argparse
import csv
import hashlib
import re
import subprocess
import tempfile
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path

import benchmark_views as vb
import cloud_benchmark as cloud
from local_selector import corpus
from speech_benchmark import synthesize

VOICES = {
    "Tingting": ("Tingting", 187),
    "Eddy": ("Eddy (Chinese (China mainland))", 210),
    "Meijia": ("Meijia", 181),
}


def records():
    for entry, case in vb.manifest():
        key = entry["id"]
        v, rate = VOICES[entry["voice"]]
        if key != v[:2] + entry["task"].zfill(2) or int(entry["rate"]) != rate:
            raise ValueError("incorrect voice")
        yield Path("fixture") / (key + ".pcm"), case["request"], entry, (v, rate)
    for entry in cloud.EXTRA:
        name = entry["request"]
        if not re.fullmatch(r"[\u4e00-\u9fff，]{2,42}", name):
            raise ValueError("unexpected name")
        yield Path("plan-audio") / (name + ".pcm"), name, entry, None
    with (vb.SPEC / "general-audio.csv").open(encoding="utf-8") as f:
        files = list(csv.DictReader(f))
    prompts = [(code, query) for code, group, query, _, _ in corpus() if group == "general"]
    if len(prompts) != len(files) or len(files) != 60:
        raise ValueError("general test size")
    for (code, query), entry in zip(prompts, files):
        if code != entry["id"]:
            raise ValueError("general case changed")
        yield Path("general") / (code + ".pcm"), query, entry, None


def render(target, query, voice):
    target.parent.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(dir=target.parent) as tmp:
        folder = Path(tmp)
        if not voice:
            data = synthesize(folder, [query])[0]
        else:
            name, rate = voice
            audio = folder / "source.aiff"
            data = folder / "output.pcm"
            subprocess.run(
                ["say", "-v", name, "-r", str(rate), "-o", audio, query], check=True, timeout=30
            )
            opts = "areverse,silenceremove=start_periods=1:start_threshold=-50dB:start_silence=0.04,areverse"
            subprocess.run(
                [
                    "ffmpeg",
                    "-nostdin",
                    "-v",
                    "error",
                    "-i",
                    audio,
                    "-af",
                    opts,
                    "-ac",
                    "1",
                    "-ar",
                    "16000",
                    "-f",
                    "s16le",
                    data,
                ],
                check=True,
                timeout=30,
            )
        with target.open("xb") as out:
            out.write(data.read_bytes())


def check(root, create=False):
    if create:
        root.mkdir(parents=True, exist_ok=True)
        if any(root.iterdir()):
            raise ValueError("destination must be empty")
    listing = list(records())
    if len({r[0] for r in listing}) != len(listing) or len(listing) != 248:
        raise ValueError("sample list changed")

    def one(item):
        relative, request, entry, voice = item
        path = root / relative
        if create:
            render(path, request, voice)
        raw = path.read_bytes()
        if len(raw) != int(entry["bytes"]) or hashlib.sha256(raw).hexdigest() != entry["sha256"]:
            raise ValueError(f"synthetic clip differs: {relative}")
        return len(raw)

    with ThreadPoolExecutor(max_workers=2) as pool:
        total = sum(pool.map(one, listing))
    print("PASS", len(listing), "synthetic PCM hashes", round(total / 32000, 3), "seconds")


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("samples", type=Path)
    p.add_argument("--create", action="store_true")
    args = p.parse_args()
    check(args.samples, args.create)
