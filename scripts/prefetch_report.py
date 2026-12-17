"""Offline analysis of real Calculator-to-TextEdit runs, including explicit stops."""
from collections import defaultdict
from contextlib import redirect_stdout
import io
import json
import math
from statistics import median

from desktop_report import ROOT, check, read
from front_report import parse, summarize
from named_editor_report import TIMES, verify

DATA = ROOT / "desktop-06"


def batch(folder, number, spec):
    filename = DATA / ("named-" + folder) / f"{number}.ndjson"
    rows = verify([json.loads(s) for s in filename.read_bytes().splitlines()], allow_stops=True)
    for r in rows:
        check("focus_reads" in r and (spec or not r["reused"]), (number, r["index"]))
        check(not r["prepare"] or r["lead_ms"] >= 295, "incomplete draft lead")
    return rows


def settings():
    order = read("desktop-06/named-067-paired/order.csv")
    check(order == [dict(batch=str(i), spec=str(int(i % 4 in (1, 2)))) for i in range(28, 40)],
          "expected six pairs in alternating order")
    return {int(r["batch"]): r["spec"] == "1" for r in order}


def matched(runs, spec):
    """Each pair uses the same slot, target and draft. Never cross a stop."""
    check(list(runs) == list(spec) and len(runs) % 2 == 0, "missing batch")
    pairs = {False: [], True: []}
    numbers = list(runs)
    for a, b in zip(numbers[::2], numbers[1::2]):
        check(spec[a] is not spec[b], "like settings")
        off, on = (b, a) if spec[a] else (a, b)
        for x, y in zip(runs[off], runs[on]):
            check(x["index"] == y["index"] and x["prepare"] is y["prepare"], "slot mismatch")
            if x["verified"] and y["verified"]:
                pairs[x["prepare"]].append((x, y))
    return pairs


def describe(group):
    def times(key):
        xs = sorted(r[key] for r in group)
        return tuple(round(v, 2) for v in (median(xs), xs[math.ceil(0.95 * len(xs)) - 1]))
    return {k: times(k) for k in TIMES}


def observations(runs):
    result = defaultdict(list)
    for n, rows in runs.items():
        folder = DATA / ("front-067" if n < 28 else "front-067-paired")
        _, events = parse((folder / f"{n}-notify.txt").read_text().splitlines(), True)
        check(len(events) == 2 * len(rows), (n, "switch count"))
        with redirect_stdout(io.StringIO()):
            info = summarize(folder, n)
        for arm, values in info.items():
            result[arm].append(values)
    return {arm: tuple(map(sum, zip(*entries))) for arm, entries in result.items()}


def report():
    spec = settings()
    main = {n: batch("067", n, True) for n in range(23, 28)}
    other = {n: batch("067-paired", n, flag) for n, flag in spec.items()}
    sessions = {**main, **other}
    for label, runs in (("initial", main), ("matched", other), ("all", sessions)):
        print(label, "observer: reads, stable, matching, final stable, final matching",
              observations(runs))
    enabled = {**{n: True for n in main}, **spec}
    for label, select in (
        ("first", lambda n, r: r["index"] == 0),
        ("later without draft", lambda n, r: r["index"] > 0 and not r["prepare"]),
        ("draft, prefetch disabled", lambda n, r: r["prepare"] and not enabled[n]),
        ("draft, prefetch enabled", lambda n, r: r["prepare"] and enabled[n]),
    ):
        rows = [r for n, run in sessions.items() for r in run if select(n, r)]
        ok = [r for r in rows if r["verified"]]
        print(label, "verified", len(ok), "/", len(rows), "p50/p95", describe(ok))
    for draft, pairs in matched(other, spec).items():
        print("adjacent batch pairs, draft", draft, "matched slots", len(pairs))
        for k in ("lead_ms", *TIMES):
            diffs = [x[k] - y[k] for x, y in pairs]
            print(k, "off", round(median(x[k] for x, _ in pairs), 3),
                  "on", round(median(y[k] for _, y in pairs), 3),
                  "paired median saved", round(median(diffs), 3),
                  "faster", sum(d > 0 for d in diffs), "/", len(diffs))


if __name__ == "__main__":
    report()
