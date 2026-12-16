"""Replay each real partial at its recorded offset. No live models or desktop input."""

import argparse
import csv
import json
import subprocess
from pathlib import Path

import cloud_benchmark as c


def inputs():
    path = c.vb.ROOT / "docs/data/views/doubao.csv"
    rows = list(csv.DictReader(path.open(encoding="utf-8")))
    tasks = list(c.schedule())
    assert len(rows) == len(tasks)
    for x, t in zip(rows, tasks):
        assert x["sha"] == t["sha256"] and x["id"] == t["id"] and x["strategy"] == t["strategy"]
        assert x["order"] == "/".join(e["name"] for e in t["labels"])
        yield (
            x,
            {
                "labels": t["labels"],
                "text": x["text"],
                "release": float(x["end"]),
                "final": float(x["final"]),
                "partials": json.loads(x["partials"]),
            },
        )
    path = c.vb.ROOT / "docs/data/views/qwen-deepseek.csv"
    for row in csv.DictReader(path.open(encoding="utf-8")):
        if row["mode"] != "predict":
            continue
        key = "Q" + row["id"].zfill(2)
        test = {
            "labels": [{"name": label, "role": "AXButton"} for label in row["order"].split("/")],
            "text": row["text"],
            "final": float(row["voice"]) + float(row["voiced_final"]),
            "partials": [{"ms": t, "text": s} for t, s, _ in json.loads(row["partials"])],
        }
        yield {"id": key, "strategy": "predict", "group": "qwen"}, test
    path = c.vb.ROOT / "docs/data/views/stream-control.csv"
    for row in csv.DictReader(path.open(encoding="utf-8")):
        test = {
            "labels": [{"name": label, "role": "AXButton"} for label in json.loads(row["orders"])[0]],
            "text": row["text"],
            # The speech-only trial saved the worst producer jitter, not
            # the last send time. Use the pessimistic end of that interval.
            "release": float(row["audio_ms"]) + float(row["drift_ms"]),
            "final": float(row["last_ms"]) + float(row["voiced_final"]),
            "partials": json.loads(row["partials"]),
        }
        yield (
            {
                "id": row["id"],
                "strategy": "predict",
                "group": "unseen" if row["want"] != "-" else "unseen-veto",
            },
            test,
        )


def add_endings(tasks, path):
    # Inject the forecast only after a measured local decode, never at the
    # beginning of the partial packet. Superseded or late results are lost.
    items = {r["id"]: t for r, t in tasks if r["group"] in {"unseen", "unseen-veto"}}
    injected = {code: [] for code in items}
    with path.open(encoding="utf-8") as f:
        for row in csv.DictReader(f):
            case = items[row["id"]]
            parts = case["partials"]
            idx = int(row["seq"])
            origin = parts[idx]
            key = origin["text"].strip().removesuffix("。")
            assert row["partial"] == key
            assert abs(float(row["start"]) - origin["ms"]) < 0.001
            ready = origin["ms"] + float(row["decode"])
            assert abs(ready - float(row["end"])) < 0.002
            assert row["decode"] and float(row["decode"]) >= float(row["ttft"]) > 0
            if not row["suffix"] or ready >= case["final"]:
                continue
            if idx + 1 < len(parts) and ready >= parts[idx + 1]["ms"]:
                continue
            injected[row["id"]].append(
                dict(ms=ready, text=origin["text"], predicted=key + row["suffix"])
            )
    for code, hints in injected.items():
        parts = items[code]["partials"]
        parts.extend(hints)
        parts.sort(key=lambda r: r["ms"])


def add_release(tasks, mode, shadow=None):
    hints = {}
    if shadow:
        with shadow.open(encoding="utf-8") as f:
            for item in csv.DictReader(f):
                frames = json.loads(item["frames"])
                assert frames and frames[-1]["audio"] == float(item["audio"])
                assert all(i["ms"] >= i["observed"] - 0.002 >= i["audio"] - 0.003 for i in frames)
                assert len({i["ms"] for i in frames}) == len(frames)
                assert item["id"] not in hints
                hints[item["id"]] = frames
        assert len(hints) == 56
    for row, case in tasks:
        if "release" not in case:
            continue
        release = case["release"]
        end = case["final"]
        parts = case["partials"]

        # A candidate is bound to the most recent confirmed ASR prefix. Keep
        # earlier punctuation, qualifiers and reversals. Never skip a packet.
        def latest(t):
            return next((a["text"] for a in reversed(parts) if a["ms"] <= t), "")

        if release >= end:
            continue
        extra = []
        for p in parts:
            p["finishing"] = p["ms"] >= release
        if row["id"] in hints and row["strategy"] == "predict":
            frames = hints[row["id"]]
            if mode == "keyup":
                before = [f for f in frames if f["ms"] <= release]
                frames = before[-1:] + [f for f in frames if f["ms"] > release]
            elif mode == "last":
                frames = frames[-1:]
            else:
                raise ValueError("unknown shadow strategy")
            for f in frames:
                ready = max(release, f["ms"])
                if ready >= end:
                    continue
                prior = latest(ready)
                origin = prior.strip().removesuffix("。")
                word = f["text"].strip().removesuffix("。")
                if len(origin) >= 3 and word.startswith(origin) and len(word) > len(origin):
                    extra.append(dict(ms=ready, text=prior, predicted=word, finishing=True))
        if mode == "keyup" and latest(release) and not any(e["ms"] == release for e in extra):
            extra.append(dict(ms=release, text=latest(release), finishing=True))
        parts.extend(extra)
        parts.sort(key=lambda a: a["ms"])


def evaluate(binary, previous=False, repeat=False, endings=None, release=None, shadow=None):
    tasks = list(inputs())
    if endings:
        add_endings(tasks, endings)
    if release:
        add_release(tasks, release, shadow)
    contents = "".join(json.dumps(t, ensure_ascii=False) + "\n" for r, t in tasks)
    job = subprocess.run(
        [binary, *(["--previous"] if previous else []), *(["--repeat"] if repeat else [])],
        input=contents,
        text=True,
        encoding="utf-8",
        stdout=-1,
        check=True,
    )
    responses = [json.loads(s) for s in job.stdout.splitlines()]
    assert len(responses) == len(tasks)
    rows = []
    for (r, _), v in zip(tasks, responses):
        rows.append(
            {
                "id": r["id"],
                "group": r["group"],
                "pass": r["strategy"],
                "route": v["route"],
                "speculative": v["speculative"],
                "final": v["final"],
                "lead_ms": round(v["lead"], 3),
            }
        )
    return rows


def describe(rows):
    for group in ["planning", "novel", "views", "negative", "qwen", "unseen", "unseen-veto"]:
        sub = [r for r in rows if r["group"] == group and r["pass"] == "predict"]
        print(
            group,
            len(sub),
            "proposed",
            sum(r["speculative"] for r in sub),
            "including final",
            sum(r["speculative"] + r["final"] for r in sub),
            "eligible before final",
            sum(r["lead_ms"] > 0 for r in sub),
            ">=300ms",
            sum(r["lead_ms"] >= 300 for r in sub),
            "local",
            sum(r["route"] == "view" for r in sub),
        )


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--binary", type=Path, default=c.vb.ROOT / ".build/trace-trigger")
    p.add_argument("--output", type=Path)
    arm = p.add_mutually_exclusive_group()
    arm.add_argument("--previous", action="store_true")
    arm.add_argument("--repeat", action="store_true", help="optimistic upper bound for an exact repeat")
    arm.add_argument("--endings", type=Path, help="forecast measurements on unseen scenes")
    arm.add_argument("--release", choices=["drain", "keyup", "last"])
    p.add_argument("--shadow", type=Path)
    args = p.parse_args()
    if args.shadow and args.release not in ("keyup", "last"):
        p.error("--shadow requires --release keyup or last")
    rows = evaluate(args.binary, args.previous, args.repeat, args.endings, args.release, args.shadow)
    describe(rows)
    if args.output:
        with args.output.open("x", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]), lineterminator="\n")
            w.writeheader()
            w.writerows(rows)
