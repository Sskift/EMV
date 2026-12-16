#!/usr/bin/env python3
"""Replay locked synthetic clips through the Swift trial, offline by default.
No microphone, saved credentials or system interaction. Live trials are opt-in.
"""

import argparse
import base64
import csv
import getpass
import hashlib
import json
import random
import subprocess
import sys
from pathlib import Path

import benchmark_views as vb

SPECS = vb.SPEC
EXTRA = list(csv.DictReader((SPECS / "extra.csv").open(encoding="utf-8")))
SCENES = {**vb.SCENES, **json.loads((SPECS / "extra-scenes.json").read_text(encoding="utf-8"))}
CAP = 100
LIMIT = 272 * 32000
FIELDS = [
    "id",
    "group",
    "scene",
    "strategy",
    "views",
    "order",
    "sha",
    "request",
    "want",
    "text",
    "source",
    "status",
    "action",
    "outcome",
    "calls",
    "launches",
    "skipped",
    "audio",
    "last",
    "end",
    "drift",
    "ready",
    "final",
    "modelStart",
    "modelFirst",
    "modelEnd",
    "send",
    "received",
    "second",
    "done",
    "partials",
    "voiced_final",
    "voiced_send",
    "voiced_received",
    "voiced_done",
    "model_ms",
    "ttft",
    "residual",
    "lead",
]


def labels(row, rng):
    items = [
        {"name": name, "role": role} for role, names in SCENES[row["scene"]].items() for name in names
    ]
    rng.shuffle(items)
    return items


def schedule():
    # Always pair a given input with exactly the same shuffled controls.
    # Both orders occur, and the second pass cannot reuse phrases or actions.
    rng = random.Random(441)
    for i, row in enumerate(EXTRA, 1):
        controls = labels(row, rng)
        for mode in ["predict", "serial"] if i % 2 else ["serial", "predict"]:
            yield dict(row, id=f"N{i:02}", labels=controls, strategy=mode, views=mode != "serial")
    entries = list(vb.manifest())
    rng.shuffle(entries)
    for item, row in entries:
        n = int(item["task"])
        voice = item["voice"]
        if voice != "Tingting" or n not in [*range(1, 29), 29, 30, 35, 37, 39, 41, 43, 45, 53, 55]:
            continue
        controls = labels(row, rng)
        order = ["predict"]
        if n in [1, 5, 7, 9, 14, 16, 19, 20, 22, 25]:
            if n % 2:
                order.append("serial")
            else:
                order.insert(0, "serial")
        for mode in order:
            yield dict(
                row,
                id=item["id"],
                sha256=item["sha256"],
                bytes=item["bytes"],
                group="views" if n <= 28 else "negative",
                labels=controls,
                strategy=mode,
                views=mode != "serial",
            )


def prepare(samples, extra, smoke):
    tasks = list(schedule())
    if smoke:
        tasks = [r for r in tasks if r["id"] in {"Ti01", "Ti19", "Ti30", "Ti53", "N01"}]
    tests = []
    for row in tasks:
        if row["id"].startswith("N"):
            path = extra / (row["request"] + ".pcm")
        else:
            path = samples / (row["id"] + ".pcm")
        audio = path.read_bytes()
        digest = hashlib.sha256(audio).hexdigest()
        if digest != row["sha256"] or len(audio) != int(row["bytes"]):
            raise ValueError("Incorrect audio")
        request = {
            "sha": digest,
            "labels": row["labels"],
            "strategy": row["strategy"],
            "views": row["views"],
            "audio": base64.b64encode(audio).decode("ascii"),
            "detail": row["scene"] == "tasks",
        }
        if smoke:
            request["mock"] = [row["request"][:i] for i in range(2, len(row["request"]), 2)] + [
                row["request"] + "。"
            ]
        tests.append(request)
    raw = sum(int(row["bytes"]) + 5120 for row in tasks)
    if raw > LIMIT:
        raise ValueError("Unexpected playback length")
    return tasks, {"limit": CAP, "maxBytes": raw, "tests": tests}


def summarize(row, payload, smoke=False):
    if row["sha256"] != payload["sha"]:
        raise ValueError("Mismatched receipt")
    outcome = vb.grade(row["want"], payload.get("action", ""))
    result = {k: row[k] for k in ("id", "group", "scene", "strategy", "views", "request", "want")}
    result.update(
        order="/".join(entry["name"] for entry in row["labels"]),
        audio=int(row["bytes"]) / 32,
        outcome=outcome,
    )
    result.update(payload)
    result["partials"] = json.dumps(payload["partials"], ensure_ascii=False, separators=(",", ":"))
    if not smoke:
        for key in ("final", "send", "received", "done"):
            if key in result:
                result["voiced_" + key] = result[key] - result["last"]
        if "modelEnd" in result:
            result["model_ms"] = result["modelEnd"] - result["modelStart"]
            result["residual"] = max(0, result["modelEnd"] - result["final"])
            result["lead"] = result["final"] - result["modelStart"]
        if "modelFirst" in result:
            result["ttft"] = result["modelFirst"] - result["modelStart"]
        if "send" in result and not (
            result["last"] <= result["final"] <= result["send"] <= result["received"] <= result["done"]
        ):
            raise ValueError("Invalid timing")
    return {k: round(v, 4) if isinstance(v, float) else v for k, v in result.items()}


def run(output, program, rows, plan, live=False):
    flag = "--cloud" if live else "--smoke"
    count = 0
    with output.open("x", encoding="utf-8", newline="") as out:
        writer = csv.DictWriter(out, fieldnames=FIELDS, lineterminator="\n")
        writer.writeheader()
        with subprocess.Popen(
            [program, flag], stdin=subprocess.PIPE, stdout=subprocess.PIPE, stderr=subprocess.DEVNULL
        ) as app:
            app.stdin.write(json.dumps(plan, ensure_ascii=False).encode() + b"\n")
            app.stdin.close()
            plan.clear()
            for n, entry in enumerate(rows, 1):
                line = app.stdout.readline()
                if not line:
                    raise RuntimeError(f"Trial ended before row {n} (code {app.wait()})")
                result = summarize(entry, json.loads(line), not live)
                count += result["calls"]
                if count > CAP:
                    raise ValueError("Request limit exceeded")
                writer.writerow(result)
                out.flush()
                timing = round(result.get("voiced_send", 0)) if live else "-"
                print(
                    n,
                    entry["id"],
                    entry["strategy"],
                    result["status"],
                    result["source"],
                    result["outcome"],
                    timing,
                    count,
                    flush=True,
                )
            if app.wait(timeout=8) != 0:
                raise RuntimeError("Trial failed")
    return count


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--samples", type=Path, required=True)
    p.add_argument("--extra", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument(
        "--cloud", action="store_true", help="explicitly enable paid requests for the locked fixtures"
    )
    args = p.parse_args()
    rows, plan = prepare(args.samples, args.extra, not args.cloud)
    if args.cloud:
        if not sys.stdin.isatty():
            p.error("Use an interactive terminal")
        print(f"At most {plan['maxBytes'] / 32000:.3f} s of Doubao ASR and {CAP} DeepSeek requests.")
        plan["base"] = getpass.getpass("Bailian Beijing HTTPS base URL: ").strip()
        plan["key"] = getpass.getpass("Bailian API key: ").strip()
        print("Enter the speech key in the temporary secure field. No credentials are stored.")
    run(args.output, vb.ROOT / ".build/cloud-trial", rows, plan, args.cloud)


if __name__ == "__main__":
    main()
