"""Validate the paced trials and count only complete results while the target was visible."""
import argparse
import csv
import sys
from collections import Counter, defaultdict
from pathlib import Path
from statistics import median

sys.path.insert(0, str(Path(__file__).resolve().parents[1]))
from report import AREA, FPS, check, schedule, stats

MODES = ("fifo", "latest", "edges")
FEEDS = ("original", "dense")
ROUNDS = (1, 2, 3)
BASIC = ("version", "arrived_ns", "enqueued_ns")
WORK = ("baseline", "merged_px", "delta_px", "crop_px", "start_ns", "ocr_ns",
        "end_ns", "return_version", "match", "stale")


def instant(i):
    return i * 1_000_000_000 // FPS


def expected(feed):
    frames = schedule()
    if feed == "original":
        return frames
    dense = frames[:5]
    for event in range(1, 25):
        dense.extend(row for row in frames if row[0] == event)
        if event % 4 == 0:
            dense.append((0, "idle"))
    return dense


def validate(rows, feed, mode):
    timeline = expected(feed)
    check(len(rows) == len(timeline), (feed, mode, "missing frames"))
    version = 0
    last = -1
    for i, row in enumerate(rows):
        ref = row["round"], feed, mode, i
        state = row["state"]
        changed = i == 0 or timeline[i - 1][1] != state
        version += int(changed)
        check(row["frame"] == i and (row["event"], state) == timeline[i], ref)
        check(row["version"] == version, ref)
        check(instant(i) <= row["arrived_ns"] <= row["enqueued_ns"], ref)
        if i:
            check(rows[i - 1]["enqueued_ns"] <= row["arrived_ns"], ref)
        if row["status"] == "replaced":
            check(mode != "fifo" and i + 1 < len(rows), ref)
            check(all(row[k] == "" for k in WORK), ref)
            continue
        check(row["baseline"] == last, ref)
        if last >= 0:
            check(rows[last]["end_ns"] <= row["start_ns"], ref)
        check(row["enqueued_ns"] <= row["start_ns"] < row["end_ns"], ref)
        check(0 <= row["ocr_ns"] <= row["end_ns"] - row["start_ns"], ref)
        differences = last < 0 or timeline[last][1] != state
        check(0 <= row["delta_px"] <= row["merged_px"] <= AREA, ref)
        check(0 <= row["crop_px"] <= AREA, ref)
        check(all((row[k] > 0) == differences for k in ("delta_px", "crop_px", "ocr_ns")), ref)
        check(bool(row["merged_px"]) == (last < 0 or rows[last]["version"] != version), ref)
        if last == -1:
            check(row["delta_px"] == row["crop_px"] == AREA, ref)
        check(row["match"] in (0, 1) and (not row["match"] or row["event"]), ref)
        check(0 <= row["stale"] <= 4, ref)
        check(version <= row["return_version"] <= rows[-1]["version"], ref)
        # Expiration is a pixel generation change or the end of the scheduled
        # interval, whichever comes first. Identical frames share a generation.
        end = next((k for k in range(i + 1, len(rows)) if timeline[k][1] != state), len(rows))
        expired = row["return_version"] != version or row["end_ns"] >= instant(end)
        check(row["status"] == ("expired" if expired else "current"), ref)
        last = i


def read(path, modes=MODES):
    runs = defaultdict(list)
    with path.open(encoding="utf-8", newline="") as fd:
        for row in csv.DictReader(fd):
            check(None not in row and None not in row.values(), "invalid CSV shape")
            for key in ("round", "frame", "event", *BASIC, *WORK):
                if row[key] != "":
                    row[key] = int(row[key])
            runs[row["feed"], row["mode"], row["round"]].append(row)
    check(set(runs) == {(f, m, r) for f in FEEDS for m in modes for r in ROUNDS}, "missing runs")
    for (feed, mode, _), rows in runs.items():
        validate(rows, feed, mode)
    return runs


def summarize(runs, feed, mode):
    timely = {}
    failures = Counter()
    short = Counter()
    counts = Counter()
    by_round = []
    completed = []
    jitter = []
    for round_id in ROUNDS:
        rows = runs[feed, mode, round_id]
        counts.update(row["status"] for row in rows)
        jitter.extend(r["arrived_ns"] - instant(r["frame"]) for r in rows)
        processed = [r for r in rows if r["status"] != "replaced"]
        completed += processed
        arrivals = defaultdict(list)
        for r in rows:
            if r["event"]:
                arrivals[r["event"]].append(r)
        hits = 0
        for event, obs in arrivals.items():
            good = [r for r in obs if r["match"] == 1 and r["status"] == "current"]
            if good:
                hits += 1
                timely[round_id, event] = good[0]["end_ns"] - instant(obs[0]["frame"])
                short[len(obs)] += 1
            elif all(r["status"] == "replaced" for r in obs):
                failures["replaced-only"] += 1
            elif any(r["match"] == 1 for r in obs):
                failures["expired-only"] += 1
            else:
                failures["unmatched"] += 1
        by_round.append(hits)
    check(len(timely) + sum(failures.values()) == 72, (feed, mode, "event count"))
    jobs = [r for r in completed if r["ocr_ns"]]
    aged = sum(r["status"] == "expired" for r in jobs)
    merged = sum(r["frame"] - r["baseline"] > 1 and r["merged_px"] > 0 for r in completed)
    stale = sum(r["stale"] > 0 and r["status"] == "current" for r in completed)
    print(feed, mode, "rounds", by_round, "timely", len(timely), "/72", "misses", dict(failures))
    print("  by duration /12", [short[d] for d in (1, 2, 3, 6, 12, 30)],
          "timely ms p50/p95", stats(list(timely.values())))
    print("  replaced", counts["replaced"], "merged", merged,
          "expired all/OCR", counts["expired"], aged, "stale targets", stale)
    print("  OCR jobs", len(jobs), "ms p50/p95", stats([r["ocr_ns"] for r in jobs]),
          "arrival jitter ms p50/p95", stats(jitter))
    return timely


def audit_context(path, probe=False):
    modes = ("focus",) if probe else ("latest", "edges")
    states = {name for _, name in schedule()}
    reference = {}
    totals = {m: Counter() for m in modes}
    expected_pairs = {(a, b, m) for a in states for b in states if a != b for m in modes}
    with path.open(encoding="utf-8", newline="") as fd:
        for row in csv.DictReader(fd):
            mode = row["mode"]
            key = row["from"], row["to"], mode
            check(key in expected_pairs, key)
            expected_pairs.remove(key)
            values = {k: int(row[k]) for k in ("reference", "matched", "extra",
                                               "recovered_matched", "recovered_extra")}
            n = values["reference"]
            check(n > 0 and n == reference.setdefault(row["to"], n), key)
            check(0 <= values["matched"] <= values["recovered_matched"] <= n, key)
            check(0 <= values["extra"] <= values["recovered_extra"], key)
            totals[mode].update(values)
    check(not expected_pairs, "incomplete context coverage")
    for mode, counts in totals.items():
        print(mode, "42 transitions", dict(counts))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--context", action="store_true")
    parser.add_argument("--probe", action="store_true")
    args = parser.parse_args()
    if args.context:
        return audit_context(args.csv, args.probe)
    modes = ("edges", "focus") if args.probe else MODES
    runs = read(args.csv, modes)
    for feed in FEEDS:
        outcomes = {mode: summarize(runs, feed, mode) for mode in modes}
        for name in modes[1:]:
            base, trial = outcomes[modes[0]], outcomes[name]
            common = base.keys() & trial.keys()
            gap = [trial[k] - base[k] for k in common]
            delta = f"{median(gap) / 1e6:+.3f} ms" if gap else "n/a"
            print(f"  {name} vs {modes[0]}: +{len(trial)-len(common)} -{len(base)-len(common)}, "
                  f"{len(common)} joint timely, median pair delta {delta}")


if __name__ == "__main__":
    main()
