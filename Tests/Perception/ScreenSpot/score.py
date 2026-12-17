"""Join predictions with labels only after grounding. Check the published CSV offline."""
import argparse
import csv
import hashlib
import json
import math
from collections import Counter
from pathlib import Path
from statistics import median

from dataset import original, require

ANCHORS = "c2b717fe7e6943de7dc61116d8bc9aaad745ddf8b5ea648066c60828b70d5a23"
MODES = ("mac", "englishFast")
METHODS = ("strict", "literal", "words", "ranked")
COLUMNS = ("task image platform kind x y w h width height mode failed decode_ns vision_ns "
           "match_ns centers covered").split() + [m + "_" + c for m in METHODS for c in "xy"]
META = COLUMNS[:8]


def inside(point, row):
    return (row["x"] <= point[0] <= row["x"] + row["w"]
            and row["y"] <= point[1] <= row["y"] + row["h"])


def parse(value):
    return value["x"], value["y"]


def labels(annotations):
    rows = original(annotations)
    ids = sorted({r["img_filename"] for r in rows})
    return [dict(zip(META, (i, ids.index(r["img_filename"]), r["data_source"],
                            r["data_type"], *r["bbox"]))) for i, r in enumerate(rows)]


def join(annotations, observations):
    metadata = labels(annotations)
    results = []
    with observations.open(encoding="utf-8") as stream:
        received = set()
        for line in stream:
            o = json.loads(line)
            key = (o["image"], o["mode"])
            require(key not in received and 0 <= key[0] < 231 and key[1] in MODES, key)
            received.add(key)
            centers = {parse(p) for p in o["centers"]}
            require(all(0 <= x <= o["width"] and 0 <= y <= o["height"] for x, y in centers), key)
            for answer in o["answers"]:
                m = metadata[answer["task"]]
                require(key[0] == m["image"], key)
                result = dict(m, mode=o["mode"], width=o["width"], height=o["height"],
                              decode_ns=o["decodeNS"], vision_ns=o["visionNS"],
                              failed=int(o["failed"]), match_ns=answer["matchNS"],
                              centers=len(centers), covered=int(any(inside(p, m) for p in centers)))
                for method in METHODS:
                    point = parse(answer[method]) if answer.get(method) else None
                    require(point is None or point in centers, (key, method))
                    result[method + "_x"], result[method + "_y"] = point or ("", "")
                results.append(result)
        require(len(received) == 462, "images")
    return sorted(results, key=lambda r: (r["task"], MODES.index(r["mode"])))


def check(rows):
    require(len(rows) == 668, "coverage")
    metadata = []
    timings = {}
    frames = {}
    all_rows = []
    for j, raw in enumerate(rows):
        require(set(raw) == set(COLUMNS) and None not in raw.values(), j)
        row = {k: int(raw[k]) for k in COLUMNS[:17] if k not in ("platform", "kind", "mode")}
        row.update({k: raw[k] for k in ("platform", "kind", "mode")})
        i, channel = divmod(j, 2)
        key = (row["image"], row["mode"])
        require(row["task"] == i and row["mode"] == MODES[channel], j)
        meta = [row[k] for k in META]
        if channel == 0:
            metadata.append(meta)
        else:
            require(metadata[-1] == meta, j)
        identity = (row["width"], row["height"], row["decode_ns"], row["platform"])
        require(frames.setdefault(row["image"], identity) == identity, j)
        values = (row["vision_ns"], row["failed"], row["centers"])
        require(timings.setdefault(key, values) == values, j)
        require(min(row[k] for k in ("width", "height", "decode_ns", "vision_ns", "match_ns")) > 0, j)
        require(0 <= row["x"] < row["x"] + row["w"] <= row["width"]
                and 0 <= row["y"] < row["y"] + row["h"] <= row["height"], j)
        require(row["failed"] in (0, 1) and row["covered"] in (0, 1)
                and row["centers"] >= row["covered"] and (not row["failed"] or not row["centers"]), j)
        row["ranked_point"] = None
        for method in METHODS:
            a, b = raw[method + "_x"], raw[method + "_y"]
            require((a == "") == (b == ""), j)
            if a == "":
                row[method] = "skip"
            else:
                point = float(a), float(b)
                require(row["centers"] and 0 <= point[0] <= row["width"]
                        and 0 <= point[1] <= row["height"], j)
                if method == "ranked":
                    row["ranked_point"] = point
                row[method] = "hit" if inside(point, row) else "miss"
                require(row[method] != "hit" or row["covered"], j)
        if row["literal"] != "skip" or row["words"] != "skip":
            source = "literal" if row["literal"] != "skip" else "words"
            require(all(raw["ranked_" + c] == raw[source + "_" + c] for c in "xy"), j)
        all_rows.append(row)
    require(set(frames) == set(range(231)) and len(timings) == 462, "image identity")
    digest = hashlib.sha256(json.dumps(metadata, separators=(",", ":")).encode()).hexdigest()
    require(digest == ANCHORS, "public answer key")
    return all_rows


def read(path):
    with path.open(newline="") as fp:
        reader = csv.DictReader(fp)
        require(reader.fieldnames == COLUMNS, "columns")
        return check(list(reader))


def stats(times):
    ordered = sorted(t / 1e6 for t in times)
    return f"{median(ordered):.3f}/{ordered[math.ceil(.95 * len(ordered))-1]:.3f}"


def describe(checked):
    print("Single screenshot, no input events. Outcomes are hit/wrong/abstain. Times in ms.")
    print("mode platform class N any-center", *METHODS)
    for mode in MODES:
        for platform in ("all", "macos", "windows", "shop"):
            group = [r for r in checked if r["mode"] == mode and platform in ("all", r["platform"])]
            for kind in ("all", "text", "icon"):
                rows = [r for r in group if kind in ("all", r["kind"])]
                def score(name):
                    counts = Counter(r[name] for r in rows)
                    return "/".join(str(counts[k]) for k in ("hit", "miss", "skip"))
                print(mode, platform, kind, len(rows), sum(r["covered"] for r in rows),
                      *(score(name) for name in METHODS))
            images = {r["image"]: r for r in group}.values()
            print(" frames", len(images), "failed", sum(r["failed"] for r in images),
                  "P50/P95 decode", stats(r["decode_ns"] for r in images),
                  "Vision+filter", stats(r["vision_ns"] for r in images),
                  "query all methods", stats(r["match_ns"] for r in group))

    for platform in ("all", "macos"):
        pairs = [(a, b) for a, b in zip(checked[::2], checked[1::2])
                 if platform in ("all", a["platform"])]
        both = [(a, b) for a, b in pairs if a["ranked_point"] and b["ranked_point"]
                and max(abs(x - y) for x, y in zip(a["ranked_point"], b["ranked_point"])) <= 6]
        print(platform, "post-hoc agreement within 6px on both axes", len(both), "of", len(pairs),
              "hit", sum(a["ranked"] == "hit" for a, _ in both),
              "wrong", sum(a["ranked"] == "miss" for a, _ in both))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path)
    parser.add_argument("--join", type=Path, nargs=2, metavar=("ANNOTATIONS", "PREDICTIONS"))
    args = parser.parse_args()
    if args.join:
        data = join(*args.join)
        check(data)
        with args.csv.open("x", encoding="utf-8", newline="") as out:
            writer = csv.DictWriter(out, fieldnames=COLUMNS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(data)
    describe(read(args.csv))
