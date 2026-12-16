#!/usr/bin/env python3
"""Measure local prefix decoding as a possible hint alongside recorded Doubao.

No API, microphone or action. A 20 ms producer supplies only audio received so
far. The local worker re-decodes prefixes, dropping ticks while busy, and takes
one last pass on simulated key-up. Only the analysis step sees Doubao text.
"""

import argparse
import csv
import json
import os
import queue
import random
import time
from concurrent import futures
from pathlib import Path

import benchmark_views as vb
import cloud_benchmark as c
from local_selector import corpus
from local_trials import lexicons


def clips(root):
    general = list(csv.DictReader((vb.SPEC / "general-audio.csv").open(encoding="utf-8")))
    for i, (code, group, _, buttons, _) in enumerate(corpus()):
        if group != "general" or i % 10 >= 6:
            continue
        data = vb.raw_pcm(root / "general", general[i])
        yield code, lexicons(buttons, i)[0], data
    for item in c.schedule():
        if item["strategy"] != "predict" or item["group"] not in {"planning", "novel"}:
            continue
        clip = dict(item, id=item["request"])
        yield item["id"], [x["name"] for x in item["labels"]], vb.raw_pcm(root / "plan-audio", clip)


def produce(data, pending, stride):
    t = vb.ms()
    worst = 0
    next_due = 640
    for offset in range(0, len(data), 640):
        limit = min(offset + 640, len(data))
        target = t + limit / 32
        time.sleep(max(0, (target - vb.ms()) / 1000))
        arrival = vb.ms()
        worst = max(worst, arrival - target)
        full = limit == len(data)
        if not full and limit / 32 < next_due:
            continue
        next_due += stride
        if not pending.empty():
            try:
                pending.get_nowait()
            except queue.Empty:
                pass
        pending.put((t, arrival, data[:limit], full))
    return worst


def run(args, pool):
    from numpy import float32, frombuffer

    net = vb.network_free_model(args.recognizer, args.model)

    def decode(audio, words):
        pcm = frombuffer(audio, dtype="<i2").astype(float32) / 32768
        if args.recognizer == "qwen":
            return net.generate(
                pcm, language="Chinese", temperature=0, max_tokens=48, verbose=False, hotwords=words
            ).text
        stream = net.create_stream()
        stream.accept_waveform(16000, pcm)
        net.decode_stream(stream)
        return stream.result.text

    decode(bytes(32000), [])
    # Order, labels and crop cadence depend only on the fixed input manifest.
    examples = list(clips(args.samples))
    random.Random(4140).shuffle(examples)
    for code, labels, data in examples:
        channel = queue.Queue(maxsize=1)
        source = pool.submit(produce, data, channel, args.interval)
        timing = []
        while True:
            origin, t, raw, full = channel.get(timeout=10)
            started = vb.ms()
            text = decode(raw, labels)
            end = vb.ms()
            timing.append(
                dict(
                    ms=round(end - origin, 3),
                    audio=len(raw) / 32,
                    observed=round(t - origin, 3),
                    compute=round(end - started, 3),
                    text=text,
                )
            )
            if full:
                break
        yield dict(
            id=code,
            asr=args.recognizer,
            step=args.interval,
            audio=len(data) / 32,
            last=vb.voiced(data),
            drift=round(source.result(), 3),
            frames=json.dumps(timing, ensure_ascii=False, separators=(",", ":")),
        )


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--recognizer", choices=["qwen", "para"], required=True)
    p.add_argument("--model", type=Path, required=True)
    p.add_argument("--samples", type=Path, required=True)
    p.add_argument("--interval", type=int, choices=range(160, 801, 20), default=260, metavar="MS")
    p.add_argument("--output", type=Path, required=True)
    a = p.parse_args()
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    with (
        a.output.open("x", encoding="utf-8", newline="") as f,
        futures.ThreadPoolExecutor(max_workers=1) as pool,
    ):
        writer = None
        for n, row in enumerate(run(a, pool), 1):
            if not writer:
                writer = csv.DictWriter(f, fieldnames=list(row), lineterminator="\n")
                writer.writeheader()
            writer.writerow(row)
            f.flush()
            if n % 8 == 0:
                print(n, "done", flush=True)


if __name__ == "__main__":
    main()
