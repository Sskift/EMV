"""Audit paired single-process AppKit observations. No UI, audio, model or network."""
import argparse
import csv
import itertools
import math
from collections import defaultdict
from pathlib import Path
from statistics import median

MODES = ("full", "ax", "mixed", "strict", "scoped")
GO = ("steady", "inserted", "shifted", "silentShift")
STOP = ("duplicate", "silentDuplicate", "replacement", "missedDuplicate", "disabled",
        "protectedInput", "sheet", "document", "window", "process", "revoked")
EVENTS = GO + STOP
REPEATS = 30
COLUMNS = ("mode event trial expected_press sent receipt correct reads label_passes "
           "prefetch_ms final_tree_ms decision_ms control_send_ms control_receive_ms").split()


def require(ok, where):
    if not ok:
        raise ValueError(f"Inconsistent observation at {where}")


def decode(rows):
    result = defaultdict(list)
    order = [(MODES[(i + k + 2) % len(MODES)], event, str(i))
             for i, event, k in itertools.product(range(REPEATS), EVENTS, range(len(MODES)))]
    require(len(rows) == len(order), "trial count")
    for row, ref in zip(rows, order):
        mode, event, trial = ref
        require(tuple(row[k] for k in COLUMNS[:3]) == ref and set(row) == set(COLUMNS), ref)
        expect = event in GO
        should_fail = ((mode == "ax" and event in ("silentShift", "silentDuplicate", "missedDuplicate"))
                       or (mode == "mixed" and event == "missedDuplicate"))
        sent = expect != should_fail
        require([row[k] for k in COLUMNS[3:7]] == [str(int(v)) for v in
                (expect, sent, sent, not should_fail)], ref)
        refresh = event in ("inserted", "shifted", "duplicate") or (
            event in ("silentShift", "silentDuplicate") and mode != "ax")
        reuse = event in ("steady", "replacement", "missedDuplicate", "disabled", "protectedInput")
        count = (int(event not in ("window", "document", "process")) if mode == "full"
                 else 1 + int(refresh or (reuse and mode == "strict")))
        require(row["reads"] == str(count) and
                row["label_passes"] == str(int(mode == "scoped" and reuse)), ref)
        ms = {k: float(row[k]) for k in COLUMNS[9:] if row[k]}
        require(all(math.isfinite(v) and v >= 0 for v in ms.values()), ref)
        require((ms["prefetch_ms"] == 0) == (mode == "full"), ref)
        require(0 <= ms["final_tree_ms"] <= ms["decision_ms"] and ms["decision_ms"] > 0, ref)
        require(all((k in ms) == sent for k in COLUMNS[-2:]), ref)
        if sent:
            require(ms["final_tree_ms"] <= ms["control_send_ms"] <= ms["control_receive_ms"]
                    <= ms["decision_ms"], ref)
        result[mode].append(dict(ms, event=event, trial=int(trial), reads=count,
                                 sent=sent, expected=expect, correct=not should_fail))
    return result


def read(path):
    with path.open(encoding="utf-8", newline="") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == COLUMNS, "header")
        return decode(list(reader))


def stats(samples):
    values = sorted(samples)
    return f"{median(values):.3f}/{values[math.ceil(.95 * len(values)) - 1]:.3f}"


def report(groups):
    print("Final text to NSControl.sendAction, in process only. Times in ms P50/P95.")
    print("policy pass/total false-press missed-press scans stable-preload stable-send "
          "changed-send valid-send valid-receipt")
    for mode in MODES:
        rows = groups[mode]
        valid = [r for r in rows if r["sent"] and r["correct"]]
        plain = [r for r in valid if r["event"] == "steady"]
        changed = [r for r in valid if r["event"] != "steady"]
        print(mode, f"{sum(r['correct'] for r in rows)}/{len(rows)}",
              sum(r["sent"] and not r["expected"] for r in rows),
              sum(not r["sent"] and r["expected"] for r in rows),
              sum(r["reads"] for r in rows),
              stats(r["prefetch_ms"] for r in plain),
              stats(r["control_send_ms"] for r in plain),
              stats(r["control_send_ms"] for r in changed),
              stats(r["control_send_ms"] for r in valid),
              stats(r["control_receive_ms"] for r in valid))
    for mode in ("strict", "scoped"):
        for stable in (True, False):
            pairs = [(a, b) for a, b in zip(groups["full"], groups[mode]) if a["expected"]
                     and (a["event"] == "steady") == stable]
            gaps = [a["control_send_ms"] - b["control_send_ms"] for a, b in pairs]
            print("full minus", mode, "stable" if stable else "changed", len(gaps),
                  f"median paired delta {median(gaps):.3f} ms")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    report(read(parser.parse_args().csv))
