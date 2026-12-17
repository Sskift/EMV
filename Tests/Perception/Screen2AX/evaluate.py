"""Recompute paired grounding hits, misses and abstentions, no access to the Mac."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
import math
from pathlib import Path
from statistics import median

KEY = "e6c1b587f8e90998ac76115667fcac2669833a6006d929eeeb91a2cb75f1f79f"
MODES = ("tree", "mac", "englishFast")
BASE = "image tree source digest width height x1 y1 x2 y2".split()
ATTRS = "read_ns match_ns count covered error x y".split()
COLUMNS = BASE + ["decode_ns"] + [m + "_" + k for m in MODES for k in ATTRS]
METHODS = ("tree", "mac", "englishFast", "tree_then_mac", "tree_then_fast",
           "mac_then_tree", "fast_then_tree", "agreement")


def require(condition, where):
    if not condition:
        raise ValueError(f"Unexpected paired trace at {where}")


def inside(p, r):
    return r["x1"] <= p[0] <= r["x2"] and r["y1"] <= p[1] <= r["y2"]


def point(p):
    return p["x"], p["y"]


def join(key, observations):
    require(hashlib.sha256(key.read_bytes()).hexdigest() == KEY, "answer key")
    rows = json.loads(key.read_bytes())
    seen = set()
    with observations.open(encoding="utf-8") as source:
        for line in source:
            entry = json.loads(line)
            o = entry["observation"]
            mode = o["mode"]
            require(mode in MODES and (o["image"], mode) not in seen, "frame")
            seen.add((o["image"], mode))
            pts = [point(p) for p in o["centers"]]
            for a in o["answers"]:
                i = a["task"]
                r = rows[i]
                require((o["image"], o["width"], o["height"]) == (r["image"], r["width"], r["height"]), i)
                require(r.setdefault("decode_ns", o["decodeNS"]) == o["decodeNS"], i)
                selected = point(a["ranked"]) if a.get("ranked") else None
                require(selected is None or any(math.dist(p, selected) < 1e-6 for p in pts), i)
                values = (o["visionNS"], a["matchNS"], len(pts), int(any(inside(p, r) for p in pts)),
                          int(o["failed"]), *(selected or ("", "")))
                for name, value in zip(ATTRS, values):
                    col = mode + "_" + name
                    require(col not in r, i)
                    r[col] = value
    require(all(set(r) == set(COLUMNS) for r in rows), "missing task")
    return rows


def pick(points):
    """No boxes or success labels available. Return candidate locations only."""
    tree, mac, fast = (points[mode] for mode in MODES)
    close = tree and mac and max(abs(x - y) for x, y in zip(tree, mac)) <= 6
    return dict(points, tree_then_mac=tree or mac, tree_then_fast=tree or fast,
                mac_then_tree=mac or tree, fast_then_tree=fast or tree,
                agreement=tree if close else None)


def audit(rows):
    groups = defaultdict(list)
    keys = []
    frames = {}
    for i, r in enumerate(rows):
        require(set(r) == set(COLUMNS) and None not in r.values(), i)
        record = {k: int(r[k]) for k in BASE[:3]}
        record.update(digest=r["digest"], width=int(r["width"]), height=int(r["height"]))
        record.update({k: float(r[k]) for k in BASE[-4:]})
        keys.append(record)
        require(0 <= record["x1"] < record["x2"] <= record["width"]
                and 0 <= record["y1"] < record["y2"] <= record["height"], i)
        points = {}
        for mode in MODES:
            start, query, n, coverage, failed = [int(r[mode + "_" + k]) for k in ATTRS[:5]]
            require(start > 0 and query > 0 and n >= 0 and int(r["decode_ns"]) > 0, i)
            require(coverage in (0, 1) and n >= coverage and failed in (0, 1) and (not failed or n == 0), i)
            if mode == "tree":
                require(n <= 160, i)
            key = (record["image"], mode)
            values = (start, n, failed, int(r["decode_ns"]))
            require(frames.setdefault(key, values) == values, i)
            a, b = r[mode + "_x"], r[mode + "_y"]
            require((a == "") == (b == ""), i)
            p = None
            if a != "":
                p = float(a), float(b)
                require(n > 0 and 0 <= p[0] <= record["width"] and 0 <= p[1] <= record["height"], i)
                require(not inside(p, record) or coverage, i)
            points[mode] = p
            groups[mode + "_coverage"].append(coverage)
            groups[mode + "_query"].append(query)
        for source, p in pick(points).items():
            groups[source].append("skip" if p is None else ("hit" if inside(p, record) else "miss"))
    require(hashlib.sha256(json.dumps(keys, separators=(",", ":")).encode()).hexdigest() == KEY,
            "paired screens and annotations")
    return groups, frames


def stats(samples):
    times = sorted(v / 1e6 for v in samples)
    return f"{median(times):.3f}/{times[math.ceil(.95 * len(times)) - 1]:.3f}"


def read(path):
    with path.open(newline="") as stream:
        reader = csv.DictReader(stream)
        require(reader.fieldnames == COLUMNS, "header")
        return audit(list(reader))


def describe(data):
    groups, frames = data
    print("Paired Screen2AX diagnostic / single static image, zero actual actions")
    print("method hit wrong abstain N")
    for source in METHODS:
        counts = Counter(groups[source])
        print(source, counts["hit"], counts["miss"], counts["skip"], sum(counts.values()))
    for mode in MODES:
        batch = [values for (_, method), values in frames.items() if method == mode]
        print(mode, "covered", sum(groups[mode + "_coverage"]), "images", len(batch),
              "empty", sum(n == 0 for _, n, _, _ in batch),
              "errors", sum(failed for _, _, failed, _ in batch),
              "read P50/P95 ms", stats(v[0] for v in batch),
              "search P50/P95 ms", stats(groups[mode + "_query"]))
    print("paired hits, tree then mac", dict(Counter((a == "hit", b == "hit")
                                                    for a, b in zip(groups["tree"], groups["mac"]))))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--join", type=Path, nargs=2, metavar=("KEY", "OBSERVATIONS"))
    args = parser.parse_args()
    if args.join:
        data = join(*args.join)
        audit(data)
        with args.csv.open("x", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=COLUMNS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(data)
    describe(read(args.csv))
