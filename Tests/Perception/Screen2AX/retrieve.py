"""Optional, CPU-only top-8 suggestions on the public Screen2AX paired inputs."""
import argparse
import csv
import hashlib
import json
import os
from pathlib import Path
import sys
import time

from local_rank import clean, entries, QUERIES

ARMS = ("tree", "tree_fast", "linked_fast")
FIELDS = "task image arm count build_ns query_ns ordinals cosine".split()
now = time.monotonic_ns


def label(item):
    text = clean(item["text"])
    if not text or text == "(unlabeled)":
        return item["role"].removeprefix("AX")
    return text


def predict(queries, expanded, model, output):
    if hashlib.sha256(queries.read_bytes()).hexdigest() != QUERIES:
        raise ValueError("Expected the paired tasks")
    sys.path.insert(0, str(Path(__file__).resolve().parents[3] / "scripts"))
    import numpy as np
    import onnxruntime as ort
    from local_selector import Embeddings

    ort.disable_telemetry_events()
    engine = Embeddings(model)
    tasks = json.loads(queries.read_bytes())
    pages = list(map(json.loads, expanded.read_bytes().splitlines()))
    if [p["image"] for p in pages] != list(range(164)):
        raise ValueError("Missing page")
    with output.open("x", newline="") as stream:
        writer = csv.writer(stream, lineterminator="\n")
        writer.writerow(FIELDS)
        for i, page in enumerate(pages):
            k = i % len(ARMS)
            for arm in ARMS[k:] + ARMS[:k]:
                start = now()
                labels = [label(item) for _, _, item in entries(page, arm)]
                unique = dict.fromkeys(labels)
                slots = {s: ix for ix, s in enumerate(unique)}
                # Batch labels within a window only. No cross-window reuse.
                if labels:
                    names = list(unique)
                    encoded = np.concatenate([engine.encode(names[j:j + 16])
                                              for j in range(0, len(names), 16)])
                    index = encoded[[slots[s] for s in labels]]
                build = now() - start
                for task_id, query in enumerate(tasks):
                    if query["image"] != i:
                        continue
                    start = now()
                    order, sims = [], []
                    if labels:
                        scores = index @ engine.encode([query["text"]])[0]
                        if not np.isfinite(scores).all():
                            raise ValueError("Invalid scores")
                        order = np.argsort(-scores, kind="stable")[:8].tolist()
                        sims = scores[order].tolist()
                    elapsed = now() - start
                    writer.writerow((task_id, i, arm, len(labels), build, elapsed,
                                     " ".join(map(str, order)),
                                     " ".join(f"{s:.7f}" for s in sims)))
            stream.flush()


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("queries", "expanded", "model", "output"):
        parser.add_argument(name, type=Path)
    predict(**vars(parser.parse_args()))
