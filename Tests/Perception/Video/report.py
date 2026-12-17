"""Audit time-ordered frame measurements without Vision, UI or network."""
import argparse
import csv
from collections import Counter, defaultdict
from math import ceil
from pathlib import Path
from statistics import mean, median

POLICIES = ("full", "change", "tight", "padded", "stride8", "thumbnail", "adaptive")
TARGETS = ("toast", "status", "moved", "dialog")
DURATIONS = (1, 2, 3, 6, 12, 30)
FPS = 30
AREA = 1280 * 800
FRAME_NS = 1_000_000_000 / FPS


def schedule():
    frames = [(0, "idle")] * 5
    event = 0
    for i, n in enumerate(DURATIONS):
        for j in range(len(TARGETS)):
            event += 1
            frames += [(event, TARGETS[(i + j) % len(TARGETS)])] * n
            frames += [(0, "idle")] * (3 + event % 5)
        for state in ("caret", "idle", "badge", "idle"):
            frames += [(0, state)] * 2
    return frames


def check(ok, ref):
    if not ok:
        raise ValueError(f"Invalid video fixture at {ref}")


def read(path):
    groups = defaultdict(list)
    expected = schedule()
    with path.open(encoding="utf-8", newline="") as fp:
        for row in csv.DictReader(fp):
            policy = row.pop("policy")
            state = row.pop("state")
            cold = row.pop("first_ocr_ns")
            r = {k: int(v) for k, v in row.items()}
            i = r["frame"]
            ref = policy, i
            check(0 <= i < len(expected) and i == len(groups[policy]), ref)
            check(expected[i] == (r["event"], state), ref)
            changed = i > 0 and expected[i][1] != expected[i - 1][1]
            check(r["changed"] == int(changed), ref)
            check(0 <= r["area_px"] <= AREA and min(r["detect_ns"], r["ocr_ns"]) >= 0, ref)
            check(r["total_ns"] >= r["detect_ns"] + r["ocr_ns"] and r["total_ns"] > 0, ref)
            check((r["area_px"] > 0) == (r["ocr_ns"] > 0), ref)
            if policy in ("full", "change", "thumbnail") or i == 0:
                check(r["area_px"] in (0, AREA), ref)
            if policy == "full" or i == 0:
                check(r["area_px"] == AREA, ref)
            if policy in ("change", "tight", "padded", "adaptive"):
                check(bool(r["ocr_ns"]) == (i == 0 or changed), ref)
            check(r["hit"] in (0, 1) and (not r["hit"] or r["event"]), ref)
            check(0 <= r["stale"] <= len(TARGETS), ref)
            check((int(cold or 0) > 0) == (i == 0 and policy == "full"), ref)
            groups[policy].append(dict(r, state=state, cold=int(cold or 0)))
    check(set(groups) == set(POLICIES), "missing policies")
    check(all(len(g) == len(expected) for g in groups.values()), "incomplete runs")
    return groups


def stats(values):
    ms = sorted(t / 1e6 for t in values)
    return f"{median(ms):.3f}/{ms[ceil(len(ms)*.95)-1]:.3f}" if ms else "-"


def seen(rows):
    return {r["event"] for r in rows if r["hit"]}


def describe(groups):
    print("First full Vision call (ms)", round(groups["full"][0]["cold"] / 1e6, 3))
    print("policy changed-detected/actual extra-reads OCR-calls events stale-frames "
          "diff-p50/p95-ms OCR-p50/p95-ms avg-worker-ms pixels-vs-full")
    for policy in POLICIES:
        rows = groups[policy]
        calls = [r for r in rows if r["ocr_ns"]]
        diff = [r["detect_ns"] for r in rows[1:]] if policy != "full" else []
        detected = sum(r["changed"] for r in calls[1:])
        extra = len(calls) - 1 - detected
        changed = sum(r["changed"] for r in rows)
        stale = sum(r["stale"] > 0 for r in rows)
        pixels = sum(r["area_px"] for r in rows) / (AREA * len(rows))
        average = mean(r["total_ns"] for r in rows) / 1e6
        hits = seen(rows)
        found = Counter(r["state"] for r in rows if r["event"] in hits and r["changed"])
        print(policy, f"{detected}/{changed}", extra, len(calls), len(seen(rows)), stale,
              stats(diff), stats([r["ocr_ns"] for r in calls]), f"{average:.3f}", f"{pixels:.2%}")
        print("  found", {state: found[state] for state in TARGETS})
        missed = Counter((rows[r["frame"] - 1]["state"], r["state"])
                         for r in rows if r["changed"] and not r["ocr_ns"])
        if missed:
            print("  missed changes", dict(missed))


def phases(rows):
    # Every phase of a periodic poll. Recognition results are subsampled
    # from the measured every-frame trace, without inference queueing.
    print("Hz event-phases sampled missed OCR-matched by-duration")
    for hz in (30, 15, 10, 5, 2, 1):
        period = FPS // hz
        matched = 0
        covers = Counter()
        for phase in range(period):
            sampled = rows[phase::period]
            ids = {r["event"] for r in sampled if r["event"]}
            covers.update(DURATIONS[(e - 1) // len(TARGETS)] for e in ids)
            matched += len(seen(sampled))
        total = len(TARGETS) * len(DURATIONS) * period
        hits = sum(covers.values())
        check(all(covers[d] == len(TARGETS) * min(d, period) for d in DURATIONS), hz)
        print(hz, total, hits, total - hits, matched, [covers[d] for d in DURATIONS])


def queue_model(rows, latest=False):
    # A single non-preemptive worker. Only full-frame jobs are independent
    # of the previous selected frame, so only they allow latest-only replay.
    expiry = {r["event"]: (r["frame"] + 1) * FRAME_NS for r in rows if r["event"]}
    finish = 0
    delays = []
    arrivals = {}
    first = {}
    recognized = set()
    timely = set()
    i = 0
    while i < len(rows):
        if latest:
            i = min(len(rows) - 1, max(i, int(finish / FRAME_NS)))
        r = rows[i]
        start = i * FRAME_NS
        finish = max(finish, start) + r["total_ns"]
        delays.append(finish - start)
        if r["hit"]:
            event = r["event"]
            recognized.add(event)
            if finish < expiry[event]:
                timely.add(event)
                first.setdefault(event, finish)
        i += 1
    for r in rows:
        if r["event"]:
            arrivals.setdefault(r["event"], r["frame"] * FRAME_NS)
    latencies = [end - arrivals[event] for event, end in first.items()]
    return len(delays), len(recognized), len(timely), stats(delays), stats(latencies)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    groups = read(parser.parse_args().csv)
    describe(groups)
    phases(groups["full"])
    print("Modeled queue, frames processed, events recognized, still visible, frame age p50/p95 ms, timely event p50/p95 ms")
    for policy in POLICIES:
        print(policy, "FIFO", *queue_model(groups[policy]))
    print("full latest", *queue_model(groups["full"], latest=True))


if __name__ == "__main__":
    main()
