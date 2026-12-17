"""Re-run Qwen over the eight nearest candidates from a separate, answer-free retrieval."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path

from local_rank import Local, FIELDS, QUERIES, entries, now

ARMS = ("tree_fast", "linked_fast")


def predict(queries, expanded, ranking, model, output):
    if hashlib.sha256(queries.read_bytes()).hexdigest() != QUERIES:
        raise ValueError("Expected the paired tasks")
    tasks = json.loads(queries.read_bytes())
    pages = list(map(json.loads, expanded.read_bytes().splitlines()))
    if [p["image"] for p in pages] != list(range(164)):
        raise ValueError("Missing page")
    order = {}
    with ranking.open(newline="") as stream:
        for r in csv.DictReader(stream):
            arm, i, image = r["arm"], int(r["task"]), int(r["image"])
            if arm not in ARMS:
                continue
            if not 0 <= i < len(tasks) or not 0 <= image < len(pages):
                raise ValueError("Index out of range")
            ids = list(map(int, r["ordinals"].split()))
            n = len(entries(pages[image], arm))
            if (tasks[i]["image"] != image or (arm, i) in order or int(r["count"]) != n or
                    len(ids) != min(8, n) or len(ids) != len(set(ids)) or not all(0 <= x < n for x in ids)):
                raise ValueError("Invalid shortlisted candidates")
            order[arm, i] = ids
    if len(order) != len(tasks) * len(ARMS):
        raise ValueError("Incomplete retrieval")
    engine = Local(model)
    with output.open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(FIELDS)
        for index, task in enumerate(tasks):
            i = task["image"]
            page = pages[i]
            for arm in ARMS[::(-1 if index % 2 else 1)]:
                # Only the list of nearest labels is supplied to the generator.
                # Its labels and codes depend on the actual request. No cross-query prefix.
                start = now()
                candidates = entries(page, arm)
                options = [candidates[j] for j in order[arm, index]]
                tokens = engine.prefill(page, options)
                prep = now() - start
                result = engine.choose(task["text"])
                writer.writerow((index, i, arm, len(options), tokens, prep, *result))
            if index % 50 == 0:
                stream.flush()
                print("queries", index + 1, "of", len(tasks), flush=True)


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("queries", "expanded", "ranking", "model", "output"):
        parser.add_argument(name, type=Path)
    predict(**vars(parser.parse_args()))
