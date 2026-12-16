"""Compare two native final-only selectors on the same fixed ASR text.

The fixtures are hidden, local to a child process, never desktop targets.
All results are live AppKit receipts or explicit abstentions. No rewrite
of the measured end-to-end timestamps and no new provider requests.
"""

import argparse
import json
import random
import tempfile
from contextlib import contextmanager
from pathlib import Path
from types import SimpleNamespace

import benchmark_views as vb
import cloud_benchmark as cloud
import router_baseline
import view_report as report

BIN = vb.ROOT / ".build"


@contextmanager
def local_host(binary):
    proc = vb.host(binary)
    try:
        yield proc, vb.offset(proc)
    finally:
        proc.stdin.close()
        if proc.wait(timeout=8):
            raise RuntimeError("isolated fixture failed to exit cleanly")


def examples(proc, clock):
    for name in ("text", "archive"):
        for r in vb.tests(SimpleNamespace(mode=name), proc, clock):
            yield name, r
    for name in ("sense", "para", "qwen", "qwen-no-vocabulary"):
        saved = report.load(name)
        rng = random.Random(20161217)
        manifest = list(vb.manifest())
        rng.shuffle(manifest)
        assert len(manifest) == len(saved)
        for r, (sample, case) in zip(saved, manifest):
            assert r["id"] == sample["id"] and r["want"] == case["want"]
            vb.prepare(proc, case["scene"], rng)
            current = vb.measured(proc, clock, r["text"], r["want"], None)
            yield name, dict(r, **current)
    rows = report.load("doubao")
    tasks = list(cloud.schedule())
    assert len(tasks) == len(rows)
    for r, t in zip(rows, tasks):
        if r["strategy"] != "predict":
            continue
        assert r["id"] == t["id"] and r["want"] == t["want"]
        assert "/".join(u["name"] for u in t["labels"]) == r["order"]
        info = {"labels": t["labels"], "detail": t["scene"] == "tasks"}
        assert vb.emit(proc, info)["status"] == "ready"
        active = vb.measured(proc, clock, r["text"], r["want"], None)
        yield "doubao", dict(r, mode=r["group"], **active)
    for r in report.load("stream-control"):
        labels = [{"name": name, "role": "AXButton"} for name in json.loads(r["orders"])[0]]
        assert vb.emit(proc, {"labels": labels})["status"] == "ready"
        current = vb.measured(proc, clock, r["text"], r["want"], None)
        yield "stream-control", dict(r, mode="general", **current)


def compare(old, new):
    with local_host(old) as (proc, sync):
        left = list(examples(proc, sync))
    with local_host(new) as (proc, sync):
        right = list(examples(proc, sync))
    assert len(left) == len(right) == 1329
    rows = []
    for (first, a), (second, b) in zip(left, right):
        assert first == second
        attrs = {k: a[k] for k in ("id", "mode", "text", "want")}
        assert all(b[k] == v for k, v in attrs.items())
        for trial in (a, b):
            assert trial["outcome"] in {"correct", "no_press", "abstain"}
            if trial["route"] == "view":
                assert trial["review"] == 1 and trial["action"]
            if trial["want"] == "-":
                assert not trial["action"]
        if a["action"]:
            assert a["action"] == b["action"] and a["review"] == b["review"]
        if a["route"] in ("reject", "veto"):
            assert b["route"] in ("reject", "veto")
        rows.append(
            dict(
                dataset=first,
                **attrs,
                before=a["route"],
                after=b["route"],
                previous=a["action"],
                current=b["action"],
                review=b["review"],
            )
        )
    return rows


def changes(rows):
    return [r for r in rows if r["before"] != r["after"] or r["previous"] != r["current"]]


def summary(rows):
    for name in dict.fromkeys(r["dataset"] for r in rows):
        for mode in dict.fromkeys(r["mode"] for r in rows if r["dataset"] == name):
            group = [r for r in rows if r["dataset"] == name and r["mode"] == mode]
            yield dict(
                dataset=name,
                mode=mode,
                positive=sum(r["want"] != "-" for r in group),
                negative=sum(r["want"] == "-" for r in group),
                correct_before=sum(r["previous"] == r["want"] for r in group),
                correct_after=sum(r["current"] == r["want"] for r in group),
                veto_before=sum(r["before"] == "veto" for r in group),
                veto_after=sum(r["after"] == "veto" for r in group),
                wrong=sum(r["current"] not in ("", r["want"]) for r in group),
                missed_review=sum(r["after"] == "view" and not r["review"] for r in group),
            )


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("report", choices=["changes", "summary"], default="summary", nargs="?")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory() as tmp:
        folder = Path(tmp)
        router_baseline.build(folder)
        batch = compare(folder / "view-bench", BIN / "view-bench")
    print(report.render(changes(batch) if args.report == "changes" else summary(batch)).decode(), end="")
