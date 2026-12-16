#!/usr/bin/env python3
"""Recheck real synthetic PCM with multiple hypothetical server boundaries. No cloud or AX."""

import argparse
import csv
import subprocess
import tempfile
from pathlib import Path

import fence_baseline
from speech_benchmark import synthesize

root = Path(__file__).resolve().parents[1]


def check(samples, exe, timings, single_ms):
    inc = (samples / "点击增加.pcm").read_bytes()
    veto = (samples / "不要点击增加.pcm").read_bytes()
    args = [exe]
    with tempfile.TemporaryDirectory(prefix="emv-audio-retest-") as folder:
        for ms, ready in zip((220, 300, 550), timings):
            audio = Path(folder) / f"pause-{ms}.pcm"
            audio.write_bytes(inc + bytes(ms * 32) + veto)
            args += [audio, "930", str(ready), "resumed"]
        args += [samples / "点击增加.pcm", "930", str(single_ms), "ready"]
        subprocess.run(args, check=True)


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--samples", type=Path, help="directory with the two original synthetic PCM files")
    p.add_argument("--previous", action="store_true", help="compile the digest-checked original gate")
    args = p.parse_args()
    results = root / "docs/data/overlap.csv"
    with results.open() as src:
        rows = [v for v in csv.DictReader(src) if v["batch"] == "20" and v["status"] == "premature"]
    if len(rows) != 3:
        raise ValueError("Expected the original three premature clicks.")
    timings = [float(v["start_to_send_ms"]) for v in rows]
    with tempfile.TemporaryDirectory(prefix="emv-check-") as td:
        folder = Path(td)
        if args.previous:
            fence_baseline.build(folder, ["verify-continuation"])
            exe = folder / "verify-continuation"
        else:
            subprocess.run(
                ["swift", "build", "--target", "VoiceCore"],
                cwd=root,
                check=True,
                stdout=subprocess.DEVNULL,
            )
            binary = Path(
                subprocess.check_output(
                    ["swift", "build", "--show-bin-path"], cwd=root, text=True
                ).strip()
            )
            exe = folder / "check"
            subprocess.run(
                [
                    "swiftc",
                    "-I",
                    binary / "Modules",
                    *sorted((binary / "VoiceCore.build").glob("*.swift.o")),
                    root / "scripts/verify-continuation.swift",
                    "-o",
                    exe,
                ],
                check=True,
            )
        if not args.samples:
            synthesize(folder, ["点击增加", "不要点击增加"])
        check(args.samples or folder, exe, timings, 1433)


if __name__ == "__main__":
    main()
