#!/usr/bin/env python3
"""Live Doubao + offline selector qualification on a separate set of scenes.
The default is a no-network protocol check that requires no model. --speech
uses only the speech service. No DeepSeek provider credentials are accepted.
"""

import argparse
import base64
import collections
import copy
import csv
import hashlib
import json
import os
import random
import subprocess
from pathlib import Path

import benchmark_views as vb
from local_selector import Selector, corpus
from local_trials import choose, grade_action, lexicons


def plan(samples, smoke=False):
    manifest = list(csv.DictReader((vb.SPEC / "general-audio.csv").open(encoding="utf-8")))
    tasks = []
    size = 0
    for i, (code, group, text, labels, expected) in enumerate(corpus()):
        if group != "general" or i % 10 >= 6:
            continue
        item = manifest[i]
        if item["id"] != code:
            raise ValueError("wrong case id")
        if smoke and len(tasks) == 2:
            break
        audio = vb.raw_pcm(samples, item)
        size += len(audio) + 5120
        trial = {
            "sha": hashlib.sha256(audio).hexdigest(),
            "audio": base64.b64encode(audio).decode(),
            "labels": [{"name": "甲", "role": "AXButton"}, {"name": "乙", "role": "AXButton"}],
            "detail": False,
            "strategy": "serial",
            "views": False,
        }
        if smoke:
            trial["mock"] = ["语音", "语音检查"]
        tasks.append(((code, text, lexicons(labels, i), expected, len(audio) / 32), trial))
    if size > 86 * 32000:
        raise ValueError("unexpected audio")
    random.Random(4108).shuffle(tasks)
    return [i for i, _ in tasks], {"limit": 0, "maxBytes": size, "tests": [v for _, v in tasks]}


def receive(p):
    line = p.stdout.readline()
    if not line:
        raise RuntimeError("Speech process did not reply")
    return json.loads(line)


def trials(program, output, tasks, inputs, path=None):
    live = path is not None
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    nets = []
    if live:
        nets = [Selector(path, True)]
        nets.extend(copy.copy(nets[0]) for _ in range(2))
    counts = collections.Counter()
    flag = "--asr-only" if live else "--asr-smoke"
    with (
        output.open("x", encoding="utf-8", newline="") as f,
        subprocess.Popen(
            [program, flag],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
            encoding="utf-8",
        ) as asr,
    ):
        host = vb.host()
        try:
            writer = None
            asr.stdin.write(json.dumps(inputs, ensure_ascii=False) + "\n")
            asr.stdin.flush()
            if receive(asr).get("event") != "ready":
                raise RuntimeError("did not enter speech-only mode")
            sync = vb.offset(host)
            so = vb.offset(asr)
            for n, (code, text, labels, expected, audio) in enumerate(tasks, 1):
                if n % 6 == 0 and (abs(vb.offset(host) - sync) > 0.5 or abs(vb.offset(asr) - so) > 0.5):
                    raise ValueError("clock drift")
                if (
                    vb.emit(host, {"labels": [{"role": "AXButton", "name": v} for v in labels[0]]})[
                        "status"
                    ]
                    != "ready"
                ):
                    raise ValueError("missing controls")
                asr.stdin.write("go\n")
                asr.stdin.flush()
                if receive(asr).get("event") != "playing":
                    raise ValueError("no start")
                begin = vb.ms()
                for net, order in zip(nets, labels):
                    net.prepare(order)
                prepared = vb.ms()
                event = receive(asr)
                arrived = vb.ms()
                if event.get("event") != "transcript":
                    raise ValueError("no transcript")
                spoken = event["text"]
                origin = event["origin"] - so
                guess, details = choose(nets, labels, spoken) if live else ("", {})
                result = grade_action(host, sync, labels, spoken, guess, expected, origin)
                receipt = receive(asr)
                if (
                    receipt.get("status") != "asr_only"
                    or receipt["calls"]
                    or receipt["launches"]
                    or receipt["sha"] != inputs["tests"][n - 1]["sha"]
                    or receipt["text"] != spoken
                    or receipt["final"] != event["at"]
                ):
                    raise ValueError("invalid recognition packet")
                tail = receipt["last"]
                for key in ("first_ms", "received_ms", "done_ms"):
                    if result[key] != "":
                        result[key] -= tail
                row = {
                    "id": code,
                    "request": text,
                    "text": spoken,
                    "want": expected,
                    "orders": json.dumps(labels, ensure_ascii=False, separators=(",", ":")),
                    "audio_ms": audio,
                    "last_ms": tail,
                    "handoff_ms": arrived - origin - event["at"],
                    "asr_ready_ms": receipt.get("ready", ""),
                    "voiced_final": event["at"] - tail if live else "",
                    "drift_ms": receipt.get("drift", ""),
                    "prefill_ms": prepared - begin,
                    "prefill_residual_ms": max(0, prepared - origin - event["at"]),
                    "partials": json.dumps(
                        receipt["partials"], ensure_ascii=False, separators=(",", ":")
                    ),
                    "sha": receipt["sha"],
                    **details,
                    **result,
                }
                if not writer:
                    writer = csv.DictWriter(f, fieldnames=list(row), lineterminator="\n")
                    writer.writeheader()
                writer.writerow({k: round(v, 4) if isinstance(v, float) else v for k, v in row.items()})
                f.flush()
                counts[row["outcome"]] += 1
                print(n, code, counts, flush=True)
        finally:
            host.stdin.close()
            host.wait(timeout=5)
            asr.stdin.close()
            if asr.wait(timeout=5) != 0:
                raise RuntimeError("trial failed")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--samples", type=Path, required=True)
    p.add_argument("--output", type=Path, required=True)
    p.add_argument(
        "--speech", action="store_true", help="Enable paid ASR (less than 86 seconds), no hosted planner"
    )
    p.add_argument("--selector", type=Path)
    args = p.parse_args()
    if args.speech != (args.selector is not None):
        p.error("specify --speech together with the local --selector path")
    tasks, data = plan(args.samples, not args.speech)
    trials(vb.ROOT / ".build/cloud-trial", args.output, tasks, data, args.selector)


if __name__ == "__main__":
    main()
