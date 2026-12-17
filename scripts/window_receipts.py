"""Audit 0.6.8 hand-run trials and the *target's* independent callbacks."""
import csv
import json
import re
from statistics import median

from desktop_report import ROOT, check, read


DATA = ROOT / "desktop-06"
CLOSE = DATA / "pair-068"


def integer(value):
    check(isinstance(value, str) and re.fullmatch("[1-9][0-9]{0,11}", value), "positive integer")
    return int(value)


def journal(payload, expected_first):
    """The target cannot tell how many approvals a user supplied."""
    check(len(payload) < 512 and payload.endswith(b"\n"), "journal size or missing end")
    rows = list(csv.reader(payload.decode("ascii").splitlines(), quoting=csv.QUOTE_NONE))
    check(len(rows) == 4 and all(len(row) == 3 for row in rows), "journal columns")
    names, counts, times = zip(*rows)
    check(names[0] == "start" and names[3] == "grace_end"
          and names[1] == expected_first and set(names[1:3]) == {"sun", "archive"},
          "window callback identities")
    check(counts == ("0", "1", "2", "2"), "unique closes")
    check(all(re.fullmatch("0|[1-9][0-9]{0,11}", t) for t in times), "microseconds")
    start, first, second, ended = map(int, times)
    check(start < first < second and ended - second >= 3_000_000, "event order or exit grace")
    return second - first, ended - second


def pairs():
    rows = read("desktop-06/pair-068/outcomes.csv")
    check([r["batch"] for r in rows] == ["01", "02", "03", "04"], "all four runs")
    check({p.name for p in CLOSE.glob("*.csv")} == {"outcomes.csv", "01.csv", "02.csv",
                                                     "03.csv", "04.csv"}, "expected log set")
    seen, results = set(), []
    for r in rows:
        batch = r["batch"]
        target = r["default_target"]
        check(target in ("EMVSurface", "EMVPair"), "scope")
        seen.add((target, r["first"]))
        first = integer(r["verified_after_first"])
        check(first in (1, 2) and r["verified_after_new_request"] == str(2 - first), batch)
        integer(r["confirm_inclusive_ms"])
        extra = r["second_confirm_inclusive_ms"]
        if first == 1:
            integer(extra)
        else:
            check(not extra, "unexpected second request")
        gap, grace = journal((CLOSE / (batch + ".csv")).read_bytes(), r["first"])
        results.append((batch, first, gap, grace))
    check(len(seen) == 4, "same setup repeated")
    return results


def dashboard(rows):
    expected = dict(seven="twelve", eight="fourteen", increase="one", reset="zero",
                    top="top", bottom="bottom")
    failed = {"attribute_stop", "identity_stop"}
    check([r["trial"] for r in rows] == list(map(str, range(1, 15))), "trial ids")
    results = {"switch": [], "front": [], "document": [], "button": []}
    for r in rows:
        source, task, observed = r["default_target"], r["task"], r["observed"]
        check(task in expected, "unknown command")
        keypad = task in ("seven", "eight")
        if keypad:
            check(source in ("TextEdit", "Calculator", "EMVSurface"), "source")
            group = "front" if source == "Calculator" else "switch"
        else:
            check(source in ("other", "Calculator"), "source")
            group = "document" if task in ("top", "bottom") else "button"
        result = results[group]
        check(bool(r["switch_ms"]) == (group != "front"), "switch request")
        switch = integer(r["switch_ms"]) if r["switch_ms"] else 0
        if observed in failed:
            check(group == "switch" and not r["first_ms"] and not r["last_ms"],
                  "failed task counted as dispatch")
            result.append(None)
        else:
            first, last = integer(r["first_ms"]), integer(r["last_ms"])
            check(switch < first <= last and (last > first) == keypad
                  and expected[task] == observed, "action order or wrong effect")
            result.append((switch, first, last))
    return results


def diagnostic():
    rows = [json.loads(line) for line in (DATA / "keypad-068.ndjson").read_bytes().splitlines()]
    common = dict(AXSubrole=4, complete=0, controls=20, initial_attributes=1, matches=1,
                  recheck_attributes=1, same=1)
    check(len(rows) == 6, "idle samples")
    for r in rows:
        check(all(type(v) is int for v in r.values()) and r.pop("scan_us", 0) > 0
              and r.pop("verify_us", 0) > 0 and r == common, "idle scan")
    return len(rows)


def report():
    closures = pairs()
    for batch, first, gap, grace in closures:
        scope = "same command" if first == 2 else "includes another command"
        print("test pair", batch, "first confirmation", first, "/ 2",
              "callback gap %.3f ms" % (gap / 1000), scope,
              "exit grace %.3f ms" % (grace / 1000))
    print("pairs complete on first confirmation", sum(n == 2 for _, n, *_ in closures), "/", len(closures))
    for key, records in dashboard(read("desktop-06/dashboard-068.csv")).items():
        good = [r for r in records if r is not None]
        print("panel", key, len(good), "/", len(records), "successful trials, ms",
              "first", median(r[1] for r in good), "last", median(r[2] for r in good))
    print("separate post-task read-only keypad samples", diagnostic())


if __name__ == "__main__":
    report()
