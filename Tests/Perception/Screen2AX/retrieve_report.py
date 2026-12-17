"""Audit ranked label suggestions. The CPU predictor never receives the answer boxes."""
import argparse
import csv
from collections import Counter, defaultdict
import hashlib
from pathlib import Path

from evaluate import inside, require, stats
from lead import load
from local_rank import ARMS, LINKED
from points import FILE, ROOT, pair, read
from retrieve import ARMS as MODES, FIELDS
from rank_report import ALL, audit as check_choices, decisions

MEASURED = ROOT / "embedding.csv"
ENGLISH = ROOT / "embedding-en.csv"
HASHES = {
    MEASURED: "90bb169264fe9c5b2d380929051cad60ea670ee44d9f6521c1ae33dda407dbbf",
    ENGLISH: "3e2c2843cf34acebabedf92aac69282aadeca5e3d308edc20bfefefc53d888d6",
}


def audit(rows, pages, gold):
    seen, builds = set(), {}
    answers = defaultdict(list)
    for r in rows:
        key = task, arm = int(r["task"]), r["arm"]
        require(set(r) == set(FIELDS) and None not in r.values(), key)
        require(0 <= task < len(gold) and arm in MODES and key not in seen, key)
        seen.add(key)
        target = gold[task]
        image = int(r["image"])
        require(image == int(target["image"]), key)
        page = pages[image]
        index = [(s, j) for s in {**ARMS, **LINKED}[arm] for j in range(len(page[s]))]
        coords = [page[s][j] for s, j in index]
        require(len(coords) == int(r["count"]), key)
        prep, query = int(r["build_ns"]), int(r["query_ns"])
        require(prep > 0 and query > 0 and builds.setdefault((image, arm), prep) == prep, key)
        order = list(map(int, r["ordinals"].split()))
        values = list(map(float, r["cosine"].split()))
        require(len(set(order)) == len(order) == len(values) == min(len(coords), 8), key)
        require(all(0 <= i < len(coords) for i in order), key)
        require(sorted(values, reverse=True) == values and all(abs(v) <= 1.00001 for v in values), key)
        rect = {s: float(target[s]) for s in ("x1", "y1", "x2", "y2")}
        hits = [j + 1 for j, i in enumerate(order) if inside(coords[i], rect)]
        answers[arm].append(dict(task=task, image=image, build=prep, time=query,
                                 pt=coords[order[0]] if order else None, rank=min(hits, default=9),
                                 shortlist=[index[k] for k in order],
                                 ties=len(values) > 1 and values[0] - values[1] <= .000001))
    require(len(seen) == len(gold) * len(MODES), "incomplete trials")
    return answers, builds


def totals(items, keep=lambda row: True):
    counts = Counter("skip" if r["pt"] is None or not keep(r) else
                     "hit" if r["rank"] == 1 else "wrong" for r in items)
    return tuple(counts[k] for k in ("hit", "wrong", "skip"))


def ranking(source, pages, gold):
    if source in HASHES:
        require(hashlib.sha256(source.read_bytes()).hexdigest() == HASHES[source], "saved embedding records")
    with source.open(newline="") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == FIELDS, "header")
        return audit(reader, pages, gold)


def add_reference(parser):
    parser.add_argument("--reference", type=Path, nargs=4, metavar=("POINTS", "BASELINE", "BASIC", "LINKED"),
                        help="Evaluate with matching local OCR candidates, boxes and full-window predictions")


def reference(paths=None):
    if paths:
        points, baseline, *predictions = paths
        pages = read(points)
        gold = pair(pages, baseline)
        qwen, _ = check_choices(decisions(predictions), pages, gold, ALL)
    else:
        pages = read(FILE)
        gold = pair(pages, ROOT / "measurements.csv")
        qwen, _ = load()
    return pages, gold, qwen


def report(source, pages, gold, qwen):
    arms, builds = ranking(source, pages, gold)
    print(source.name)
    print("BGE: top1 hit/wrong/skip, top3 and top8 inclusion, no-tie hit/wrong/skip, "
          "6px agreement hit/wrong/skip. Time (ms) per image / active query / both")
    for arm, rows in arms.items():
        def agreed(r):
            point = qwen[arm][r["task"]]["point"]
            return point and max(abs(a - b) for a, b in zip(point, r["pt"])) <= 6
        print(arm, *totals(rows), *(sum(r["rank"] <= k for r in rows) for k in (3, 8)),
              *totals(rows, lambda r: not r["ties"]), *totals(rows, agreed),
              stats(ns for (_, m), ns in builds.items() if m == arm),
              stats(r["time"] for r in rows if r["pt"]),
              stats(r["build"] + r["time"] for r in rows))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("paths", type=Path, nargs="*", default=[MEASURED, ENGLISH])
    add_reference(parser)
    args = parser.parse_args()
    inputs = reference(args.reference)
    for source in args.paths:
        report(source, *inputs)
