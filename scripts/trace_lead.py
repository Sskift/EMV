#!/usr/bin/env python3
"""Offline: how much earlier can a compatible model request start? No prediction of click times."""

import argparse
import collections
import csv
import hashlib
import json
import statistics
import subprocess
import tempfile
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
DATA = ROOT / "docs/data"


def read(name):
    with (DATA / (name + ".csv")).open(encoding="utf-8") as f:
        return list(csv.DictReader(f))


def recordings():
    # Include only faithful finals in this diagnostic, irrespective of partials.
    # Do not let a shortened or duplicated utterance count as an opportunity.
    for dataset in ("ab-speech-ab", "ab-speech-tail"):
        for i, r in enumerate(read(dataset), 1):
            if r["command"] == "点击减少" or r["match"] != "1":
                continue
            final = float(r["asr_ms"])
            base = {"dataset": dataset, "row": i, "command": r["command"], "mode": r["mode"]}
            events = json.loads(r["partials"])
            assert events == sorted(events, key=lambda x: x[0])
            yield (
                base,
                {
                    "partials": [{"at": t, "words": s} for t, s in events if t <= final],
                    "final": {"at": final, "words": r["text"]},
                },
            )


def mixed(items, model):
    # Reuse one previously recorded stream per utterance across modes.
    # This is a paired counterfactual, not a concurrent model measurement.
    local = {x["command"]: x for x in read("local-" + model)}
    for row, data in items:
        rec = local.get(row["command"])
        if not rec:
            continue
        original = read(row["dataset"])[row["row"] - 1]
        if float(rec["audio_ms"]) != float(original["audio_ms"]):
            raise ValueError("unmatched sample duration")
        hints = [
            {"at": ms, "words": txt, "hint": True}
            for ms, txt in json.loads(rec["updates"])
            if ms < 0 and ms < data["final"]["at"]
        ]
        revisions = sorted(data["partials"] + hints, key=lambda e: e["at"])
        yield row, dict(data, partials=revisions)


BASELINE = "3427a13b537744076391f5d747dfcc5be8506c77"
FILES = (
    "Branches.swift",
    "NavigationPair.swift",
    "Overlap.swift",
    "Protocol.swift",
    "Route.swift",
    "VoiceTail.swift",
)
DIGEST = "3082e327d644c3790d5d8c73c9362292eb4031af5a439b300b9d2921af14c65f"


def baseline_core(folder):
    # The offline kit ships the six decision files. A checkout can instead
    # read them from its own Git history. Neither route needs a second app,
    # network client, credential or change to the checked-out branch.
    bundled = ROOT / "baseline" / BASELINE
    folder.mkdir()
    digest = hashlib.sha256()
    for name in FILES:
        if bundled.is_dir():
            body = (bundled / name).read_bytes()
        else:
            body = subprocess.check_output(
                ["git", "show", f"{BASELINE}:Sources/VoiceCore/{name}"], cwd=ROOT
            )
        digest.update(name.encode() + b"\0" + len(body).to_bytes(8, "big") + body)
        (folder / name).write_bytes(body)
    if digest.hexdigest() != DIGEST:
        raise ValueError("0.4.1 baseline sources differ. Refusing to compile.")
    return folder


def compiler(out, baseline=False):
    sources = baseline_core(out.parent / "old") if baseline else ROOT / "Sources/VoiceCore"
    files = [p for p in sorted(sources.glob("*.swift")) if p.name != "Network.swift"]
    subprocess.run(
        [
            "swiftc",
            "-parse-as-library",
            *(["-D", "EMV_041"] if baseline else []),
            *files,
            ROOT / "scripts/trace-lead.swift",
            "-o",
            out,
        ],
        check=True,
    )


def run(items, binary, views=False):
    return subprocess.run(
        [binary, *(["--views"] if views else [])],
        text=True,
        capture_output=True,
        check=True,
        input="".join(json.dumps(data) + "\n" for _, data in items),
    )


def measure(items, baseline=False, models=()):
    with tempfile.TemporaryDirectory(prefix="emv-text-") as tmp:
        binary = Path(tmp) / "offline"
        compiler(binary, baseline=baseline)
        rows = parse(items, run(items, binary), "0.4.1" if baseline else "source")
        for model in models:
            merged = list(mixed(items, model))
            rows.extend(
                r
                for r in parse(merged, run(merged, binary), "plus-" + model)
                if r["strategy"] == "predict"
            )
    return rows


def parse(items, response, build):
    values = response.stdout.splitlines()
    assert len(values) == len(items)
    rows = []
    for (base, _), line in zip(items, values):
        for v in json.loads(line):
            assert 0 <= v["launches"] <= 2 and v["lead"] >= 0
            rows.append(
                dict(
                    **base,
                    build=build,
                    strategy=v["mode"],
                    source=v["source"],
                    drafts=v["launches"],
                    lead_ms=round(v["lead"], 3),
                    start_from_tail_ms=round(v["start"], 3),
                )
            )
    return rows


def summarize(rows):
    buckets = collections.defaultdict(list)
    for r in rows:
        buckets[(r["build"], r["strategy"])].append(r)
    for key, g in buckets.items():
        leads = [r["lead_ms"] for r in g]
        print(
            *key,
            "n",
            len(g),
            "drafts",
            sum(r["drafts"] for r in g),
            "compatible",
            sum(r["source"] != "final" for r in g),
            "median lead",
            statistics.median(leads),
            ">=500ms",
            sum(v >= 500 for v in leads),
            "from speech",
            sum(r["start_from_tail_ms"] < 0 for r in g),
        )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--baseline", action="store_true", help="also build the verified 0.4.1 decision code")
    p.add_argument(
        "--hybrid", action="store_true", help="simulate bounded hints from prior local traces"
    )
    p.add_argument("--output", type=Path)
    args = p.parse_args()
    items = list(recordings())
    models = ("zip720", "small720") if args.hybrid else ()
    rows = (measure(items, True) if args.baseline else []) + measure(items, models=models)
    summarize(rows)
    if args.output:
        with args.output.open("x", encoding="utf-8", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(rows[0]), lineterminator="\n")
            w.writeheader()
            w.writerows(rows)


if __name__ == "__main__":
    main()
