"""Strip all labels from the local model inputs. Check against the literal baseline."""
import argparse
import csv
import hashlib
import json
import math
from pathlib import Path

from evaluate import MODES, audit, inside, require
from local_rank import LINKED

SOURCES = (*MODES, *LINKED)
ROOT = Path(__file__).parent
FILE = ROOT / "points.jsonl"


def strip(p):
    only = {"image": p["image"]}
    for source in SOURCES:
        only[source] = [[item["x"], item["y"]] for item in p[source]]
    return only


def pair(points, baseline):
    with baseline.open(newline="") as handle:
        rows = list(csv.DictReader(handle))
    audit(rows)
    require(len(points) == 164 and len(rows) == 993, "sample size")
    for i, p in enumerate(points):
        require(set(p) == set(SOURCES) | {"image"} and p["image"] == i, i)
    for i, row in enumerate(rows):
        p = points[int(row["image"])]
        goal = {k: float(row[k]) for k in ("x1", "y1", "x2", "y2", "width", "height")}
        for source in SOURCES:
            coords = p[source]
            require(all(0 <= x <= goal["width"] and 0 <= y <= goal["height"] for x, y in coords), i)
            if source in MODES:
                require(len(coords) == int(row[source + "_count"]), i)
                require(int(row[source + "_covered"]) == any(inside(v, goal) for v in coords), i)
                if row[source + "_x"] != "":
                    found = [float(row[source + "_" + a]) for a in ("x", "y")]
                    require(any(math.dist(found, v) < 1e-6 for v in coords), i)
        for linked, mode in (("linked_mac", "mac"), ("linked_fast", "englishFast")):
            require(p[linked][:len(p["shape"])] == p["shape"], i)
            require(set(map(tuple, p[linked][len(p["shape"]):])) <= set(map(tuple, p[mode])), i)
    return rows


def read(path):
    return list(map(json.loads, path.read_bytes().splitlines()))


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("expanded", type=Path)
    parser.add_argument("output", type=Path)
    parser.add_argument("--baseline", type=Path, default=ROOT / "measurements.csv")
    args = parser.parse_args()
    points = [strip(p) for p in read(args.expanded)]
    baseline = pair(points, args.baseline)
    with args.output.open("x") as stream:
        for p in points:
            print(json.dumps(p, separators=(",", ":")), file=stream)
    print("Anonymous candidate centers", hashlib.sha256(args.output.read_bytes()).hexdigest())
