"""Check paired, static-control refresh runs. No ASR, model or desktop measurements."""

import csv
from math import ceil, isfinite
from pathlib import Path
from statistics import median
import sys


SOURCE = Path(__file__).resolve().parents[1] / "docs/data/desktop-06/refresh-069.csv"
HEADER = ["pair", "verified", "scans", "validations", "refresh_ms"]


def read(stream):
    records = csv.reader(stream)
    if next(records, None) != HEADER:
        raise ValueError("unexpected selection refresh header")
    pairs = []
    for pair in range(1, 25):
        times = {}
        for verified in ((1, 0) if pair % 2 == 0 else (0, 1)):
            row = next(records, [])
            scans, validations = (1, 0) if verified else (3, 3)
            if len(row) != 5 or row[:4] != list(map(str, (pair, verified, scans, validations))):
                raise ValueError(f"wrong trial order, scans or validations in pair {pair}")
            value = float(row[-1])
            if not isfinite(value) or value < 0 or (not verified and value < 220):
                raise ValueError(f"invalid duration in pair {pair}")
            times[verified] = value
        pairs.append((times[0], times[1]))
    if next(records, None) is not None:
        raise ValueError("unexpected rows after the last pair")
    return pairs


if __name__ == "__main__":
    with (Path(sys.argv[1]) if len(sys.argv) > 1 else SOURCE).open(encoding="utf-8") as stream:
        pairs = read(stream)
    old, immediate = zip(*pairs)
    delta = [a - b for a, b in pairs]
    print(f"Simulated AX, refresh only. {len(pairs)} pairs, {sum(d > 0 for d in delta)} faster.")
    for label, values in [("poll", old), ("verified", immediate), ("paired delta", delta)]:
        p95 = sorted(values)[ceil(0.95 * len(values)) - 1]
        print(f"{label}: P50 {median(values):.3f} ms, P95 {p95:.3f} ms")
