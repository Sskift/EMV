"""Offline audit. Optional prepared directories rederive the anonymous ID groups.

All IDs are zero-based: Screen2AX task IDs are paired row numbers (not source
Parquet offsets). Image IDs correspond to preparation order within each dataset.
No OCR, learned model, desktop APIs, original images or third-party packages
are needed to check the released records.
"""
import argparse
import csv
import hashlib
import json
import math
from collections import Counter, defaultdict
from itertools import combinations
from pathlib import Path

HERE = Path(__file__).resolve().parent
INDEX = "aaeff7fe5cc3da6e3efc7aa05ffb99ec471866942696cf97df011f20c3257a3d"
CENTERS = "bbabd717833f4d66bd61763175eae73379721893937cb4c6f140f1f936a9f466"
QUERIES = "54923267be512aac6bc3105e48e9935a3587a49278dbc51c097115e84ef4a02a"
ROOTS = "ea72510e20d292f64981704e702675bdc610ec6f903ce0b2f02c20a9a982ded4"
PNG = "e4c5d166db54ea3e3148e253ef66394ce214e81212d114cab98307cdb6466a89"


def check(ok, label):
    if not ok:
        raise ValueError(f"Unexpected audit data: {label}")


def sha(data):
    return hashlib.sha256(data).hexdigest()


def digest(value):
    return sha(json.dumps(value, separators=(",", ":"), sort_keys=True).encode())


def table(path, fields, expected):
    with path.open(encoding="utf-8", newline="") as fp:
        rows = list(csv.DictReader(fp))
    # Pin geometry, identity, and baseline decisions without pinning timings.
    check(digest([[r[k] for k in fields.split()] for r in rows]) == expected, path.name)
    return rows


def duplicates(values):
    by_value = defaultdict(list)
    for i, value in enumerate(values):
        by_value[value].append(i)
    return [ids for ids in by_value.values() if len(ids) > 1]


def box(r):
    return tuple(float(r[k]) for k in ("x1", "y1", "x2", "y2"))


def inside(p, r):
    x1, y1, x2, y2 = box(r)
    return x1 <= p[0] <= x2 and y1 <= p[1] <= y2


def disjoint(a, b):
    x1, y1, x2, y2 = box(a)
    u1, v1, u2, v2 = box(b)
    # A point on either boundary counts as inside. Touching is not disjoint.
    return x2 < u1 or u2 < x1 or y2 < v1 or v2 < y1


def ambiguities(rows, groups):
    ids = [i for group in groups for i in group]
    check(len(ids) == len(set(ids)) and all(0 <= i < len(rows) for i in ids), "group IDs")
    for group in groups:
        check(len({rows[i]["image"] for i in group}) == 1, "group mixes images")
        check(all(disjoint(rows[i], rows[j]) for i, j in combinations(group, 2)), "boxes intersect")
        for mode in ("tree", "mac", "englishFast"):
            points = {(rows[i][mode + "_x"], rows[i][mode + "_y"]) for i in group}
            check(len(points) == 1, "inconsistent fixed-input baseline")
    sizes = Counter(map(len, groups))
    check(sizes == {2: 26, 3: 5, 4: 2, 6: 1}, "duplicate-group counts")
    bound = len(rows) - len(ids) + len(groups)
    print(f"Screen2AX: {len(groups)} ambiguous groups, {len(ids)} rows, sizes {dict(sorted(sizes.items()))}")
    print(f"Same image + command, one deterministic point: at most {bound}/{len(rows)} hits")


def check_ax_files(directory, rows, centers, index):
    folder = directory / "paired"
    data = (folder / "queries.json").read_bytes()
    check(sha(data) == QUERIES, "prepared queries")
    queries = json.loads(data)
    check([q["image"] for q in queries] == [int(r["image"]) for r in rows], "query order")
    groups = duplicates((q["image"], q["text"]) for q in queries)
    check(groups == index["same_query_tasks"], "recomputed queries")
    roots = []
    for i in range(len(centers)):
        root = json.loads((folder / f"{i}.json").read_bytes())
        roots.append([root["role"], root["position"], root["size"]])
    check(digest(roots) == ROOTS, "prepared root geometry")
    shifted = {f"{op}_root_{kind}_tasks": []
               for op in ("add", "subtract") for kind in ("covered", "hit")}
    rejected = set()
    for i, r in enumerate(rows):
        image = int(r["image"])
        role, position, size = roots[image]
        x, y = map(float, position.split(";"))
        w, h = map(float, size.split(";"))
        check(role == "AXWindow" and (x or y), "zero or invalid root")
        scales = [s for s in (1, 2) if abs(s * w - int(r["width"])) <= 2
                  and abs(s * h - int(r["height"])) <= 2]
        if not scales:
            rejected.add(image)
            continue
        check(scales == [2], "unexpected scale")
        # Shift the same candidates. Do not rerank with answer boxes or
        # choose a per-example transform using a favorable score.
        for op, scale in (("add", scales[0]), ("subtract", -scales[0])):
            def hit(a, b):
                return inside((a + scale * x, b + scale * y), r)
            if any(hit(*p) for p in centers[image]):
                shifted[op + "_root_covered_tasks"].append(i)
            if r["tree_x"] and hit(float(r["tree_x"]), float(r["tree_y"])):
                shifted[op + "_root_hit_tasks"].append(i)
    check(sorted(rejected) == index["unmatched_root_images"], "mismatched roots")
    check(all(index[k] == v for k, v in shifted.items()), "shifted candidate results")
    print("Prepared Screen2AX: query groups and shifted centers recomputed,"
          f" {len(roots) - len(rejected)} roots at 2x")


def geometry(rows, centers, index):
    empty = {i for i, pts in enumerate(centers) if not pts}
    rejected = set(index["unmatched_root_images"])
    check(rejected <= empty, "root rejected but candidates present")
    total = Counter(int(r["image"]) for r in rows)
    check(len(centers) == 164 and set(total) == set(range(len(centers))), "frame set")
    print("No tree candidates (images/tasks):", len(empty), sum(total[i] for i in empty))
    for reason, ids in (("geometry mismatch", rejected), ("after filtering", empty - rejected)):
        print(f"  {reason}: {len(ids)}/{sum(total[i] for i in ids)}")
    coverage = selected = hits = 0
    for i, r in enumerate(rows):
        pts = centers[int(r["image"])]
        covered = any(inside(p, r) for p in pts)
        check(len(pts) == int(r["tree_count"]) and covered == int(r["tree_covered"]), i)
        coverage += covered
        if r["tree_x"]:
            selected += 1
            p = float(r["tree_x"]), float(r["tree_y"])
            check(any(math.dist(p, q) < 1e-6 for q in pts), i)
            hits += inside(p, r)
    print(f"Window-relative: {coverage} covered, {hits} hits for {selected} selected points")
    for op in ("subtract", "add"):
        covered = index[op + "_root_covered_tasks"]
        found = index[op + "_root_hit_tasks"]
        check(set(found) <= set(covered), "shifted hit outside candidates")
        print(f"  {op} root: {len(covered)} covered, {len(found)} hits")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--ax-prepared", type=Path, help="Directory containing paired/")
    parser.add_argument("--spot-prepared", type=Path, help="Directory containing images/")
    args = parser.parse_args()
    index = json.loads((HERE / "ambiguity.json").read_bytes())
    check(digest(index) == INDEX, "anonymous fixture index")
    ax = table(HERE / "measurements.csv",
               "image tree source digest width height x1 y1 x2 y2 tree_count tree_covered "
               "tree_x tree_y mac_x mac_y englishFast_x englishFast_y",
               "1f4d39bb270523d4f723ea646b8166ae4799210c6e799ec11b3b1dacc445105d")
    pages = [json.loads(line) for line in (HERE / "points.jsonl").read_bytes().splitlines()]
    centers = [p["tree"] for p in pages]
    check([p["image"] for p in pages] == list(range(164)) and digest(centers) == CENTERS, "centers")
    print("Saved records. Equality groups and root offsets require prepared files for rederivation.")
    ambiguities(ax, index["same_query_tasks"])
    geometry(ax, centers, index)
    if args.ax_prepared:
        check_ax_files(args.ax_prepared, ax, centers, index)
    spot = table(HERE.parent / "ScreenSpot" / "measurements.csv",
                 "task image platform kind x y w h width height mode",
                 "c30c187074a769624408aaef7c25395a546c2a555bb23f6168b44acfc88afd6b")
    files = {int(r["image"]) for r in spot}
    repeated = index["same_png_files"]
    check(files == set(range(231)) and repeated == [[23, 203]], "ScreenSpot identifiers")
    unique = len(files) - sum(len(group) - 1 for group in repeated)
    print(f"ScreenSpot: {len(files)} files, {unique} distinct PNG contents, duplicates {repeated}")
    if args.spot_prepared:
        hashes = [sha((args.spot_prepared / "images" / f"{i}.png").read_bytes()) for i in sorted(files)]
        check(digest(hashes) == PNG and duplicates(hashes) == repeated, "prepared PNG contents")
        print("Prepared ScreenSpot: recomputed all PNG byte hashes")


if __name__ == "__main__":
    main()
