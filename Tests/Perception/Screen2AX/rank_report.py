"""Audit every selected point against the released candidates, without loading a model."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
from pathlib import Path

from evaluate import inside, require, stats
from local_rank import ARMS, LINKED, FIELDS
from points import FILE, ROOT, pair, read

ALL = {**ARMS, **LINKED}
EXPECTED = "b5aa95554eed2fb4f1bed3f5855247acb60f2e47b19ab0fc027342cf03037f37"


def decisions(paths):
    for path in paths:
        with path.open(newline="") as stream:
            reader = csv.DictReader(stream)
            require(reader.fieldnames == FIELDS, "choices header")
            yield from reader


def audit(data, pages, gold, arms, shortlist=None):
    used = set()
    frames = {}
    stats = defaultdict(list)
    for row in data:
        task = int(row["task"])
        arm = row["arm"]
        tag = (task, arm)
        require(arm in arms and 0 <= task < len(gold) and tag not in used, tag)
        used.add(tag)
        require(None not in row and None not in row.values(), tag)
        item = gold[task]
        idx = int(row["image"])
        require(idx == int(item["image"]), tag)
        screen = pages[idx]
        sources = arms[arm]
        n, pref, tokens, elapsed, first = [int(row[k]) for k in
                                            ("count", "prefill_ns", "tokens", "decision_ns", "first_ns")]
        if shortlist is None:
            require(n == sum(len(screen[s]) for s in sources), tag)
            require(frames.setdefault((arm, idx), (n, pref, tokens)) == (n, pref, tokens), tag)
        else:
            # Shortlisting uses the query itself, so the prefix is per task.
            require(tag in shortlist and n == len(shortlist[tag]), tag)
            frames[arm, task] = n, pref, tokens
        require(tokens > 0 and pref > 0 and elapsed >= first > 0, tag)
        score, margin = float(row["score"]), float(row["margin"])
        require(0 <= margin <= score <= 1 and score - margin <= 1 - score + 1e-6, tag)
        kind = row["decision"]
        require(kind in ("pick", "invalid", "abstain"), tag)
        rect = {k: float(item[k]) for k in ("x1", "x2", "y1", "y2")}
        points = ((p for s in sources for p in screen[s]) if shortlist is None else
                  (screen[s][j] for s, j in shortlist[tag]))
        covered = any(inside(p, rect) for p in points)
        sub = ("source", "ordinal", "x", "y")
        coord = None
        if kind == "pick":
            source, ordinal = row["source"], int(row["ordinal"])
            require(source in sources and 0 <= ordinal < len(screen[source]), tag)
            require(shortlist is None or (source, ordinal) in shortlist[tag], tag)
            coord = [float(row["x"]), float(row["y"])]
            require(coord == screen[source][ordinal], tag)
        else:
            require(all(row[k] == "" for k in sub), tag)
        outcome = "skip" if coord is None else ("hit" if inside(coord, rect) else "wrong")
        stats[arm].append(dict(task=task, image=idx, covered=covered, outcome=outcome,
                               point=coord, first=first, decision=elapsed, invalid=kind == "invalid",
                               score=score, margin=margin, setup=pref, count=n))
    expected = len(pages) if shortlist is None else len(gold)
    require(len(used) == len(arms) * len(gold) and len(frames) == len(arms) * expected,
            "missing query or frame")
    for group in stats.values():
        group.sort(key=lambda r: r["task"])
    return dict(stats), frames


def outcomes(group, predicate=lambda r: True):
    count = Counter(r["outcome"] if predicate(r) else "skip" for r in group)
    return tuple(count[k] for k in ("hit", "wrong", "skip"))


def compare(groups, frames):
    print("Qwen static suggestions / hits, wrong, abstained (invalid included), no dispatched events")
    print("arm results covered invalid | P50/P95 in ms setup first result setup+result | high score >= .99")
    for arm, group in groups.items():
        prefix = [pref for (m, _), (_, pref, _) in frames.items() if m == arm]
        print(arm, *outcomes(group), sum(r["covered"] for r in group), sum(r["invalid"] for r in group),
              "|", stats(prefix), stats(r["first"] for r in group), stats(r["decision"] for r in group),
              stats(r["setup"] + r["decision"] for r in group),
              "|", *outcomes(group, lambda r: r["score"] >= .99))
    if set(groups) != set(ALL):
        return
    for key, other in (("tree", "mac"), ("tree_fast", "linked_fast"),
                       ("linked_mac", "linked_fast"), ("tree", "linked_fast")):
        def agree(r):
            b = groups[other][r["task"]]["point"]
            a = r["point"]
            return a and b and max(abs(x - y) for x, y in zip(a, b)) <= 6
        print("paired, <=6 px", key, other, *outcomes(groups[key], agree))
    for src, dst in (("tree", "tree_fast"), ("tree_fast", "linked_fast"), ("tree_mac", "linked_mac")):
        print("paired hits", src, "then", dst, dict(Counter(
            (a["outcome"] == "hit", b["outcome"] == "hit") for a, b in zip(groups[src], groups[dst]))))
    # Report ambiguity separately without dropping any samples from the main scores.
    same = json.loads((ROOT / "ambiguity.json").read_bytes())["same_query_tasks"]
    ids = {i for indices in same for i in indices}
    for arm in groups:
        print("ambiguous inputs", arm, *outcomes([groups[arm][i] for i in ids]))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("files", type=Path, nargs="+")
    parser.add_argument("--points", type=Path, default=FILE)
    parser.add_argument("--baseline", type=Path, default=ROOT / "measurements.csv")
    parser.add_argument("--subset", choices=("basic", "linked", "all"), default="all")
    args = parser.parse_args()
    if args.points == FILE:
        require(hashlib.sha256(FILE.read_bytes()).hexdigest() == EXPECTED, "point-set hash")
    pages = read(args.points)
    gold = pair(pages, args.baseline)
    subset = dict(basic=ARMS, linked=LINKED, all=ALL)[args.subset]
    compare(*audit(decisions(args.files), pages, gold, subset))
