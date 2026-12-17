"""Verify the fixed Calculator → temporary TextEdit diagnostic without driving a desktop."""
import argparse
import json
import math
from pathlib import Path
import statistics

from desktop_report import GOALS, N, check

KEYS = ("select", "docend", "docstart") * 2
TIMES = ("final_to_switch_ms", "final_to_key_ms", "final_to_range_ms")
FIELDS = set(TIMES) | set(("index prepare reused lead_ms verified document_length "
                           "before_location before_length after_location after_length").split())
STOP_FIELDS = (FIELDS - set(TIMES) - {"after_location", "after_length"}) | {"stage"}
TRACE_FIELDS = {"milestones_ms", "panel_enabled", "prewarmed", "panel_setup_ms"}
STAGES = ("lookup", "selected", "feedback", "preflight", "focused", "scanned",
          "validated", "proof", "dispatch")


def duration(v):
    return type(v) in (int, float) and math.isfinite(v) and v >= 0


def verify_trace(r, ref, first):
    """Build 18 records cumulative times. No gaps and no keys on an unconfirmed switch."""
    enabled, warm = r["panel_enabled"], r["prewarmed"]
    check(type(enabled) is bool and type(warm) is bool and (not warm or enabled), ref)
    check(enabled is first["panel_enabled"] and warm is first["prewarmed"], ref)
    check(duration(r["panel_setup_ms"]), ref)
    check((r["panel_setup_ms"] > 0) is (r["index"] == 0 and warm), ref)
    data = r["milestones_ms"]
    check(type(data) is dict and set(data) == set(STAGES[:len(data)]), ref)
    values = [data[k] for k in STAGES[:len(data)]]
    check(all(duration(v) for v in values) and sorted(values) == values, ref)
    stage = r.get("stage")
    if stage == "window":
        check("focused" not in data, ref)
        return
    check("focus_reads" in r and r["focus_reads"]["both"] > 0 and "focused" in data, ref)
    if stage == "key":
        return
    check(len(data) == len(STAGES), ref)
    check(data["preflight"] <= r[TIMES[0]] <= data["focused"], ref)
    check(data["dispatch"] <= r[TIMES[1]], ref)


def verify_focus(r, ref):
    # Build 17 adds opt-in, aggregated readbacks. Older rows have no counters.
    data = r["focus_reads"]
    check(type(data) is dict and set(data) == {
        "front", "focus", "both", "snapshots", "transient", "main_only", "missing"
    }, ref)
    check(all(type(n) is int and n >= 0 for n in data.values()), ref)
    count, a, b, both = (data[k] for k in ("snapshots", "front", "focus", "both"))
    check(max(0, a + b - count) <= both <= min(a, b) <= max(a, b) <= count, ref)
    check(b + data["main_only"] + data["missing"] <= count, ref)
    check(not r["verified"] or both > 0, ref)


def verify(records, *, allow_stops=False):
    """The default paired analysis must never accept a partial run.

    In the separate all-attempts analysis a batch can terminate with one
    explicit stop. A missing tail without a stop is not a valid batch.
    """
    check(0 < len(records) <= len(KEYS), "invalid batch length")
    stopped = allow_stops and records[-1].get("verified") is False
    check(stopped or len(records) == len(KEYS), "requires six completed trials or a stop")
    traced = bool(set(records[0]) & TRACE_FIELDS)
    prior = None
    for i, (r, goal) in enumerate(zip(records, KEYS)):
        ref = ("named", i)
        stop = stopped and i == len(records) - 1
        expected = STOP_FIELDS if stop else FIELDS
        missed = stop and traced and r.get("stage") == "range"
        if missed:
            expected = expected | set(TIMES[:2])
            if "after_location" in r or "after_length" in r:
                expected = expected | {"after_location", "after_length"}
        check(set(r) - {"focus_reads"} == expected | (TRACE_FIELDS if traced else set()), ref)
        check(type(r["index"]) is int and r["index"] == i, ref)
        check(r["verified"] is (not stop) and r["prepare"] is bool(i % 2), ref)
        check(type(r["reused"]) is bool and (r["prepare"] or not r["reused"]), ref)
        check(type(r["document_length"]) is int and r["document_length"] == N, ref)
        if "focus_reads" in r:
            verify_focus(r, ref)
        for k in ("lead_ms", *(k for k in TIMES if k in r)):
            check(duration(r[k]), ref)
        if traced:
            verify_trace(r, ref, records[0])
        for k in ("before_location", "before_length"):
            check(type(r[k]) is int and 0 <= r[k] <= N, ref)
        start = (r["before_location"], r["before_length"])
        check(sum(start) <= N and (prior is None or prior == start), ref)
        if missed:
            check(0 < r[TIMES[0]] <= r[TIMES[1]], ref)
            if "after_location" in r:
                end = (r["after_location"], r["after_length"])
                check(all(type(v) is int and v >= 0 for v in end) and sum(end) <= N, ref)
                check(end == start or end != GOALS[goal], ref)
            continue
        if stop:
            # Only these two stages omit the entire receipt. Never treat
            # "window" as evidence that no activation request was sent.
            check(r["stage"] in ("window", "key"), ref)
            continue
        check(0 < r[TIMES[0]] <= r[TIMES[1]] <= r[TIMES[2]], ref)
        for k in ("after_location", "after_length"):
            check(type(r[k]) is int and 0 <= r[k] <= N, ref)
        end = (r["after_location"], r["after_length"])
        check(end != start and end == GOALS[goal], ref)
        prior = end
    return records


def interrupted(records):
    """First attempt stopped during the first send. Do not mix it into paired timings."""
    ref = "interrupted preflight"
    check(len(records) == 1, ref)
    r, = records
    fields = set("index prepare reused lead_ms verified document_length before_location before_length stage".split())
    check(set(r) == fields and r["stage"] == "key" and r["verified"] is False, ref)
    check(r["prepare"] is False and r["reused"] is False, ref)
    for k in ("index", "document_length", "before_location", "before_length"):
        check(type(r[k]) is int and r[k] == (N if k == "document_length" else 0), ref)
    check(type(r["lead_ms"]) in (int, float) and math.isfinite(r["lead_ms"]) and r["lead_ms"] >= 0, ref)
    return len(records)


def load(path):
    return verify([json.loads(s) for s in path.read_bytes().splitlines()])


def report_attempts(runs):
    rows = [r for run in runs for r in verify(run, allow_stops=True)]
    check(rows, "no trials")
    complete = sum(run[-1]["verified"] for run in runs)
    passed = [r for r in rows if r["verified"]]
    print("Complete batches", complete, "/", len(runs))
    print("All attempts, verified / attempted:", len(passed), "/", len(rows))
    for stage in ("window", "key", "range"):
        print("stopped at", stage, sum(r.get("stage") == stage for r in rows))
    evidence = [r["focus_reads"] for r in rows if "focus_reads" in r]
    if evidence:
        print("focus records", len(evidence), "totals",
              {k: sum(row[k] for row in evidence) for k in sorted(evidence[0])})
    for prepare in (False, True):
        group = [r for r in rows if r["prepare"] is prepare]
        print("early draft", prepare, "prefetch used", sum(r["reused"] for r in group),
              "verified", sum(r["verified"] for r in group), "/", len(group))
    # Different target distributions in stopped batches cannot be paired.
    # Attribute latency to each actual task, never to an incomplete pair.
    for goal in dict.fromkeys(KEYS):
        group = [r for r in passed if KEYS[r["index"]] == goal]
        if group:
            print(goal, "verified only", len(group),
                  {k: round(statistics.median(r[k] for r in group), 3) for k in TIMES})


def report(runs):
    # Group by assignment. A missed read in the prefetch group stays there.
    all_rows = [row for run in runs for row in verify(run)]
    for prepare in (False, True):
        group = [r for r in all_rows if r["prepare"] == prepare]
        print("attempted prefetch" if prepare else "no prefetch", "verified", len(group),
              "used", sum(r["reused"] for r in group))
        for k in ("lead_ms", *TIMES):
            print(" ", k, "median", round(statistics.median(r[k] for r in group), 3))
    for k in TIMES:
        # Within a run, the same goal is repeated three turns later with the other setting.
        diffs = [(a[k] - b[k]) * (-1 if a["prepare"] else 1)
                 for run in runs for a, b in zip(run[:3], run[3:])]
        print("paired median saved", k, round(statistics.median(diffs), 3),
              "faster", sum(d > 0 for d in diffs), "of", len(diffs))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("runs", type=Path, nargs="+")
    mode = parser.add_mutually_exclusive_group()
    mode.add_argument("--interrupted", type=Path, help="First attempt halted before key dispatch")
    mode.add_argument("--all-attempts", action="store_true",
                      help="Include stops at window/key/range. Do not compute paired savings.")
    args = parser.parse_args()
    paths = [*args.runs] + ([args.interrupted] if args.interrupted else [])
    check(len({p.resolve() for p in paths}) == len(paths), "duplicate inputs")
    if args.all_attempts:
        report_attempts([[json.loads(s) for s in p.read_bytes().splitlines()] for p in paths])
        raise SystemExit(0)
    runs = [load(p) for p in args.runs]
    failed = interrupted([json.loads(s) for s in args.interrupted.read_bytes().splitlines()]) if args.interrupted else 0
    verified = sum(map(len, runs))
    print("All attempts, verified / attempted:", verified, "/", verified + failed)
    report(runs)
