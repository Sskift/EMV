#!/usr/bin/env python3
"""Verify EMV cross-process receipts and summarize speech-end to OS dispatch."""
import argparse
from collections import Counter
from math import isfinite
from pathlib import Path
from statistics import median

from native_benchmark import FILTERS, TESTS, validate_record
from report import DATA, load, quantile


def checked(path):
    rows = load(path)
    seen = set()
    if not rows:
        raise ValueError("No trials")
    for r in rows:
        key = int(r["batch"]), r["mode"], r["command"]
        if key in seen or key[0] <= 0 or key[1] not in ("release", "vad"):
            raise ValueError("Invalid or duplicate turn: " + repr(key))
        seen.add(key)
        if r["status"] not in ("hit", "miss", "interrupted"):
            raise ValueError("Invalid status")
        if r["expected"] != {**TESTS, **FILTERS}[r["command"]]:
            raise ValueError("Invalid target for " + r["command"])
        for field, value in r.items():
            if field.endswith("_ms") and value and not isfinite(float(value)):
                raise ValueError("Non-finite clock " + field)
        validate_record(r)
        if r["status"] == "interrupted":
            continue
        if any(float(r[f]) < 0 for f in ("tail_to_send_ms", "asr_ms", "tail_to_receive_ms")):
            raise ValueError("Dispatched before speech end")
        if r["method"] not in ("local", "deepseek"):
            raise ValueError("Unknown method")
        if r.get("silence_ms"):
            if (r["mode"] == "release") != (int(r["silence_ms"]) == 0):
                raise ValueError("Silence duration inconsistent with mode")
        if r["method"] == "deepseek":
            if float(r["plan_ms"]) > float(r["final_to_send_ms"]) + .003:
                raise ValueError("Planner outside measured interval")
            if "model_first_ms" in r and not (0 <= float(r["model_first_ms"]) <= float(r["plan_ms"])):
                raise ValueError("Invalid first content timing")
        elif r.get("plan_ms") or r.get("model_first_ms"):
            raise ValueError("Unexpected planner clock")
    return rows


def numbers(rows, field):
    return [float(r[field]) for r in rows if r.get(field)]


def sample(vals, fn=median):
    return f"{fn(vals):8.1f}" if vals else "       -"


def show(rows, label):
    if not rows:
        return
    hits = [r for r in rows if r["status"] == "hit"]
    sent = numbers(hits, "tail_to_send_ms")
    faster = sum(0 <= t < 1000 for t in sent)
    print(f"{label:21}{len(hits):3}/{len(rows):<3} {faster:4}", end="")
    for field in ("asr_ms", "model_first_ms", "plan_ms", "tail_to_send_ms"):
        print(sample(numbers(hits, field)), end="")
    print(sample(sent, quantile), sample(sent, max), sample(numbers(hits, "start_to_send_ms")),
          sample(numbers(hits, "tail_to_receive_ms")), sep="")


def summarize(rows, label):
    print(label, dict(Counter(r["status"] for r in rows)))
    print("mode/group             hit    <1s   ASR   first    plan    send     p95     max   start     ack")
    for mode in ("release", "vad"):
        subset = [r for r in rows if r["mode"] == mode]
        for title, names in [("direct", list(TESTS)[:2]), ("semantic", [*list(TESTS)[2:], *FILTERS]),
                             ("counter/model", list(TESTS)[2:]), ("filters", FILTERS)]:
            show([r for r in subset if r["command"] in names], mode + "/" + title)
    for ms in sorted({int(r["silence_ms"]) for r in rows if r.get("silence_ms") and r["mode"] == "vad"}):
        vad = [r for r in rows if r.get("silence_ms") == str(ms)]
        show([r for r in vad if r["command"] in list(TESTS)[:2]], f"vad{ms}/direct")
        show([r for r in vad if r["command"] not in list(TESTS)[:2]], f"vad{ms}/semantic")
    show([r for r in rows if r["command"] not in list(TESTS)[:2]], "all/semantic")
    show(rows, "all")
    for r in rows:
        if r["status"] != "hit" or float(r["tail_to_send_ms"]) >= 1000:
            print("  review", r["batch"], r["mode"], r["command"], r["status"],
                  r.get("reason") or r["action"], r["tail_to_send_ms"], "ASR", r["asr_ms"], "plan", r["plan_ms"])


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", nargs="*", type=Path)
    args = parser.parse_args()
    print("ms, P50 unless specified. <1s counts correct sends. 'start' includes speech.")
    print("Timing excludes misses and interrupted turns. 'ack' ends at the target callback.")
    for path in args.csv or [DATA / "chain.csv", DATA / "fast.csv"]:
        summarize(checked(path), path.name)
