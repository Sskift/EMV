"""Re-check fixed inputs, timestamps, grades and real offline AppKit dispatch.

No microphone, Keychain, stored model, provider or access to other windows.
Use --samples for SHA-256 verification and the correction/transport suites.
"""

import argparse
import contextlib
import csv
import io
import json
import math
import random
import subprocess
import tempfile
from pathlib import Path
from types import SimpleNamespace

import benchmark_views as vb
import cloud_benchmark as cloud
import fence_baseline
import local_selector as selectors
import local_trials as trials
import replay_drafts
import route_replay
import router_baseline
import stream_holdout
import view_drafts
import view_report as report
import view_samples

BIN = vb.ROOT / ".build"


def f(row, key):
    v = float(row[key])
    assert math.isfinite(v), (row.get("id", row.get("version")), key)
    return v


def approx(value, ref):
    assert abs(value - ref) < 0.00031, (value, ref)


def same(row, expected, *keys):
    for k in keys:
        assert row[k] == str(expected.get(k, "")), (row["id"], k, row[k], expected.get(k, ""))


def verify(name, data):
    path = report.HERE / (name + ".csv")
    assert path.read_bytes() == report.render(data), f"{name} could not be reproduced"
    print("PASS", name, "byte-identical", flush=True)


def check_clock(row, fields):
    values = [f(row, k) for k in fields]
    assert 0 <= min(values) and sorted(values) == values, (row["id"], fields, values)


def receipt(row, origin, keys, selected):
    if selected:
        check_clock(row, (origin, *keys))
    else:
        assert all(row[k] == "" for k in keys), row["id"]


def partials(row, deadline):
    last = 0
    for event in json.loads(row["partials"]):
        assert isinstance(event["text"], str) and last <= event["ms"] <= deadline + 0.001
        assert 0 <= event["drafts"] <= 2
        last = event["ms"]


def provider(rows):
    tasks = list(cloud.schedule())
    assert len(tasks) == len(rows) == 88
    used = 0
    seconds = 0
    for r, t in zip(rows, tasks):
        same(r, t, "id", "request", "want", "strategy", "group", "scene", "views")
        assert r["sha"] == t["sha256"] and r["order"] == "/".join(x["name"] for x in t["labels"])
        assert r["outcome"] == vb.grade(r["want"], r["action"])
        approx(f(r, "audio"), int(t["bytes"]) / 32)
        seconds += f(r, "audio") + 160
        check_clock(r, ("last", "audio", "end", "final"))
        assert f(r, "end") - f(r, "audio") <= f(r, "drift") + 1
        assert f(r, "ready") > 0
        partials(r, f(r, "final"))
        receipt(r, "final", ("send", "received", "done"), r["action"])
        assert 0 <= int(r["launches"]) <= 2 and 0 <= int(r["calls"]) <= 3
        assert (r["status"] in {"view", "planner"}) == bool(r["action"])
        used += int(r["calls"])
        assert used <= 100
        for key in ("final", "send", "received", "done"):
            if r[key]:
                approx(f(r, "voiced_" + key), f(r, key) - f(r, "last"))
            else:
                assert not r["voiced_" + key]
        if r["action"]:
            assert r["action"].split(">")[0] in r["order"].split("/")
            assert bool(r["second"]) == (">" in r["action"])
            if r["second"]:
                check_clock(r, ("received", "second", "done"))
        else:
            assert not r["second"]
        if r["modelStart"]:
            check_clock(r, ("modelStart", "modelFirst", "modelEnd"))
            if r["send"]:
                check_clock(r, ("modelEnd", "send"))
            assert int(r["calls"]) > 0
            approx(f(r, "model_ms"), f(r, "modelEnd") - f(r, "modelStart"))
            approx(f(r, "ttft"), f(r, "modelFirst") - f(r, "modelStart"))
            approx(f(r, "lead"), f(r, "final") - f(r, "modelStart"))
            approx(f(r, "residual"), max(0, f(r, "modelEnd") - f(r, "final")))
        else:
            assert not any(
                r[k] for k in ("modelFirst", "modelEnd", "lead", "ttft", "residual", "model_ms")
            )
    assert used == 100
    approx(seconds, 209428.75)


def local_pair():
    cases = [x for x in cloud.schedule() if x["group"] == "planning"]
    rows = report.load("qwen-deepseek")
    assert len(rows) == len(cases) == 16
    used = 0
    for row, t in zip(rows, cases):
        same(row, t, "scene", "request", "want", "sha256")
        assert int(row["id"]) == int(t["id"][1:]) and row["mode"] == t["strategy"]
        assert row["order"] == "/".join(x["name"] for x in t["labels"])
        used += int(row["count"])
        assert used == int(row["spent"]) <= 16
        assert int(row["correct"]) == int(row["action"] == row["want"])
        assert row["status"] in ("ready", "reject") and (row["status"] == "ready") == bool(row["action"])
        approx(f(row, "audio"), int(t["bytes"]) / 32)
        check_clock(row, ("voice", "audio", "duration"))
        receipt(row, "voiced_final", ("voiced_send", "voiced_received", "voiced_done"), row["action"])
        if row["action"]:
            check_clock(row, ("ttft", "model_ms"))
            assert f(row, "duration") >= f(row, "voice") + f(row, "voiced_done") - 0.5
        parts = json.loads(row["partials"])
        assert bool(parts) == (row["mode"] == "predict")
        prev = 0
        for at, text, n in parts:
            assert text and 0 <= n <= 2 and prev <= at <= f(row, "voice") + f(row, "voiced_final")
            prev = at
    assert used == 16


def routes(proc, sync, *, current=False):
    keys = "id mode truth scene want text route review action outcome".split()
    modes = [] if current else [("text", 448), ("archive", 115)]
    for mode, n in modes:
        a = report.load(mode)
        b = list(vb.tests(SimpleNamespace(mode=mode), proc, sync))
        assert len(a) == len(b) == n
        for saved, replayed in zip(a, b):
            same(saved, replayed, *keys)
    inputs = ["qwen-current"] if current else ["sense", "para", "qwen", "qwen-no-vocabulary"]
    for name in inputs:
        paced = name != "qwen-no-vocabulary"
        saved = report.load(name)
        if current:
            prior = report.load("qwen")
            assert len(saved) == len(prior) == 168
            for old, new in zip(prior, saved):
                same(new, old, "id", "text", "mode", "truth", "audio_ms")
                assert new["outcome"] in {"correct", "no_press", "abstain"}
                if old["action"]:
                    same(new, old, "action", "review")
        items = list(vb.manifest())
        assert len(saved) == len(items) == 168
        rng = random.Random(20161217)
        rng.shuffle(items)
        for row, (entry, case) in zip(saved, items):
            assert row["mode"] == ("audio" if paced else "fast")
            assert row["id"] == entry["id"] and row["truth"] == case["request"]
            same(row, case, "scene", "want")
            vb.prepare(proc, case["scene"], rng)
            active = vb.measured(proc, sync, row["text"], case["want"], None)
            same(row, active, "action", "route", "review", "outcome")
            approx(f(row, "audio_ms"), int(entry["bytes"]) / 32)
            if paced:
                estimate = (
                    f(row, "audio_ms")
                    - f(row, "last_ms")
                    + f(row, "asr_ms")
                    + f(row, "release_delay_ms")
                )
                approx(f(row, "voiced_final_ms"), estimate)
                receipt(row, "voiced_final_ms", ("first_ms", "done_ms"), row["action"])
                if row["second_ms"]:
                    check_clock(row, ("first_ms", "second_ms", "done_ms"))
            else:
                assert all(not row[k] for k in ("voiced_final_ms", "first_ms", "done_ms"))
    print(
        "PASS", "168 current ASR" if current else "1235 historical", "routing decisions and review state"
    )


def rankers():
    prompts = list(selectors.corpus())
    for name in ["bge0", "weak-kv", "medium-cache", "medium-cold"]:
        rows = report.load(name)
        assert len(rows) == 3 * len(prompts) == 240
        for i, x in enumerate(rows):
            step, j = divmod(i, len(prompts))
            code, group, text, buttons, want = prompts[j]
            buttons = list(buttons)
            random.Random(22101 + step * 207 + j).shuffle(buttons)
            assert int(x["iteration"]) == step and x["id"] == code
            assert (
                x["order"] == "/".join(buttons)
                and x["request"] == text
                and x["group"] == group
                and x["want"] == want
            )
            options = {chr(i + 65): v for i, v in enumerate(buttons)}
            assert x["pick"] == options.get(x["answer"], "")
            assert x["outcome"] == vb.grade(want, x["pick"])
            assert f(x, "decode_ms") >= 0 and f(x, "prefill_ms") >= 0
            if x["first_ms"]:
                assert f(x, "decode_ms") >= f(x, "first_ms") > 0
    print("PASS 960 local selector scores on three label permutations")


def votes(proc, sync):
    with (vb.SPEC / "general-audio.csv").open(encoding="utf-8") as fh:
        hashes = list(csv.DictReader(fh)) + cloud.EXTRA
    for tag, seed in [("stream-control", 4108), ("dual-mlx", 366)]:
        held = tag == "stream-control"
        index = [(i, c) for i, c in enumerate(selectors.corpus()) if not held or (i < 60 and i % 10 < 6)]
        random.Random(seed).shuffle(index)
        actual = report.load(tag)
        assert len(actual) == len(index) == (36 if held else 80)
        seconds = 0
        for row, (j, (key, _, text, buttons, want)) in zip(actual, index):
            assert row["id"] == key and row["request"] == text and row["want"] == want
            approx(f(row, "audio_ms"), int(hashes[j]["bytes"]) / 32)
            orders = trials.lexicons(buttons, j)
            assert json.loads(row["orders"]) == orders
            if held:
                assert row["sha"] == hashes[j]["sha256"]
                partials(row, f(row, "last_ms") + f(row, "voiced_final"))
                seconds += f(row, "audio_ms") + 160
            guesses = row["guesses"].split("/")
            scores = json.loads(row["scores"])
            assert len(guesses) == len(scores) == 3
            assert all(g in buttons or not g for g in guesses) and all(0 <= v <= 1 for v in scores)
            if trials.cuts(row["text"]):
                reason = "guard"
            elif len(set(guesses)) > 1:
                reason = "disagreement"
            elif not guesses[0]:
                reason = "abstain"
            elif min(scores) < 0.9:
                reason = "weak"
            else:
                reason = "candidate"
            assert row["reason"] == reason
            guess = guesses[0] if reason == "candidate" else ""
            labels = [{"name": label, "role": "AXButton"} for label in orders[0]]
            assert vb.emit(proc, {"labels": labels})["status"] == "ready"
            check = trials.grade_action(proc, sync, orders, row["text"], guess, want, 0)
            same(row, check, "outcome", "action")
            check_clock(row, ("select1_ms", "select_ms"))
            receipt(row, "voiced_final", ("first_ms", "received_ms", "done_ms"), row["action"])
        if held:
            approx(seconds, 85984.125)
    print("PASS 116 ASR/selector receipts, including the failed negative control")


def smoke(samples):
    view_samples.check(samples)
    data = subprocess.check_output([BIN / "sweep-turns", samples / "fixture"])
    capture = subprocess.check_output([BIN / "sweep-turns", samples / "fixture", "--capture"])
    assert data == capture, "capture and transport must agree without backlog"
    verify("sweep-summary", report.sweep(data))
    with tempfile.TemporaryDirectory() as tmp:
        reference = Path(tmp)
        fence_baseline.build(reference, ["noise-turns", "sweep-turns"])
        before = subprocess.check_output([reference / "sweep-turns", samples / "fixture"])
        verify("sweep-before", report.sweep(before))
        for program, label in [(reference, "before"), (BIN, "after")]:
            raw = subprocess.check_output([program / "noise-turns", samples / "fixture"])
            rows = list(csv.DictReader(io.StringIO(raw.decode())))
            assert len(rows) == 130
            assert all(
                sum(int(r[k]) for k in ("ready", "resumed", "timeout", "unavailable")) == 84
                for r in rows
            )
            verify("noise-" + label, rows)
        print("PASS 10920 signal and noise cases per version, including calibrated controls")
    with tempfile.TemporaryDirectory() as tmp, contextlib.redirect_stdout(io.StringIO()):
        folder = Path(tmp)
        tests, plan = cloud.prepare(samples / "fixture", samples / "plan-audio", True)
        cloud.run(folder / "smoke.csv", BIN / "cloud-trial", tests, plan, live=False)
        with (folder / "smoke.csv").open() as file:
            rows = list(csv.DictReader(file))
        assert len(rows) == len(tests) and not any(r["voiced_send"] for r in rows)
        tasks, plan = stream_holdout.plan(samples / "general", True)
        stream_holdout.trials(BIN / "cloud-trial", folder / "asr.csv", tasks, plan)
        with (folder / "asr.csv").open() as file:
            silent = list(csv.DictReader(file))
        assert len(silent) == 2 and all(not r["action"] for r in silent)
    print("PASS 13608 continuation cases and both offline transport checks")


def negative(rows):
    for index, key, replacement in [
        (0, "sha", "00" * 32),
        (1, "send", "nan"),
        (0, "done", ""),
        (1, "calls", "9"),
        (0, "order", "unrelated"),
        (0, "action", "other"),
        (0, "ttft", "0"),
        (1, "voiced_send", "1"),
        (0, "received", "-1"),
        (0, "partials", '[{"ms":999999,"drafts":1,"text":"bad"}]'),
    ]:
        altered = rows.copy()
        altered[index] = dict(rows[index], **{key: replacement})
        try:
            provider(altered)
        except (ValueError, AssertionError):
            continue
        raise ValueError(f"accepted invalid {key}")


def main():
    if not __debug__:
        raise RuntimeError("run without -O")
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--samples", type=Path)
    a = p.parse_args()
    rows = report.load("doubao")
    provider(rows)
    negative(rows)
    local_pair()
    print("PASS 104 paired and unpaired cloud receipts, caps and malformed-input rejection")
    release = report.load("release-cost")
    assert len(release) == 16
    for i, row in enumerate(release):
        batch, order = divmod(i, 2)
        version = "0.5.0" if batch % 2 == order else "0.5.1"
        assert (int(row["batch"]), int(row["order"]), row["version"]) == (batch + 1, order + 1, version)
        assert int(row["targets"]) == 100 and int(row["n"]) == 1000
        assert 0 < f(row, "p50_ms") <= f(row, "p95_ms") and f(row, "cold_ms") > 0
    rankers()
    with route_replay.local_host(BIN / "view-bench") as (proc, sync):
        routes(proc, sync, current=True)
        votes(proc, sync)
    with tempfile.TemporaryDirectory() as tmp:
        old = Path(tmp)
        router_baseline.build(old)
        with route_replay.local_host(old / "view-bench") as (proc, sync):
            routes(proc, sync)
            votes(proc, sync)
        comparisons = route_replay.compare(old / "view-bench", BIN / "view-bench")
        verify("route-changes", route_replay.changes(comparisons))
        verify("route-summary", route_replay.summary(comparisons))
        print("PASS 1329 old/current routes, no lost correct actions or reduced review")
        verify("trigger-before-050", replay_drafts.evaluate(old / "trace-trigger", previous=True))
        verify("trigger-after-050", replay_drafts.evaluate(old / "trace-trigger"))
        verify("schedule-050", report.schedules(old / "trace-trigger"))
    verify("paths-summary", report.paths())
    verify("tasks-summary", report.table())
    verify("pairs-summary", report.pairs())
    verify("trigger-before", replay_drafts.evaluate(BIN / "trace-trigger", previous=True))
    verify("trigger-after", replay_drafts.evaluate(BIN / "trace-trigger"))
    verify("schedule-summary", report.schedules(BIN / "trace-trigger"))
    verify("proposals", view_drafts.compare())
    if a.samples:
        smoke(a.samples)
    else:
        print(
            "PCM-dependent tests omitted. Use --samples for audio hashes, sweep and two transport checks."
        )


if __name__ == "__main__":
    main()
