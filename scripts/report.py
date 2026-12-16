#!/usr/bin/env python3
"""Summarize EMV synthetic replay. Reads local CSV only."""
import argparse
from collections import Counter
import csv
import math
from pathlib import Path
from statistics import median

from speech_benchmark import CASES, CHALLENGE

DATA = Path(__file__).resolve().parents[1] / "docs" / "data"
FAST = set(list(CASES)[:5])


def quantile(values, p=0.95):
    return sorted(values)[math.ceil(len(values) * p) - 1]


def load(path):
    with path.open(encoding="utf-8", newline="") as f:
        return list(csv.DictReader(f))


def check(rows, challenge=False):
    cases = CHALLENGE if challenge else CASES
    counts = Counter()
    if not rows:
        raise ValueError("Empty dataset")
    for row in rows:
        cmd = row["command"]
        expected = cases[cmd]
        if row["expected"] != expected or int(row["ok"]) != int(row["action"] == expected):
            raise ValueError("Incorrect result for " + cmd)
        if int(row["audio_ms"]) <= 0 or abs(int(row["dispatch_ms"]) -
                int(row["asr_ms"]) - float(row["post_final_ms"])) > 1.01:
            raise ValueError("Inconsistent clock for " + cmd)
        if row["method"] == "deepseek" and not row["plan_ms"]:
            raise ValueError("Missing planner clock")
        counts[(row["mode"], int(row["n"]), cmd)] += 1
    modes = ["release"] if challenge else ["release", "vad"]
    rounds = max(int(r["n"]) for r in rows)
    if counts != Counter((m, n, c) for m in modes for n in range(1, rounds + 1) for c in cases):
        raise ValueError("Missing or duplicate samples")


def report(rows):
    check(rows)
    print("mode     group     hit       p50     p95     max     ASR p50  post-final p50 (ms)")
    for mode in ("release", "vad"):
        for label, names in (("direct", FAST), ("semantic", set(CASES) - FAST), ("all", set(CASES))):
            group = [r for r in rows if r["mode"] == mode and r["command"] in names]
            matches = [r for r in group if int(r["ok"])]
            values = [int(r["dispatch_ms"]) for r in matches]
            print(f"{mode:9}{label:10}{len(matches)}/{len(group)}", end="")
            if values:
                print(f"{median(values):9.1f} {quantile(values):7} {max(values):7} "
                      f"{median(int(r['asr_ms']) for r in matches):10.1f} "
                      f"{median(float(r['post_final_ms']) for r in matches):12.3f}", end="")
            print()
    for r in rows:
        if not int(r["ok"]):
            print("MISS", r["mode"], r["n"], r["command"], r["text"], r["action"])
    print("Only matched actions contribute to latency. Non-click timings end at parsing.")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path, nargs="?", default=DATA / "speech.csv")
    args = parser.parse_args()
    report(load(args.csv))
    if args.csv == DATA / "speech.csv":
        other = load(DATA / "challenge.csv")
        check(other, challenge=True)
        print("Additional checks", sum(int(r["ok"]) for r in other), "/", len(other))
