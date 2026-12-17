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
            check(parts[4] in ("0", "1", "2") and (not reads or when > reads[-1][0]), ctx)
            reads.append((when, parts[2], parts[3], int(parts[4])))
    check(len(reads) >= 3 and reads[0][3] == reads[-1][3] == 1, "incomplete recording")
    first = next((i for i, r in enumerate(reads) if r[3] == 2), None)
    check(first is not None, "no diagnostic process")
    # An independent process may temporarily get an empty list when looking
    # up both EMV instances. Keep isolated misses bracketed by two confirmed
    # samples. The timing analysis below excludes them from its denominator.
    missing = [i for i, r in enumerate(reads) if r[3] == 0]
    check(all(r[3] != 1 for r in reads[first:-1]), "not one session")
    for i in missing:
        check(0 < i < len(reads) - 1 and reads[i - 1][3] and reads[i + 1][3]
              and reads[i + 1][0] - reads[i - 1][0] < 65,
              "unbounded gap between instance lookups")
    return reads, events


def compare_events(reference, other):
    """Native and controller callbacks are independent, not request/response times."""
    check(reference and [a for _, a in reference] == [a for _, a in other],
          "different activation sequences")
    return [abs(a - b) for (a, _), (b, _) in zip(reference, other)]


def summarize(folder, case, *, controller=False, allow_short=False):
    def read(name):
        data = (folder / f"{case}-{name}.txt").read_text().splitlines()
        return parse(data, name != "poll")

    notify, events = read("notify")
    check(events and len(events) % 2 == 0, "expected alternating activation events")
    check(all(app == APPS[i % 2] for i, (_, app) in enumerate(events)), "event order")
    poll, _ = read("poll")
    series = {"poll": poll, "notify": notify}
    if controller:
        series["control"], extra = read("control")
        offsets = compare_events(events, extra)
    start = max(rows[0][0] for rows in series.values())
    end = min(rows[-1][0] for rows in series.values())
    check(start < events[0][0] < events[-1][0] < end, "observer time coverage")
    print("Run", case, "activation events", len(events))
    if controller:
        check(start < extra[0][0] < extra[-1][0] < end, "controller time coverage")
        print("  matching controller callbacks", len(offsets),
              "absolute skew median/max (ms)",
              round(statistics.median(offsets), 3), round(max(offsets), 3))
    result = {}
    for name, rows in series.items():
        gaps = [b[0] - a[0] for a, b in zip(rows, rows[1:])]
        aligned = []
        for i, (at, app) in enumerate(events):
            stop = events[i + 1][0] if i + 1 < len(events) else end
            stable = [r for r in rows if at + MARGIN <= r[0] < stop and r[3] == 2]
            # Multiple fast transitions can leave no polls after the margin.
            # Do not score these as successes or accept a long missing span.
            check(stable or (allow_short and stop - at < MARGIN + 30),
                  (case, name, i, "no sample after transition"))
            aligned.append((app, stable))
        tests = [r[1] == r[2] == label for label, group in aligned for r in group]
        last = aligned[-1][1]
        final_matches = sum(r[1] == r[2] == "editor" for r in last)
        result[name] = (len(rows), len(tests), sum(tests), len(last), final_matches)
        print(" ", name, "reads", len(rows), "gap median/max (ms)",
              round(statistics.median(gaps), 2), round(max(gaps), 2),
              "excluded empty lookups", sum(r[3] == 0 for r in rows),
              "sampled transitions", sum(bool(group) for _, group in aligned), "/", len(events),
              "agree after margin", sum(tests), "/", len(tests),
              "last editor interval", final_matches, "/", len(last))
    return result


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("folder", type=Path)
    parser.add_argument("cases", nargs="+", type=int)
    parser.add_argument("--controller", action="store_true",
                        help="Require the parallel Control.desktopTarget stream")
    parser.add_argument("--allow-short", action="store_true",
                        help="Report unobserved transitions under 85 ms separately")
    args = parser.parse_args()
    check(len(set(args.cases)) == len(args.cases), "duplicate runs")
    for case in args.cases:
        summarize(args.folder, case, controller=args.controller, allow_short=args.allow_short)
