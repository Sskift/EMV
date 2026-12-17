"""Pair the first public Screen2AX-Tree and Screen2AX-Task shards by identical RGB pixels."""
from collections import Counter
from pathlib import Path
import argparse
import hashlib
import io
import json
import os
import struct
import subprocess

import pyarrow.parquet as pq
from PIL import Image

PARTS = (
    ("Task", "e721f729d22db7e38d2a0359bce8fe77037d6ab0", 3, 227140718,
     "4b21f598efabdd5e17ddf238ff81eb9c4de2d2a7e9a57607908506a9fe6ef827"),
    ("Tree", "be62204c771ab82b40640252408d1e98102abf0c", 2, 322562541,
     "db83eb693235c5cfcb634cdf1f7b666cf7e03062cd5d8256b67de165e47da06e")
)


def verify(test, detail):
    if not test:
        raise ValueError(detail)


def sources(folder, download):
    if download:
        folder.mkdir(mode=0o700)
    for kind, revision, count, length, digest in PARTS:
        dest = folder / f"{kind}0.complete"
        if download:
            url = (f"https://huggingface.co/datasets/macpaw-research/Screen2AX-{kind}"
                   f"/resolve/{revision}/data/train-00000-of-{count:05d}.parquet")
            with dest.open("xb") as out:
                subprocess.run(["curl", "-q", "-fsSL", "--max-time", "900", "--proto", "=https",
                                "--max-filesize", str(length), url], check=True, stdout=out)
        with dest.open("rb") as fd:
            verify(not dest.is_symlink() and dest.stat().st_size == length
                   and hashlib.file_digest(fd, "sha256").hexdigest() == digest, kind)


def identify(data):
    with Image.open(io.BytesIO(data)) as im:
        verify(im.mode == "RGB" and 0 < im.width * im.height <= 50000000, "unexpected image")
        h = hashlib.sha256(struct.pack(">II", *im.size))
        h.update(im.tobytes())
        return h.hexdigest(), im.size


def stream(path, fields):
    counter = 0
    for batch in pq.ParquetFile(path).iter_batches(batch_size=16, columns=fields):
        for row in batch.to_pylist():
            yield counter, row
            counter += 1


def filtered(tree):
    # Remove values and any data not needed for the accessibility replay.
    return {**{k: tree.get(k) for k in ("name", "description", "role", "position", "size")},
            "children": [filtered(c) for c in (tree.get("children") or [])]}


def select(folder):
    tree_info = {}
    counts = Counter()
    result = folder / "paired"
    result.mkdir(mode=0o700)
    # No labels or target boxes enter the join. Exclude non-unique trees
    # even if two identical windows happen to offer the same controls.
    for index, row in stream(folder / "Tree0.complete", ["image.bytes", "accessibility"]):
        data = row["image"]["bytes"]
        digest, size = identify(data)
        counts["trees"] += 1
        if digest in tree_info:
            tree_info[digest] = None
        else:
            tree_info[digest] = (index, size, row["accessibility"])
    cached = {}
    saved = {}
    tasks, answers = [], []
    fields = ["image.bytes", "command", "image_width", "image_height", "x1", "y1", "x2", "y2"]
    for index, row in stream(folder / "Task0.complete", fields):
        data = row["image"]["bytes"]
        binary = hashlib.sha256(data).hexdigest()
        if binary not in cached:
            cached[binary] = identify(data)
        digest, size = cached[binary]
        counts["tasks"] += 1
        if digest not in tree_info:
            counts["unpaired"] += 1
            continue
        if tree_info[digest] is None:
            counts["ambiguous"] += 1
            continue
        tree_id, _, annotation = tree_info[digest]
        w, h = size
        if (row["image_width"], row["image_height"]) != (w, h):
            counts["dimension_mismatch"] += 1
            continue
        x1, y1, x2, y2 = (row[k] for k in ("x1", "y1", "x2", "y2"))
        if not (0 <= x1 < x2 <= w and 0 <= y1 < y2 <= h):
            counts["invalid_box"] += 1
            continue
        if digest not in saved:
            image = len(saved)
            saved[digest] = image
            verify(data[:2] == b"\xff\xd8", "task image is not JPEG")
            with (result / f"{image}.jpg").open("xb") as stream_out:
                stream_out.write(data)
            with (result / f"{image}.json").open("x") as stream_out:
                json.dump(filtered(json.loads(annotation)), stream_out)
        tasks.append(dict(image=saved[digest], text=row["command"]))
        answers.append(dict(image=saved[digest], tree=tree_id, source=index, digest=digest,
                            width=w, height=h, x1=x1, y1=y1, x2=x2, y2=y2))
        counts["paired"] += 1
    verify(counts["trees"] == 564 and counts["tasks"] == 1978, "shard row count")
    print(dict(counts), "unique matched screens", len(saved))
    for path, data in [(result / "queries.json", tasks), (folder / "key.json", answers)]:
        with path.open("x") as out:
            json.dump(data, out, ensure_ascii=False, separators=(",", ":"))
        with path.open("rb") as inp:
            print(path.name, hashlib.file_digest(inp, "sha256").hexdigest())


if __name__ == "__main__":
    os.umask(0o077)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("directory", type=Path)
    parser.add_argument("--download", action="store_true", help="fetch the two pinned first shards")
    args = parser.parse_args()
    sources(args.directory, args.download)
    select(args.directory)
