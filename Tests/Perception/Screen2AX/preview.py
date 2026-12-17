"""Compare equal-sized local text previews using saved anonymous points only."""
import argparse
import csv
import hashlib
import json
import math
import random
import statistics
from collections import Counter
from pathlib import Path

POINTS = "b5aa95554eed2fb4f1bed3f5855247acb60f2e47b19ab0fc027342cf03037f37"
ROWS = "e890118e64b36549c11026957581f335d4d5016aa64cfd72d51a118db1aec66e"
BUDGET = 16
RADIUS = 12


def require(ok, message):
    if not ok:
        raise ValueError(message)


def verified(path, digest):
    require(hashlib.sha256(path.read_bytes()).hexdigest() == digest, str(path))
    return path


def d2(a, b):
    return (a[0] - b[0]) ** 2 + (a[1] - b[1]) ** 2


def number(ax, lines, radius, budget):
    # Inputs are unlabeled candidate centers. No queries, target boxes, times or scores.
    pool = [(p, min((d2(p, t) for t in ax), default=math.inf)) for p in lines]
    pool = [(p, d) for p, d in pool if d > radius ** 2]
    eligible = [p for p, _ in pool]
    spread = []
    while pool and len(spread) < min(160 - len(ax), budget):
        # Python max keeps the earliest equal value. Empty AX starts in saved order.
        p, distance = pool.pop(max(range(len(pool)), key=lambda i: pool[i][1]))
        if distance <= radius ** 2:
            break
        spread.append(p)
        pool = [(q, min(d, d2(q, p))) for q, d in pool]
    n = len(spread)
    # Exactly n additional positions on each image for all three policies.
    return dict(ax=ax, all_lines=lines, eligible=eligible, raw=lines[:n],
                ordered=eligible[:n], spread=spread)


def chance(points, n, inside):
    # Exact expectation of a uniform sample of n distinct OCR row indices.
    m = len(points)
    h = sum(map(inside, points))
    return 1 - math.comb(m - h, n) / math.comb(m, n)


def score(plans, rows):
    stats = [Counter() for _ in plans]
    times = {}
    for row in rows:
        i = int(row["image"])
        p = plans[i]
        n = len(p["spread"])
        s = stats[i]
        x1, y1, x2, y2 = (float(row[k]) for k in ("x1", "y1", "x2", "y2"))

        def inside(point):
            return x1 <= point[0] <= x2 and y1 <= point[1] <= y2

        ax = any(map(inside, p["ax"]))
        ocr = any(map(inside, p["all_lines"]))
        require(len(p["ax"]) == int(row["tree_count"]), "AX count")
        require(len(p["all_lines"]) == int(row["mac_count"]), "OCR count")
        require(ax == int(row["tree_covered"]) and ocr == int(row["mac_covered"]), "geometry")
        elapsed = int(row["mac_read_ns"])
        require(times.setdefault(i, elapsed) == elapsed, "OCR time must match on one image")
        s.update(tasks=1, ax=int(ax), union=int(ax or ocr))
        hits = {k: int(ax or any(map(inside, p[k]))) for k in ("raw", "ordered", "spread")}
        s.update(hits)
        delta = hits["spread"] - hits["ordered"]
        s.update(gain=int(delta > 0), loss=int(delta < 0), delta=delta)
        s["uniform"] += 1 if ax else chance(p["eligible"], n, inside)
        s["uniform_raw"] += 1 if ax else chance(p["all_lines"], n, inside)
    require(len(times) == 164, "task coverage across images")
    for i, s in enumerate(stats):
        s.update(images=1, badges=len(plans[i]["spread"]), ocr_ns=times[i])
    return stats


def total(stats):
    result = Counter()
    for s in stats:
        result.update(s)  # Counter addition would discard negative per-image deltas.
    return result


def main(root):
    data = root / "Tests" / "Perception" / "Screen2AX"
    saved = verified(data / "points.jsonl", POINTS)
    points = [json.loads(line) for line in saved.read_bytes().splitlines()]
    require([p["image"] for p in points] == list(range(164)), "image order")
    # Freeze all candidate choices before loading the task rows.
    settings = [(12, 8), (12, 16), (12, 32), (6, 16), (24, 16), (48, 16)]
    plans = {(r, k): [number(p["tree"], p["mac"], r, k) for p in points]
             for r, k in settings}
    with verified(data / "measurements.csv", ROWS).open(newline="", encoding="utf-8") as fp:
        rows = list(csv.DictReader(fp))
    require(len(rows) == 993, "task count")
    print("radius_px K badges AX raw uniform_raw eligible_order uniform_eligible spread gain loss union")
    groups = {}
    for key in settings:
        groups[key] = score(plans[key], rows)
        c = total(groups[key])
        print(*key, c["badges"], c["ax"], c["raw"], round(c["uniform_raw"], 2),
              c["ordered"], round(c["uniform"], 2), c["spread"], c["gain"], c["loss"], c["union"])
    stats = groups[RADIUS, BUDGET]
    c = total(stats)
    require(c["delta"] == c["gain"] - c["loss"] == c["spread"] - c["ordered"], "paired counts")
    deltas = [s["delta"] for s in stats]
    rng = random.Random(0)
    samples = sorted(sum(rng.choices(deltas, k=len(deltas))) for _ in range(10_000))
    print("Image-level wins / ties / losses:", sum(x > 0 for x in deltas),
          deltas.count(0), sum(x < 0 for x in deltas))
    print("Image bootstrap net counts P2.5/50/97.5:", *(samples[i] for i in (249, 4999, 9749)))
    print("AX gate images tasks badges AX ordered spread union OCR_seconds (one pass per image)")
    for label, permit in [("empty", lambda n: n == 0), ("nonempty", lambda n: n > 0),
                          ("0..8", lambda n: n <= 8), ("all", lambda n: True)]:
        t = total([s for s, p in zip(stats, points) if permit(len(p["tree"]))])
        print(label, *(t[k] for k in ("images", "tasks", "badges", "ax", "ordered",
                                     "spread", "union")), round(t["ocr_ns"] / 1e9, 2))
    costs = sorted(s["ocr_ns"] / 1e6 for s in stats)
    print("Saved accurate OCR P50/P95 ms:", round(statistics.median(costs), 3),
          round(costs[math.ceil(0.95 * len(costs)) - 1], 3))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("repo", type=Path, nargs="?", default=Path.cwd())
    main(parser.parse_args().repo)
