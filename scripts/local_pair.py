#!/usr/bin/env python3
"""Local ASR and isolated AppKit pair. Local placeholder planner by default.

The optional paid path is restricted to 16 requests on the locked eight clips.
It takes a separate interactive provider configuration. Never uses desktop data,
stored credentials, the microphone or system clicks.
"""

import argparse
import concurrent.futures
import csv
import getpass
import hashlib
import json
import os
import random
import subprocess
import sys
import time
from pathlib import Path

import benchmark_views as vb
from cloud_benchmark import EXTRA, SCENES

ms = vb.ms


def load(model):
    return vb.network_free_model("qwen", model)


def decode(net, wave, labels):
    import numpy as np

    pcm = np.frombuffer(wave, dtype="<i2").astype(np.float32) / 32768
    return net.generate(
        pcm, language="Chinese", max_tokens=36, temperature=0, verbose=False, hotwords=labels
    ).text


def control(p, **kw):
    r = vb.emit(p, kw)
    if r["status"] == "failed":
        raise ValueError("bad command")
    return r


def planclock(p):
    obs = []
    for _ in range(32):
        t = ms()
        v = control(p)
        t1 = ms()
        obs.append((v["at"] - t1, v["at"] - t))
    lo, hi = max(x for x, y in obs), min(y for x, y in obs)
    assert 0 <= hi - lo < 0.5
    return (lo + hi) / 2


def trial(p, h, po, ho, worker, net, data, labels, mode, fast, initial, period, raw):
    clip = len(raw) / 32
    last = vb.voiced(raw)
    context = [dict(name=n, role="AXButton") for n in labels]
    if control(h, labels=context, detail=False)["status"] != "ready":
        raise RuntimeError("no test surface")
    info = control(p, labels=labels, mode=mode)
    assert info["status"] == "begin"
    begin = ms()
    upcoming = initial
    pieces = []
    worst = 0
    job = None
    incoming = bytearray()

    def offer(job):
        part = job.result()
        if not part or (pieces and part == pieces[-1][1]):
            return
        when = ms()
        v = control(p, partial=part)
        pieces.append([round(when - begin, 2), part, v["launches"]])

    for i in range(0, len(raw), 640):
        stop = min(len(raw), i + 640)
        due = begin + stop / 32
        if not fast:
            time.sleep(max(0, (due - ms()) / 1000))
            worst = max(worst, ms() - due)
        incoming.extend(raw[i:stop])
        if mode == "predict":
            if job and job.done():
                offer(job)
                job = None
            if stop / 32 >= upcoming and not job:
                job = worker.submit(decode, net, bytes(incoming), labels)
                if fast:
                    offer(job)
                    job = None
                upcoming += period
    t0 = ms()
    if job and job.done():
        offer(job)
    final = worker.submit(decode, net, bytes(incoming), labels).result()
    delivered = ms()
    r = control(p, final=final)
    done = ms()
    result = {}
    if r["status"] == "ready":
        assert r["selected"] in labels
        act = control(h, text="点击" + r["selected"])
        assert act["action"] == r["selected"] and act["status"] == "literal"
        result = dict(
            voiced_send=act["first"] - ho - begin - last,
            voiced_received=act["received"] - ho - begin - last,
            voiced_done=act["completed"] - ho - begin - last,
        )
    text = r.get("selected", "")
    first = r.get("first", None)
    plan = r.get("start", None)
    pe = r.get("end", None)
    return dict(
        mode=mode,
        text=final,
        partials=json.dumps(pieces, ensure_ascii=False),
        order="/".join(labels),
        audio=clip,
        voice=last,
        duration=ms() - begin,
        drift=worst,
        decode=delivered - t0,
        voiced_final=delivered - begin - last,
        planner_wait=done - delivered,
        count=r["spent"] - info["spent"],
        spent=r["spent"],
        launches=r.get("launches", 0),
        source=r.get("source", ""),
        status=r["status"],
        action=text,
        lead=delivered + po - plan if plan else "",
        model_ms=pe - plan if pe and plan else "",
        ttft=first - plan if first and plan else "",
        voiced_send=result.get("voiced_send", ""),
        voiced_received=result.get("voiced_received", ""),
        voiced_done=result.get("voiced_done", ""),
        correct=int(text == data["want"]),
        sha256=hashlib.sha256(raw).hexdigest(),
    )


def main():
    a = argparse.ArgumentParser(description=__doc__)
    a.add_argument("output")
    a.add_argument("--cloud", action="store_true")
    a.add_argument("--fast", action="store_true")
    a.add_argument("--initial", type=int, default=640)
    a.add_argument("--period", type=int, default=240)
    a.add_argument("--model", type=Path, required=True)
    a.add_argument("--samples", type=Path, required=True)
    args = a.parse_args()
    if args.cloud and (args.fast or not sys.stdin.isatty()):
        a.error("live planner requires interactive terminal and wall-clock playback")
    if min(args.initial, args.period) < 120 or not args.model.is_dir():
        a.error("local model and valid ASR cadence required")
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    cases = [j for j in EXTRA if j["group"] == "planning"]
    if len(cases) != 8:
        raise ValueError("expected exactly eight clips")
    clips = [vb.raw_pcm(args.samples, dict(item, id=item["request"])) for item in cases]
    with open(args.output, "x") as out, concurrent.futures.ThreadPoolExecutor(max_workers=1) as w:
        net = w.submit(load, args.model).result()
        w.submit(decode, net, bytes(32000), []).result()
        planner = subprocess.Popen(
            [vb.ROOT / ".build/pair-plan", *(["--cloud"] if args.cloud else [])],
            stdin=subprocess.PIPE,
            stdout=subprocess.PIPE,
            stderr=subprocess.DEVNULL,
            text=True,
        )
        host = vb.host()
        try:
            if args.cloud:
                base = input("Bailian compatible-mode v1 endpoint for up to 16 requests > ").strip()
                key = getpass.getpass("API key > ")
                status = control(planner, base=base, key=key, limit=16)
                del base, key
            else:
                status = control(planner, limit=16, mock=True)
            assert status["status"] == "ready"
            po = planclock(planner)
            ho = vb.offset(host)
            rng = random.Random(441)
            writer = None
            spent = 0
            for index, row in enumerate(cases, 1):
                if args.cloud and 16 - spent < 2:
                    break
                labels = list(SCENES[row["scene"]]["AXButton"])
                rng.shuffle(labels)
                for mode in ["predict", "serial"] if index % 2 else ["serial", "predict"]:
                    if args.fast and mode == "serial":
                        continue
                    result = trial(
                        planner,
                        host,
                        po,
                        ho,
                        w,
                        net,
                        row,
                        labels,
                        mode,
                        args.fast,
                        args.initial,
                        args.period,
                        clips[index - 1],
                    )
                    spent = result["spent"]
                    if not args.cloud:
                        # Placeholder completions allow testing the protocol,
                        # never a success score or a paid-model response time.
                        result["status"] = "simulation"
                        for field in (
                            "correct",
                            "action",
                            "model_ms",
                            "ttft",
                            "lead",
                            "planner_wait",
                            "voiced_received",
                            "voiced_done",
                            "voiced_send",
                        ):
                            result[field] = ""
                        if args.fast:
                            for field in ("voiced_final", "duration", "drift"):
                                result[field] = ""
                    result = dict(
                        id=index, **{k: row[k] for k in ["scene", "request", "want"]}, **result
                    )
                    if writer is None:
                        writer = csv.DictWriter(out, fieldnames=list(result), lineterminator="\n")
                        writer.writeheader()
                    writer.writerow(
                        {k: round(v, 4) if isinstance(v, float) else v for k, v in result.items()}
                    )
                    out.flush()
                    print(
                        index,
                        mode,
                        result["status"],
                        result["count"],
                        result["source"],
                        result["text"],
                        result["correct"] if args.cloud else "-",
                        round(result["voiced_send"]) if result["voiced_send"] != "" else "-",
                        flush=True,
                    )
                assert abs(po - planclock(planner)) < 0.5 and abs(ho - vb.offset(host)) < 0.5
            assert spent <= 16
        finally:
            for p in host, planner:
                p.stdin.close()
                p.wait(timeout=6)


if __name__ == "__main__":
    main()
