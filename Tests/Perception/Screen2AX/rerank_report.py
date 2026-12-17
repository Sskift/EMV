"""Join the two offline timing traces by task. No live model or actual clicks."""
import argparse
import hashlib
from collections import Counter
from pathlib import Path

from evaluate import require, stats
from points import ROOT
from rank_report import ALL, audit, decisions, outcomes
from rerank import ARMS
from retrieve_report import ENGLISH, add_reference, ranking, reference

MEASURED = ROOT / "rerank.csv"


def evaluate(ranking_path, output, pages, gold):
    if output == MEASURED:
        require(hashlib.sha256(output.read_bytes()).hexdigest() ==
                "4858fb2c5ff11c6de70bafc6ea051214b3168e40105c9376ce25c3833c9396c1", "saved rerank records")
    stage, _ = ranking(ranking_path, pages, gold)
    trace = {(r["task"], arm): r for arm in ARMS for r in stage[arm]}
    short = {k: r["shortlist"] for k, r in trace.items()}
    arms, _ = audit(decisions([output]), pages, gold, {k: ALL[k] for k in ARMS}, short)
    # Add durations for the same query. Never sum independently computed medians.
    for arm, group in arms.items():
        for r in group:
            t = trace[r["task"], arm]
            require(r["covered"] == (t["rank"] <= 8), r["task"])
            r["index"] = t["build"]
            r["search"] = t["time"]
            r["retrieved_first"] = t["rank"] == 1
            r["bge"] = t["pt"]
            r["warm"] = t["time"] + r["setup"] + r["decision"]
            r["cold"] = t["build"] + r["warm"]
    return arms


def report(ranking_path, path, pages, gold, full):
    for arm, rows in evaluate(ranking_path, path, pages, gold).items():
        def agrees(r):
            return r["point"] and max(abs(x - y) for x, y in zip(r["point"], r["bge"])) <= 6

        print(arm, "shortlist coverage", sum(r["covered"] for r in rows), "hit wrong skip",
              *outcomes(rows), "invalid", sum(r["invalid"] for r in rows))
        print(" Qwen and BGE within six pixels", *outcomes(rows, agrees))
        print(" paired changes from top-1", dict(Counter(
            (r["retrieved_first"], r["outcome"] == "hit") for r in rows)))
        print(" paired changes from full window", dict(Counter(
            (f["outcome"] == "hit", r["outcome"] == "hit") for f, r in zip(full[arm], rows))))
        for k in ("setup", "decision", "warm", "cold"):
            print(" ", k, "P50/P95 ms", stats(r[k] for r in rows))
        for k in ("warm", "cold"):
            for ms in (100, 500):
                due = [r for r in rows if r[k] <= ms * 1_000_000]
                print(" ", k, "deadline", ms, "hit wrong skip", *outcomes(due), "late", len(rows) - len(due))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("choices", type=Path, nargs="?", default=MEASURED)
    parser.add_argument("--retrieval", type=Path, default=ENGLISH)
    add_reference(parser)
    args = parser.parse_args()
    report(args.retrieval, args.choices, *reference(args.reference))
