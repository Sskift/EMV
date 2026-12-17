"""Compare passive, independent AppKit observers. Never access the desktop."""
import argparse
from pathlib import Path
import math
import statistics

from desktop_report import check

APPS = ("calc", "editor")
MARGIN = 55  # Exclude over two typical polls after each activation callback.


def parse(lines, subscribed):
    reads, events = [], []
    for i, line in enumerate(lines):
        parts = line.split()
        ctx = ("notify" if subscribed else "poll", i)
        check(len(parts) in (3, 5) and parts[2] in APPS, ctx)
        when = float(parts[0])
        check(math.isfinite(when) and 0 <= when < 9000, ctx)
        if parts[1] == "note":
            check(subscribed and len(parts) == 3, ctx)
            check(not events or when > events[-1][0], ctx)
            events.append((when, parts[2]))
        else:
            check(len(parts) == 5 and parts[1] == "read" and parts[3] in APPS, ctx)
            check(parts[4] in ("1", "2") and (not reads or when > reads[-1][0]), ctx)
            reads.append((when, parts[2], parts[3], int(parts[4])))
    check(len(reads) >= 3 and reads[0][3] == reads[-1][3] == 1, "incomplete recording")
    first = next((i for i, r in enumerate(reads) if r[3] == 2), None)
    check(first is not None and all(r[3] == 2 for r in reads[first:-1]), "not one session")
    return reads, events


def summarize(folder, case):
    def read(name):
        data = (folder / f"{case}-{name}.txt").read_text().splitlines()
        return parse(data, name == "notify")

    poll, _ = read("poll")
    notify, events = read("notify")
    check(events and len(events) % 2 == 0, "expected alternating activation events")
    check(all(app == APPS[i % 2] for i, (_, app) in enumerate(events)), "event order")
    start, end = max(poll[0][0], notify[0][0]), min(poll[-1][0], notify[-1][0])
    check(start < events[0][0] < events[-1][0] < end, "observer time coverage")
    print("Run", case, "activation events", len(events))
    result = {}
    for name, rows in (("poll", poll), ("notify", notify)):
        gaps = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
        aligned = []
        for i, (at, app) in enumerate(events):
            stop = events[i + 1][0] if i + 1 < len(events) else end
            stable = [r for r in rows if at + MARGIN <= r[0] < stop and r[3] == 2]
            check(stable, (case, name, i, "no sample after transition"))
            aligned.append((app, stable))
        tests = [r[1] == r[2] == label for label, group in aligned for r in group]
        last = aligned[-1][1]
        final_matches = sum(r[1] == r[2] == "editor" for r in last)
        result[name] = (len(rows), len(tests), sum(tests), len(last), final_matches)
        print(" ", name, "reads", len(rows), "gap median/max (ms)",
              round(statistics.median(gaps), 2), round(max(gaps), 2),
              "agree after margin", sum(tests), "/", len(tests),
              "last editor interval", final_matches, "/", len(last))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("cases", nargs="+", type=int)
    args = parser.parse_args()
    check(len(set(args.cases)) == len(args.cases), "duplicate runs")
    for case in args.cases:
        summarize(args.folder, case)
