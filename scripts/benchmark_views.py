#!/usr/bin/env python3
"""Final transcript and local ASR tests using only private AppKit fixtures.

The recognizer sees numeric audio buffers. Neither Swift process receives the
answer, test audio file name, scenario name, user credentials or a real app PID.
"""

import argparse
import collections
import csv
import hashlib
import json
import random
import statistics
import subprocess
import sys
import time
from pathlib import Path

from overlap_report import read

ROOT = Path(__file__).resolve().parents[1]
SPEC = ROOT / "Tests/ViewBench"
CASES = list(csv.DictReader((SPEC / "tasks.tsv").open(encoding="utf-8"), delimiter="\t"))
SCENES = json.loads((SPEC / "scenes.json").read_text(encoding="utf-8"))
AUDIO = list(csv.DictReader((SPEC / "manifest.csv").open(encoding="utf-8")))
SCENES["original"] = {
    "AXButton": ["增加", "减少", "重置", "全部", "今天", "已加星标", "未完成", "已完成"]
}
FIELDS = [
    "id",
    "scene",
    "mode",
    "truth",
    "text",
    "want",
    "action",
    "route",
    "outcome",
    "review",
    "audio_ms",
    "last_ms",
    "release_delay_ms",
    "asr_ms",
    "voiced_final_ms",
    "decision_ms",
    "first_ms",
    "receipt_ms",
    "second_ms",
    "done_ms",
    "drift_ms",
]


def ms():
    return time.monotonic_ns() / 1e6


def emit(proc, msg):
    proc.stdin.write(json.dumps(msg, ensure_ascii=False) + "\n")
    proc.stdin.flush()
    line = proc.stdout.readline()
    if not line:
        raise RuntimeError("Fixture exited without confirming")
    return json.loads(line)


def offset(proc):
    low, high = [], []
    for _ in range(30):
        left = ms()
        observed = emit(proc, {})["start"]
        right = ms()
        low.append(observed - right)
        high.append(observed - left)
    lo, hi = max(low), min(high)
    if hi < lo or hi - lo > 0.5:
        raise ValueError("Failed to bound the difference between the two clocks")
    return (hi + lo) / 2


def host(binary=None):
    return subprocess.Popen(
        [binary if binary is not None else ROOT / ".build/view-bench"],
        text=True,
        encoding="utf-8",
        stdin=subprocess.PIPE,
        stdout=subprocess.PIPE,
        bufsize=1,
    )


def prepare(proc, scene, rng):
    labels = [{"role": role, "name": name} for role, names in SCENES[scene].items() for name in names]
    rng.shuffle(labels)
    if emit(proc, {"labels": labels, "detail": scene in {"tasks", "original"}})["status"] != "ready":
        raise RuntimeError("Fixture not prepared")
    return [b["name"] for b in labels]


def voiced(raw):
    # Same threshold and 10 ms frame size as VoiceTail. For measurement only.
    import numpy as np

    samples = np.frombuffer(raw, dtype="<i2").astype(np.float64)
    end = None
    noise = 55
    for i in range(0, len(samples), 160):
        frame = samples[i : i + 160]
        rms = float(np.sqrt(np.mean(frame**2)))
        if rms > max(165, noise * 2.7):
            end = (i + len(frame)) / 16
        else:
            noise = noise * 0.95 + min(850, rms) * 0.05
    if end is None:
        raise ValueError("No voice")
    return end


def network_free_model(name, folder):
    if not folder.is_dir():
        raise ValueError("Provide the extracted local ASR model")
    if name == "sense":
        from local_models import engine

        return engine("sense", folder)
    if name == "para":
        from sherpa_onnx import OfflineRecognizer

        return OfflineRecognizer.from_paraformer(
            paraformer=str(folder / "model.int8.onnx"), tokens=str(folder / "tokens.txt"), num_threads=3
        )
    import os

    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    from mlx_audio.stt import load

    return load(str(folder.resolve()))


def listen(raw, engine, pace, model, labels=None):
    # A local batch recognizer. The complete utterance becomes available only
    # at release. The optional vocabulary is EVERY fixture control, never the
    # intended button. No user-window labels or recordings are read.
    import numpy as np

    last = voiced(raw)
    clip = len(raw) / 32
    audio = bytearray()
    stream = None if model == "qwen" else engine.create_stream()
    start = ms()
    worst = 0
    for i in range(0, len(raw), 640):
        stop = min(len(raw), i + 640)
        due = start + stop / 32
        if pace:
            time.sleep(max(0, (due - ms()) / 1000))
            worst = max(worst, ms() - due)
        audio.extend(raw[i:stop])
    release = ms()
    pcm = np.frombuffer(audio, dtype="<i2").astype(np.float32) / 32768.0
    if stream is None:
        text = engine.generate(
            pcm, language="Chinese", max_tokens=48, temperature=0, verbose=False, hotwords=labels
        ).text
    else:
        stream.accept_waveform(16000, pcm)
        engine.decode_stream(stream)
        text = stream.result.text
    final = ms()
    base = start + last if pace else None
    return (
        text,
        base,
        {
            "audio_ms": clip,
            "last_ms": last,
            "asr_ms": final - release,
            "release_delay_ms": release - start - clip if pace else "",
            "voiced_final_ms": final - base if pace else "",
            "drift_ms": worst if pace else "",
        },
    )


def grade(want, action):
    if want == "-":
        return "false_press" if action else "no_press"
    if not action:
        return "abstain"
    return "correct" if action == want else "wrong"


def measured(proc, off, text, expected, base, legacy=False):
    rec = emit(proc, {"text": text, "legacy": legacy})
    action = rec.get("action", "")
    if rec.get("next"):
        action += ">" + rec["next"]
    if action and not rec["first"] <= rec["received"] <= rec["completed"]:
        raise ValueError("Invalid timing")
    if rec["status"] == "view" and not rec["review"]:
        raise AssertionError("A view inference bypassed review")
    result = {
        "text": text,
        "action": action,
        "outcome": grade(expected, action),
        "route": rec["status"],
        "review": int(rec["review"]) if action else "",
    }
    if action:
        result["decision_ms"] = rec["first"] - rec["start"]
        result["receipt_ms"] = rec["received"] - rec["first"]
        if base is not None:
            result["first_ms"] = rec["first"] - off - base
            result["done_ms"] = rec["completed"] - off - base
            if "second" in rec:
                result["second_ms"] = rec["second"] - off - base
    return result


def manifest():
    for entry in AUDIO:
        case = CASES[int(entry["task"]) - 1]
        if entry["scene"] != case["scene"]:
            raise ValueError("Unexpected scene")
        yield entry, case


def raw_pcm(folder, entry):
    raw = (folder / (entry["id"] + ".pcm")).read_bytes()
    if len(raw) != int(entry["bytes"]) or hashlib.sha256(raw).hexdigest() != entry["sha256"]:
        raise ValueError("Incorrect test recording")
    return raw


def tests(args, proc, off):
    rng = random.Random(20161217)
    if args.mode == "text":
        for i, data in enumerate(CASES, 1):
            for n in range(4):
                for old in [True, False]:
                    # Both selectors face the identical shuffled control order.
                    shuffle = random.Random(4139 * i + n)
                    prepare(proc, data["scene"], shuffle)
                    r = measured(proc, off, data["request"], data["want"], None, old)
                    yield {
                        "id": f"{i}.{n}",
                        "truth": data["request"],
                        "scene": data["scene"],
                        "want": data["want"],
                        "mode": "literal" if old else "view",
                        **r,
                    }
        return
    if args.mode == "archive":
        for row in read():
            if row["mode"] != "release" or not row["text"] or row["status"] == "interrupted":
                continue
            prepare(proc, "original", rng)
            expected = row["expected"].removeprefix("点击 ")
            if row["kind"] == "two":
                expected = expected.split(" → ")[0] + ">查看详情"
            if row["status"] == "veto":
                expected = "-"
            r = measured(proc, off, row["text"], expected, None)
            yield {
                "id": row["batch"] + "." + row["i"],
                "truth": row["command"],
                "scene": "original",
                "mode": "archived",
                "want": expected,
                **r,
            }
        return
    begin = ms()
    recognizer = network_free_model(args.recognizer, args.model)
    print("Cold load (ms)", round(ms() - begin, 2), flush=True)
    entries = list(manifest())
    rng.shuffle(entries)
    for entry, case in entries:
        data = raw_pcm(args.samples, entry)
        labels = prepare(proc, case["scene"], rng)
        text, base, timing = listen(
            data, recognizer, args.mode == "audio", args.recognizer, labels if args.labels else None
        )
        result = measured(proc, off, text, case["want"], base)
        yield {
            "id": entry["id"],
            "scene": case["scene"],
            "truth": case["request"],
            "want": case["want"],
            "mode": args.mode,
            **timing,
            **result,
        }


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("mode", choices=["text", "archive", "audio", "fast"])
    ap.add_argument("--samples", type=Path)
    ap.add_argument("--model", type=Path)
    ap.add_argument(
        "--labels", action="store_true", help="include all fixture labels as local vocabulary for Qwen"
    )
    ap.add_argument("--recognizer", choices=["sense", "para", "qwen"], default="sense")
    ap.add_argument("--output", type=Path, required=True)
    args = ap.parse_args()
    if args.labels and (args.recognizer != "qwen" or args.mode not in ("fast", "audio")):
        ap.error("--labels requires local Qwen ASR")
    if args.mode in ["fast", "audio"] and not (args.samples and args.model):
        ap.error("audio modes need --samples and --model")
    with args.output.open("x", encoding="utf-8", newline="") as f:
        proc = host()
        try:
            sync = offset(proc)
            w = csv.DictWriter(f, fieldnames=FIELDS, lineterminator="\n")
            w.writeheader()
            counts = collections.Counter()
            lat = []
            for i, r in enumerate(tests(args, proc, sync), 1):
                counts[(r["mode"], r["outcome"])] += 1
                if r["outcome"] == "correct" and "first_ms" in r:
                    lat.append(r["first_ms"])
                w.writerow({k: round(v, 4) if isinstance(v, float) else v for k, v in r.items()})
                f.flush()
                if i % 32 == 0:
                    if abs(offset(proc) - sync) > 0.4:
                        raise ValueError("Clock changed")
                    print(i, flush=True)
            print("Outcomes", counts, "clock offset", round(sync, 6), flush=True)
            if lat:
                print("Correct P50 (ms)", round(statistics.median(lat), 3), flush=True)
        finally:
            proc.stdin.close()
            proc.wait(timeout=5)
        if proc.returncode:
            sys.exit(proc.returncode)


if __name__ == "__main__":
    main()
