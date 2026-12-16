#!/usr/bin/env python3
"""Offline timing and outcome audit for the installed macOS builds, in milliseconds."""

import collections
import csv
import math
import re
import statistics
from pathlib import Path

DATA = Path(__file__).resolve().parents[1] / "docs" / "data"
# Each group is a view of the same evidence. Never sum across overlapping views.
GROUPS = {
    "predict": ("按键 · 语义单步", ("11", "13", "16"), "semantic", None),
    "fresh": ("其中首次说法", ("11", "13", "16"), "semantic", "first"),
    "repeat": ("其中同场复述", ("11",), "semantic", "repeat"),
    "serial": ("按键 · 等定稿后推理", ("12", "18"), "semantic", None),
    "auto": ("连续 · 语义单步", ("14",), "semantic", None),
    "two": ("按键 · 两步浏览", ("09", "17", "19"), "two", None),
    "two_plain": ("其中开头未加静音", ("09", "17"), "two", None),
    "two_lead": ("其中开头加 160 ms 静音", ("19",), "two", None),
    "two_serial": ("按键 · 串行两步", ("10",), "two", None),
    "direct": ("按键 · 直接点名", ("15",), "direct", None),
    "base6": ("六句首轮 · 预测", ("11",), "semantic", "first"),
    "base6_serial": ("六句首轮 · 串行", ("12",), "semantic", None),
    "alternate": ("八条变化说法 · 预测", ("13",), "semantic", None),
    "alternate_serial": ("八条变化说法 · 串行", ("18",), "semantic", None),
    "long": ("另八条说法 · 预测", ("16",), "semantic", None),
    "exact": ("0.4.0 · 只等价匹配", ("03",), "semantic", None),
    "early": ("0.4.0 · 按键预测", ("01", "05", "07"), "semantic", None),
    "early_serial": ("0.4.0 · 串行", ("02", "06"), "semantic", None),
    "early_auto": ("0.4.0 · 连续模式", ("04",), "semantic", None),
    "early_direct": ("0.4.0 · 点名", ("08",), "direct", None),
}


def check(condition, row, note):
    if not condition:
        raise ValueError(f"{row['batch']}.{row['i']} {note}")


def read(path=DATA / "overlap.csv"):
    with path.open(encoding="utf-8") as f:
        rows = list(csv.DictReader(f))
    if not rows:
        raise ValueError("empty trial log")
    used = set()
    for r in rows:
        if None in r or None in r.values():
            raise ValueError("malformed CSV")
        for k in r:
            if k.endswith("_ms") and r[k] != "":
                r[k] = float(r[k])
                check(math.isfinite(r[k]), r, k)
        token = (r["batch"], r["i"])
        check(token not in used, r, "duplicate")
        used.add(token)
        check(re.fullmatch(r"[a-f0-9]{64}", r["pcm_sha256"]), r, "missing input identity")
        if r["drafts"]:
            check(0 <= int(r["drafts"]) <= 2, r, "unbounded speculation")
        if r["status"] in ["interrupted", "rejected", "veto"]:
            check(
                all(
                    r.get(k, "") == ""
                    for k in (
                        "tail_to_send_ms",
                        "voiced_to_send_ms",
                        "start_to_send_ms",
                        "send_to_receive_ms",
                        "first_to_second_ms",
                        "voiced_to_applied_ms",
                    )
                ),
                r,
                "invalid dispatch",
            )
            check(r["route"] in ("", "rejected", "veto"), r, "unexpected receipt")
            if r["status"] == "veto":
                check(r["action"] == r["expected"] == "停止" and r["route"] == "veto", r, "veto")
            continue
        check(r["route"] == "AXPress", r, "missing AX receipt")
        for k in (
            "tail_to_send_ms",
            "voiced_to_send_ms",
            "start_to_send_ms",
            "send_to_receive_ms",
            "tail_to_receive_ms",
            "tail_to_draw_ms",
            "final_to_send_ms",
            "audio_ms",
            "asr_ms",
        ):
            check(type(r[k]) is float, r, "missing " + k)
        check(r["audio_ms"] > 0 and r["start_to_send_ms"] >= 0, r, "invalid duration")
        check((r["action"] == r["expected"]) == (r["status"] == "hit"), r, "wrong outcome")
        check(r["status"] in ("hit", "premature", "miss"), r, "unknown status")
        check(r["send_to_receive_ms"] >= 0 and r["final_to_send_ms"] >= 0, r, "clock order")
        check((r["status"] == "premature") == (r["voiced_to_send_ms"] < 0), r, "cutoff")
        formulas = [
            ("tail_to_send_ms", "asr_ms", "final_to_send_ms"),
            ("start_to_send_ms", "audio_ms", "tail_to_send_ms"),
            ("tail_to_receive_ms", "tail_to_send_ms", "send_to_receive_ms"),
        ]
        if r["method"] == "deepseek":
            for k in (
                "model_first_ms",
                "plan_ms",
                "model_start_from_final_ms",
                "model_end_from_final_ms",
                "model_start_from_tail_ms",
                "plan_wait_ms",
            ):
                check(type(r[k]) is float, r, "missing " + k)
            check(0 <= r["model_first_ms"] <= r["plan_ms"] + 0.001, r, "model order")
            check(r["model_end_from_final_ms"] <= r["final_to_send_ms"] + 0.001, r, "early dispatch")
            formulas += [
                ("model_start_from_tail_ms", "asr_ms", "model_start_from_final_ms"),
                ("model_end_from_final_ms", "model_start_from_final_ms", "plan_ms"),
            ]
        if r["kind"] == "two":
            for k in (
                "first_to_second_ms",
                "second_ack_ms",
                "first_to_applied_ms",
                "voiced_to_applied_ms",
                "tail_to_applied_ms",
                "start_to_applied_ms",
            ):
                check(type(r[k]) is float and r[k] >= 0, r, "bad " + k)
            check(
                r["second_action"] == "点击 查看详情" and "点击 " + r["verified_filter"] == r["action"],
                r,
                "detail",
            )
            check(
                r["first_to_applied_ms"] + 0.001 >= r["first_to_second_ms"] + r["second_ack_ms"],
                r,
                "detail order",
            )
            formulas += [
                (key + "_to_applied_ms", key + "_to_send_ms", "first_to_applied_ms")
                for key in ("tail", "voiced", "start")
            ]
        for result, a, b in formulas:
            check(abs(r[result] - r[a] - r[b]) < 0.002, r, result)
        correction = r["voiced_to_send_ms"] - r["tail_to_send_ms"]
        check(correction >= -0.001, r, "unphysical tail")
        r["voiced_to_final_ms"] = correction + r["asr_ms"]
        r["voiced_to_receipt_ms"] = correction + r["tail_to_receive_ms"]
        r["voiced_to_draw_ms"] = correction + r["tail_to_draw_ms"]
        if r["method"] == "deepseek":
            r["model_start_from_voiced_ms"] = correction + r["model_start_from_tail_ms"]
    return rows


def group(rows, name):
    _, batches, kind, exposure = GROUPS[name]
    return [
        r
        for r in rows
        if r["batch"] in batches
        and r["kind"] == kind
        and (exposure is None or r["exposure"] == exposure)
    ]


def values(rows, k):
    return [r[k] for r in rows if r.get(k, "") != ""]


def median(rows, k):
    v = values(rows, k)
    return statistics.median(v) if v else None


def p95(rows, k):
    v = sorted(values(rows, k))
    return v[math.ceil(0.95 * len(v)) - 1] if v else None


def stats(rows):
    z = [r for r in rows if r["status"] == "hit"]
    key = "voiced_to_send_ms"
    delays = values(z, key)
    d = dict(
        attempts=len(rows),
        hits=len(z),
        under500=sum(0 <= v < 500 for v in delays),
        under1000=sum(0 <= v < 1000 for v in delays),
        p50=median(z, key),
        p95=p95(z, key),
        worst=max(delays, default=None),
        ready=sum(v <= 0 for v in values(z, "model_end_from_final_ms")),
        before=sum(v < 0 for v in values(z, "model_start_from_voiced_ms")),
    )
    for col in [
        "voiced_to_final_ms",
        "voiced_to_receipt_ms",
        "voiced_to_draw_ms",
        "model_first_ms",
        "plan_ms",
        "plan_wait_ms",
        "final_to_send_ms",
        "start_to_send_ms",
        "send_to_receive_ms",
        "first_to_applied_ms",
        "voiced_to_applied_ms",
        "rescan_ms",
        "start_to_applied_ms",
        "model_start_from_voiced_ms",
        "tail_to_send_ms",
        "scan_ms",
    ]:
        d[col] = median(z, col)
    d["p95_applied"] = p95(z, "voiced_to_applied_ms")
    return {k: round(v, 3) if isinstance(v, float) else v for k, v in d.items()}


def paired(rows):
    pairs = []
    for fast, slow in [("base6", "base6_serial"), ("alternate", "alternate_serial")]:
        a, b = group(rows, fast), group(rows, slow)
        if len(a) != len(b) or len(a) != (6 if fast == "base6" else 8):
            raise ValueError("missing paired samples")
        for x, y in zip(a, b):
            check(x["pcm_sha256"] == y["pcm_sha256"] and x["expected"] == y["expected"], x, "unmatched")
            if x["status"] == y["status"] == "hit":
                pairs.append((x, y))
    return pairs


def main():
    rows = read()
    print("All attempts", len(rows), collections.Counter(r["status"] for r in rows))
    print("Group hit/attempt under500 under1000 p50 p95 worst full-model wait to-detail")
    for key in GROUPS:
        s = stats(group(rows, key))
        print(
            key,
            f"{s['hits']}/{s['attempts']}",
            *(
                round(s[k], 1) if s[k] is not None else "-"
                for k in (
                    "under500",
                    "under1000",
                    "p50",
                    "p95",
                    "worst",
                    "plan_ms",
                    "plan_wait_ms",
                    "voiced_to_applied_ms",
                )
            ),
        )
    matches = paired(rows)
    print("Pairs hit by both methods", len(matches))
    v = [y["voiced_to_send_ms"] - x["voiced_to_send_ms"] for x, y in matches]
    print("Paired difference in ms", round(statistics.median(v), 2), "faster", sum(d > 0 for d in v))


if __name__ == "__main__":
    main()
