"""Compare requesting a draft for every eligible utterance with local coverage.
This counts scheduling decisions on archived ASR, not paid API requests or actual dispatches."""

import argparse
import csv
import tempfile
from pathlib import Path

from trace_lead import compiler, parse, recordings, run


def compare():
    items = list(recordings())
    with tempfile.TemporaryDirectory(prefix="compare-view-") as tmp:
        tool = Path(tmp) / "check"
        compiler(tool)

        def trials(local):
            return [
                r for r in parse(items, run(items, tool, local), "current") if r["strategy"] == "predict"
            ]

        baseline, views = trials(False), trials(True)
    result = []
    assert len(baseline) == len(views) == len(items)
    for a, b in zip(baseline, views):
        assert a["command"] == b["command"] and a["row"] == b["row"]

        def count(r):
            return r["drafts"] + int(r["source"] == "final")

        result.append(
            {k: a[k] for k in ("dataset", "row", "command", "mode")}
            | {
                "before": count(a),
                "after": count(b),
                "route": b["source"],
                "before_lead_ms": a["lead_ms"],
                "after_lead_ms": b["lead_ms"] if b["source"] != "view" else "",
            }
        )
    return result


if __name__ == "__main__":
    p = argparse.ArgumentParser()
    p.add_argument("--output", type=Path)
    args = p.parse_args()
    rows = compare()
    print("Eligible", len(rows), "local", sum(r["route"] == "view" for r in rows))
    print(
        "Potential calls before / after", sum(r["before"] for r in rows), sum(r["after"] for r in rows)
    )
    print(
        "Lead lost on remaining proposals",
        sum(r["after_lead_ms"] != "" and r["after_lead_ms"] < r["before_lead_ms"] for r in rows),
    )
    if args.output:
        with args.output.open("x", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]), lineterminator="\n")
            w.writeheader()
            w.writerows(rows)
