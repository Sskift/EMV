#!/usr/bin/env python3
"""Offline research only. Compare a prefetched local selector on paced synthetic PCM.
This never controls a user window. A receipt is always from the isolated test process.
"""

import argparse
import collections
import concurrent.futures
import copy
import csv
import hashlib
import json
import os
import random
import statistics
import time
from pathlib import Path

import benchmark_views as vb
import cloud_benchmark as cloud
from local_selector import Selector, corpus


def playback(raw):
    start = vb.ms()
    worst = 0
    data = bytearray()
    for pos in range(0, len(raw), 640):
        end = min(pos + 640, len(raw))
        due = start + end / 32
        time.sleep(max(0, (due - vb.ms()) / 1000))
        worst = max(worst, vb.ms() - due)
        data.extend(raw[pos:end])
    return bytes(data), start, vb.ms(), worst


def cuts(text):
    return not text or any(
        w in text
        for w in (
            "不",
            "别",
            "没",
            "撤销",
            "说错",
            "算了",
            "等一下",
            "先停",
            "要是",
            "如果",
            "除非",
            "比较",
            "还是",
            "同时",
            "并且",
            "然后",
            "接着",
            "再",
            "两个",
            "哪个",
            "哪家",
            "什么时候",
            "更好",
            "删除",
            "发送",
            "共享",
            "发布",
            "提交",
            "购买",
            "转账",
            "支付",
            "修改密码",
            "授权",
            "允许",
            "同意",
            "验证码",
            "敏感",
            "机密",
            "密码",
            "口令",
            "密钥",
            "转发",
            "输入",
        )
    )


def lexicons(options, index):
    labels = []
    for n in range(3):
        choices = list(options)
        random.Random(330799 + 7819 * n + index).shuffle(choices)
        labels.append(choices)
    return labels


def choose(nets, labels, text):
    guesses = []
    scores = []
    elapsed = []
    start = vb.ms()
    for net, order in zip(nets, labels):
        ans, confidence, _, _ = net.choose(text)
        elapsed.append(vb.ms() - start)
        a = ord(ans) - 65 if len(ans) == 1 else -1
        guesses.append(order[a] if 0 <= a < len(order) else "")
        scores.append(round(confidence, 6))
    veto = cuts(text)
    if veto:
        reason = "guard"
    elif len(set(guesses)) != 1:
        reason = "disagreement"
    elif not guesses[0]:
        reason = "abstain"
    elif min(scores) < 0.9:
        reason = "weak"
    else:
        reason = "candidate"
    return (guesses[0] if reason == "candidate" else ""), {
        "guesses": "/".join(guesses),
        "scores": json.dumps(scores),
        "reason": reason,
        "select1_ms": round(elapsed[0], 4),
        "select_ms": round(elapsed[-1], 4),
    }


def inputs(samples, extra):
    mapping = list(csv.DictReader((vb.SPEC / "general-audio.csv").open(encoding="utf-8"))) + cloud.EXTRA
    qs = list(corpus())
    if len(mapping) != len(qs):
        raise ValueError("audio manifest and requests differ")
    for j, ((code, group, text, options, want), item) in enumerate(zip(qs, mapping)):
        path = extra / (text + ".pcm") if code[0] == "N" else samples / (code + ".pcm")
        data = path.read_bytes()
        if hashlib.sha256(data).hexdigest() != item["sha256"] or len(data) != int(item["bytes"]):
            raise ValueError("unexpected audio file")
        if code[0] == "G" and item["id"] != code:
            raise ValueError("case ordering changed")
        yield code, group, text, want, data, lexicons(options, j)


def grade_action(proc, sync, labels, spoken, guess, want, reference):
    command = labels[0].index(guess) + 1 if guess else 0
    receipt = vb.emit(proc, {"text": spoken, "suggestion": command})
    if guess == "" and receipt.get("action"):
        raise ValueError("activated on abstention")
    if "action" in receipt:
        if receipt["action"] != guess or not receipt["review"]:
            raise ValueError("unexpected activation")
        if (
            not reference
            <= receipt["first"] - sync
            <= receipt["received"] - sync
            <= receipt["completed"] - sync
        ):
            raise ValueError("clock or receipt error")
    result = {"action": receipt.get("action", ""), "outcome": vb.grade(want, receipt.get("action", ""))}
    for name, key in [("first_ms", "first"), ("received_ms", "received"), ("done_ms", "completed")]:
        result[name] = receipt[key] - sync - reference if key in receipt else ""
    return result


def trials(a, proc, sync, pool):
    import numpy as np

    start = vb.ms()
    engine = vb.network_free_model("qwen", a.speech)
    nets = [Selector(a.selector, True)]
    nets.extend(copy.copy(nets[0]) for _ in range(2))
    print("Loaded both models", round(vb.ms() - start, 2), flush=True)

    def decode(data, words):
        pcm = np.frombuffer(data, dtype="<i2").astype(np.float32) / 32768
        return engine.generate(
            pcm, language="Chinese", max_tokens=48, temperature=0, verbose=False, hotwords=words
        ).text

    decode(bytes(32000), [])
    items = list(inputs(a.samples, a.extra))
    random.Random(366).shuffle(items)
    for code, group, truth, want, data, labels in items:
        tail = vb.voiced(data)
        info = vb.emit(
            proc, {"labels": [{"name": x, "role": "AXButton"} for x in labels[0]], "detail": False}
        )
        if info["status"] != "ready":
            raise ValueError("unexpected target")
        # The independent real-time producer cannot wait for any model.
        # The selector is never given audio names, expected actions, transcripts
        # or the utterance length during prefix prefill.
        sender = pool.submit(playback, data)
        t = vb.ms()
        for net, order in zip(nets, labels):
            net.prepare(order)
        ready = vb.ms()
        audio, start, end, drift = sender.result()
        text = decode(audio, labels[0])
        final = vb.ms()
        guess, record = choose(nets, labels, text)
        reference = start + tail
        outcome = grade_action(proc, sync, labels, text, guess, want, reference)
        yield dict(
            id=code,
            group=group,
            request=truth,
            want=want,
            text=text,
            orders=json.dumps(labels, ensure_ascii=False, separators=(",", ":")),
            audio_ms=len(audio) / 32,
            last_ms=tail,
            drift_ms=drift,
            release_ms=end - reference,
            prefill_ms=ready - t,
            prefill_residual_ms=max(0, ready - end),
            voiced_final=final - reference,
            **record,
            **outcome,
        )


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    for name in ("samples", "extra", "speech", "selector", "output"):
        ap.add_argument("--" + name, required=True, type=Path)
    a = ap.parse_args()
    os.environ.update(HF_HUB_OFFLINE="1", TRANSFORMERS_OFFLINE="1")
    with (
        a.output.open("x", encoding="utf-8", newline="") as f,
        concurrent.futures.ThreadPoolExecutor(max_workers=1) as pool,
    ):
        proc = vb.host()
        try:
            writer = None
            sync = vb.offset(proc)
            rows = []
            for n, r in enumerate(trials(a, proc, sync, pool), 1):
                if not writer:
                    writer = csv.DictWriter(f, fieldnames=list(r), lineterminator="\n")
                    writer.writeheader()
                writer.writerow({k: round(x, 4) if isinstance(x, float) else x for k, x in r.items()})
                f.flush()
                rows.append(r)
                if n % 8 == 0:
                    print(n, collections.Counter(q["outcome"] for q in rows), flush=True)
                    if abs(vb.offset(proc) - sync) > 0.5:
                        raise ValueError("clock changed")
            valid = [x["first_ms"] for x in rows if x["outcome"] == "correct"]
            print("P50 to send (ms)", statistics.median(valid) if valid else "-")
        finally:
            proc.stdin.close()
            proc.wait(timeout=6)


if __name__ == "__main__":
    main()
