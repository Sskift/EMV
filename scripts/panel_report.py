"""Compare hidden reply prewarming without starting EMV or driving other applications."""
from collections import defaultdict
from contextlib import redirect_stdout
import io
import json
import math
from statistics import median

from desktop_report import check, read
from front_report import parse, summarize
from named_editor_report import TIMES, STAGES, verify
from prefetch_report import DATA, describe, matched

TARGET = DATA / "named-068"
OBSERVER = DATA / "front-068"
DESIGN = {n: n % 4 in (1, 2) for n in range(40, 52)}


def settings():
    rows = read("desktop-06/named-068/order.csv")
    check(rows == [dict(batch=str(n), prewarm=str(int(v))) for n, v in DESIGN.items()],
          "expected alternating first-command order")
    return DESIGN.copy()


def arm(records, warm):
    rows = verify(records, allow_stops=True)
    for row in rows:
        check(row.get("panel_enabled") is True and row.get("prewarmed") is warm,
              ("group", row["index"]))
        check(not row["prepare"] or row["lead_ms"] >= 295, "incomplete draft lead")
    return rows


def read_runs():
    assignment = settings()
    files = [TARGET / f"{n}.ndjson" for n in assignment]
    check(set(files) == set(TARGET.glob("*.ndjson")), "batch identifiers")
    check(len({p.resolve() for p in files}) == len(files), "duplicate paths")
    return {n: arm([json.loads(line) for line in p.read_bytes().splitlines()], assignment[n])
            for n, p in zip(assignment, files)}


def split(row):
    """Exclusive stage times from cumulative timestamps, only for verified deliveries."""
    check(row["verified"], "no verified effect")
    switch, key, effect = [row[k] for k in TIMES]
    stamps = row["milestones_ms"]
    points = {"submit": 0}
    for k in STAGES:
        points[k] = stamps[k]
        if k == "preflight":
            points["switch"] = switch
    points.update(key=key, effect=effect)
    out = {k: points[k] - points[prev] for prev, k in zip(points, list(points)[1:])}
    check(min(out.values()) >= 0 and math.isclose(sum(out.values()), effect), "stage accounting")
    out["feedback_to_switch"] = switch - stamps["feedback"]
    out["setup_plus_key"] = row["panel_setup_ms"] + key
    return out


def observation(runs):
    metrics = defaultdict(list)
    for n, run in runs.items():
        _, events = parse((OBSERVER / f"{n}-notify.txt").read_text().splitlines(), True)
        check(len(events) == 2 * len(run), (n, "transition count"))
        with redirect_stdout(io.StringIO()):
            result = summarize(OBSERVER, n, allow_short=True)
        for label, row in result.items():
            metrics[label].append(row)
    return {label: tuple(map(sum, zip(*rows))) for label, rows in metrics.items()}


def hidden(repeat=False):
    rows = (DATA / ("panel-068-repeat.txt" if repeat else "panel-068.txt")).read_text().splitlines()
    modes = ("direct", "pre", "pre", "direct") * 5
    check(len(rows) == len(modes), "hidden sample count")
    samples = defaultdict(list)
    for i, (row, mode) in enumerate(zip(rows, modes)):
        label, *numbers = row.split()
        check(label == mode and len(numbers) == 7, ("fixture", i))
        xs = list(map(float, numbers))
        check(all(math.isfinite(x) and 0 <= x < 3000 for x in xs), ("fixture timing", i))
        check(xs[1] <= xs[2] <= xs[3] and xs[4] <= xs[5] <= xs[6], i)
        samples[label].append(xs)
    return samples


def stats(xs):
    xs = sorted(xs)
    return (round(median(xs), 3), round(xs[math.ceil(0.95 * len(xs)) - 1], 3))


def paired(runs):
    groups = matched(runs, settings())
    return {"first": [(a, b) for a, b in groups[False] if a["index"] == 0],
            "later": [(a, b) for a, b in groups[False] if a["index"] != 0],
            "draft": groups[True]}


def groups(runs):
    all_rows = [r for run in runs.values() for r in run]
    return {"cold": [r for r in all_rows if r["index"] == 0 and not r["prewarmed"]],
            "ready": [r for r in all_rows if r["index"] == 0 and r["prewarmed"]],
            "later": [r for r in all_rows if r["index"] and not r["prepare"]],
            "draft": [r for r in all_rows if r["prepare"]]}


def same_goal(runs):
    """Exclude index 0 and its matching select-all, then pair top and bottom within each run."""
    pairs = []
    for run in runs.values():
        for a, b in zip(run[1:3], run[4:6]):
            check(a["index"] + 3 == b["index"] and a["prepare"] is not b["prepare"],
                  "mismatched within-session goal")
            if a["verified"] and b["verified"]:
                pairs.append((b, a) if a["prepare"] else (a, b))
    return pairs


def report():
    for repeat in (False, True):
        for mode, samples in hidden(repeat).items():
            print("hidden", "repeat" if repeat else "initial", mode, len(samples),
                  "setup, first layout, second layout",
                  [stats(row[i] for row in samples) for i in [0, 3, 6]])
    runs = read_runs()
    print("complete", sum(run[-1]["verified"] for run in runs.values()), "/", len(runs))
    print("observer reads, stable, matching, last stable and last matching", observation(runs))
    all_rows = [r for run in runs.values() for r in run]
    print("verified", sum(r["verified"] for r in all_rows), "/", len(all_rows),
          "prefetch hits", sum(r["reused"] for r in all_rows))
    for name, rows in groups(runs).items():
        ok = [r for r in rows if r["verified"]]
        print(name, "verified", len(ok), "/", len(rows), describe(ok) if ok else {})
        if not ok:
            continue
        print("  setup", stats(r["panel_setup_ms"] for r in ok),
              "draft lead", stats(r["lead_ms"] for r in ok))
        print("  switch to key", stats(r[TIMES[1]] - r[TIMES[0]] for r in ok),
              "focus to key", stats(r[TIMES[1]] - r["milestones_ms"]["focused"] for r in ok))
        spans = [split(r) for r in ok]
        print("  median stage durations", {k: round(median(s[k] for s in spans), 3)
                                           for k in spans[0]})
    comparisons = {**paired(runs), "within-session draft": same_goal(runs)}
    for name, pairs in comparisons.items():
        if not pairs:
            print(name, "no matched verified pairs")
            continue
        for field in (*TIMES, "preflight", "setup_plus_key"):
            def value(r):
                return r[field] if field in TIMES else split(r)[field]
            diffs = [value(x) - value(y) for x, y in pairs]
            print(name, field, "median saved", round(median(diffs), 3),
                  "faster", sum(d > 0 for d in diffs), "/", len(diffs))


if __name__ == "__main__":
    report()
