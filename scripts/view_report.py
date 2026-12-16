"""Summarize the isolated-control experiments. Never opens EMV or calls a provider."""

import argparse
import csv
import hashlib
import io
import math
import statistics as stats
import subprocess
from pathlib import Path

import benchmark_views as vb
import replay_drafts as trigger

HERE = vb.ROOT / "docs/data/views"


def load(name):
    with (HERE / (name + ".csv")).open(encoding="utf-8") as f:
        return list(csv.DictReader(f))


def render(rows):
    rows = list(rows)
    buf = io.StringIO(newline="")
    w = csv.DictWriter(buf, lineterminator="\n", fieldnames=list(rows[0]))
    w.writeheader()
    w.writerows(rows)
    return buf.getvalue().encode()


def q(values, percentile=50):
    if not values:
        return ""
    v = (
        stats.median(values)
        if percentile == 50
        else sorted(values)[math.ceil(len(values) * percentile / 100) - 1]
    )
    return round(v, 3)


def data(rows, key):
    return [float(x[key]) for x in rows if x.get(key, "") != ""]


def describe(arm, rows, send="voiced_send", last="voiced_done", final="voiced_final"):
    positive = [x for x in rows if x["want"] != "-"]
    success = [x for x in positive if x["want"] == x["action"]]
    times = data(success, send)
    assert len(times) == len(success)
    wrong = sum(1 for x in positive if x["action"] and x["action"] != x["want"])
    neg = [x for x in rows if x["want"] == "-"]
    return {
        "arm": arm,
        "tasks": len(positive),
        "correct": len(success),
        "wrong": wrong,
        "under500": sum(v < 500 for v in times),
        "under1000": sum(v < 1000 for v in times),
        "negatives": len(neg),
        "false_press": sum(1 for x in neg if x["action"]),
        "send_p50": q(times),
        "send_p95": q(times, 95),
        "send_p99": q(times, 99),
        "receive_p50": q(data(success, "voiced_received") or data(success, "received_ms")),
        "from_audio_start_p50": q(
            [float(r[send]) + float(r.get("last", r.get("last_ms", r.get("voice")))) for r in success]
        ),
        "after_final_p50": q([float(r[send]) - float(r[final]) for r in success]),
        "speech_p95": q(data(success, final), 95),
        "updated_p50": q(data(success, last)),
        "speech_p50": q(data(success, final)),
        "models_on_hits": len(data(success, "model_ms")),
        "ttft_p50": q(data(success, "ttft")),
        "model_p50": q(data(success, "model_ms")),
        "model_p95": q(data(success, "model_ms"), 95),
        "lead_p50": q(data(success, "lead")),
        "residual_p50": q(data(success, "residual")),
        "planner_wait_p50": q(data(success, "planner_wait")),
        "selector_p50": q(data(success, "select_ms")),
        "requests": sum(int(x.get("calls", x.get("count", 0))) for x in rows),
    }


def table():
    rows = load("doubao")
    for group in ["all", "views", "planning", "novel"]:
        for mode in ["serial", "predict"]:
            cohort = [
                r for r in rows if r["strategy"] == mode and (group == "all" or r["group"] == group)
            ]
            yield describe("doubao-" + group + "-" + mode, cohort)
    for mode in ["serial", "predict"]:
        yield describe("qwen-deepseek-" + mode, [r for r in load("qwen-deepseek") if r["mode"] == mode])
    for name in ["sense", "para", "qwen", "dual-mlx", "stream-control", "qwen-current"]:
        final = "voiced_final" if name in {"dual-mlx", "stream-control"} else "voiced_final_ms"
        yield describe(name, load(name), "first_ms", "done_ms", final)


def paths():
    """Partition the measured hybrid arm by the source of the actual decision.

    The draft count includes requests that were abandoned. A final local
    choice may still have incurred network traffic. The planner, correct and
    all rows are subtotals and must never be summed with the leaf rows.
    """
    rows = [r for r in load("doubao") if r["strategy"] == "predict"]
    assert len(rows) == 58 and len({r["id"] for r in rows}) == len(rows)
    positive = [r for r in rows if r["want"] != "-"]
    hit = [r for r in positive if r["action"] == r["want"]]
    remote = [r for r in hit if r["status"] == "planner"]
    local = [r for r in hit if r["status"] == "view"]
    assert len(hit) == len(remote) + len(local)
    assert all(bool(r["model_ms"]) == (r in remote) for r in hit)
    categories = {"branches", "exact", "final"}
    assert all(r["source"] in categories for r in remote)
    for label, part in [
        ("all", rows),
        ("correct", hit),
        ("local", local),
        ("planner", remote),
        *((source, [r for r in remote if r["source"] == source]) for source in sorted(categories)),
        ("miss", [r for r in positive if not r["action"] or r["action"] != r["want"]]),
        ("negative", [r for r in rows if r["want"] == "-"]),
    ]:
        yield dict(
            describe(label, part),
            zero_model_requests=sum(int(r["calls"]) == 0 for r in part),
            precomputed=sum(bool(r["model_ms"]) and float(r["residual"]) == 0 for r in part),
            first_content_p95=q(data([r for r in part if r in hit], "ttft"), 95),
        )


def pairs():
    for name in ["doubao", "qwen-deepseek"]:
        raw = load(name)
        arms = {
            k: {r["id"]: r for r in raw if r.get("strategy", r.get("mode")) == k and r["want"] != "-"}
            for k in ["serial", "predict"]
        }
        for group in ["all", "planning", "views", "novel"] if name == "doubao" else ["all"]:
            ab = [
                (x, arms["predict"][key])
                for key, x in arms["serial"].items()
                if group == "all" or x["group"] == group
            ]
            assert all(
                a["order"] == b["order"] and a["want"] == b["want"] and a["request"] == b["request"]
                for a, b in ab
            )
            for same in [False, True]:
                good = [
                    (a, b)
                    for a, b in ab
                    if a["want"] == a["action"] == b["action"] and (not same or a["text"] == b["text"])
                ]
                deltas = [float(a["voiced_send"]) - float(b["voiced_send"]) for a, b in good]
                yield {
                    "dataset": name,
                    "group": group,
                    "require_equal_asr": int(same),
                    "paired_tasks": len(ab),
                    "serial_correct": sum(a["action"] == a["want"] for a, b in ab),
                    "predict_correct": sum(b["action"] == b["want"] for a, b in ab),
                    "both_correct_matched": len(good),
                    "faster": sum(v > 0 for v in deltas),
                    "p50_saved_ms": q(deltas),
                }


def schedules(binary):
    # A scheduling counterfactual. Count only the predictive run of each
    # distinct input. Replays of the other arm remain in the raw trace file.
    variants = [
        ("original", {"previous": True}),
        ("selective", {}),
        ("repeat_upper_bound", {"repeat": True}),
        ("suffix_4b", {"endings": HERE / "ending4.csv"}),
        ("post_release", {"release": "drain"}),
        ("at_release", {"release": "keyup"}),
    ]
    for name in ["para", "qwen"]:
        for mode in ["last", "keyup"]:
            variants.append(
                (name + "_" + mode, {"release": mode, "shadow": HERE / f"shadow-{name}.csv"})
            )
    for name, options in variants:
        rows = trigger.evaluate(binary, **options)
        for group in ["planning", "novel", "views", "negative", "unseen", "unseen-veto", "qwen"]:
            if name == "suffix_4b" and not group.startswith("unseen"):
                continue
            if "release" in options and (
                group == "qwen" or ("shadow" in options and group in ("views", "negative"))
            ):
                continue
            chosen = [r for r in rows if r["pass"] == "predict" and r["group"] == group]
            times = data(chosen, "lead_ms")
            yield {
                "policy": name,
                "group": group,
                "n": len(chosen),
                "requests": sum(r["speculative"] + r["final"] for r in chosen),
                "views": sum(r["route"] == "view" for r in chosen),
                "early": sum(t > 0 for t in times),
                "ge100": sum(t >= 100 for t in times),
                "ge225": sum(t >= 225 for t in times),
                "ge300": sum(t >= 300 for t in times),
                "p50_ms_all": q(times),
                "mean_ms_all": round(stats.mean(times), 3),
            }


def sweep(raw):
    digest = hashlib.sha256(raw).hexdigest()
    rows = list(csv.DictReader(io.StringIO(raw.decode())))
    assert len(rows) == 13608
    assert len({tuple(list(r.values())[:6]) for r in rows}) == len(rows)
    for gap in [-1, 180, 220, 300, 400, 500, 550, 650, 800]:
        chosen = [r for r in rows if int(r["gap_ms"]) == gap]
        assert len(chosen) == 1512
        assert all(r["outcome"] in ("ready", "resumed") for r in chosen)
        count = sum(r["outcome"] == "resumed" for r in chosen)
        yield {
            "inserted_ms": gap,
            "n": len(chosen),
            "held_back": count,
            "would_be_ready": len(chosen) - count,
            "p50_decision_ms": q(data(chosen, "decision_from_last_ms")),
            "raw_table_sha256": digest,
        }


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument(
        "summary", choices=["tasks", "pairs", "paths", "schedule", "sweep"], nargs="?", default="tasks"
    )
    p.add_argument("--samples", type=Path)
    a = p.parse_args()
    if a.summary == "sweep":
        if not a.samples:
            p.error("--samples must contain the fixture directory")
        raw = subprocess.check_output([vb.ROOT / ".build/sweep-turns", a.samples / "fixture"])
        rows = sweep(raw)
    elif a.summary == "paths":
        rows = paths()
    elif a.summary == "schedule":
        rows = schedules(vb.ROOT / ".build/trace-trigger")
    else:
        rows = pairs() if a.summary == "pairs" else table()
    print(render(rows).decode(), end="")


if __name__ == "__main__":
    main()
