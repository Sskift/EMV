#!/usr/bin/env python3
"""Recompute the two offline decision tables without launching EMV or calling a provider."""

import argparse
import csv
import hashlib
import subprocess
import sys
import tempfile
from pathlib import Path

from overlap_benchmark import inputs as batch_inputs
from overlap_report import read
from speech_benchmark import synthesize

HERE = Path(__file__).resolve().parent
DATA = HERE.parent / "docs" / "data"


def run(name, *args, **kwargs):
    return subprocess.run([sys.executable, HERE / name, *args], check=True, **kwargs)


def verify(name, generated, count):
    reference = (DATA / name).read_bytes()
    if generated != reference or len(reference.splitlines()) != count + 1:
        raise ValueError(f"{name}: recomputed evidence differs")
    print(f"PASS {name}: {count} decisions reproduced byte for byte", flush=True)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--samples", type=Path, help="use the original synthetic PCM")
    args = parser.parse_args()
    run("check-evidence.py")
    with tempfile.TemporaryDirectory(prefix="emv-audit-") as tmp:
        folder = Path(tmp)
        samples = args.samples or folder
        with (DATA / "local-inputs.csv").open(encoding="utf-8") as f:
            inputs = list(csv.DictReader(f))
        if not args.samples:
            words = {r["command"] for r in inputs} | set(batch_inputs(read(), samples))
            synthesize(samples, sorted(words))
        for r in inputs:
            audio = (samples / (r["command"] + ".pcm")).read_bytes()
            if hashlib.sha256(audio).hexdigest() != r["pcm_sha256"]:
                raise ValueError(f"Unexpected PCM hash for {r['command']}")
        print(f"PASS {len(inputs)} local model inputs", flush=True)
        run("overlap_benchmark.py", "--samples", samples)
        path = folder / "decision.csv"
        run("trace_lead.py", "--baseline", "--hybrid", "--output", path)
        verify("draft-lead.csv", path.read_bytes(), 418)
        for name, flags in [("guard-replay", ["--previous"]), ("guard-current", [])]:
            rows = run(
                "correction_replay.py", "--samples", samples, *flags, stdout=subprocess.PIPE
            ).stdout
            verify(name + ".csv", rows, 12)


if __name__ == "__main__":
    main()
