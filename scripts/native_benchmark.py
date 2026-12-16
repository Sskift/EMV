#!/usr/bin/env python3
"""Run a real streaming ASR to AXPress trial against only EMV's own child.

Uses macOS Launch Services so the app's permissions apply. Without --cloud no
app is opened and no request is made. Close or change focus to interrupt a run.
"""
import argparse
import csv
import json
from pathlib import Path
import subprocess
import tempfile

from speech_benchmark import CASES, synthesize

TESTS = {k: CASES[k] for k in ["点击增加", "点击减少", "把这个数字加一", "帮我把计数器清零"]}
FILTERS = {
    "只看没做完的事": "点击 未完成",
    "列出今天要做的事": "点击 今天",
    "我想看已经做完的任务": "点击 已完成",
    "帮我找出打了星号的任务": "点击 已加星标",
}
FIELDS = (
    "batch mode command expected status text method route action audio_ms ready_ms "
    "first_partial_ms scan_ms asr_ms silence_ms model_first_ms plan_ms final_to_send_ms tail_to_send_ms "
    "start_to_send_ms send_to_receive_ms tail_to_receive_ms tail_to_draw_ms"
).split()


def validate_record(r):
    if r["status"] == "interrupted":
        if r.get("tail_to_send_ms"):
            raise ValueError("Incomplete result cannot carry dispatch time")
        return
    if r["expected"] != {**TESTS, **FILTERS}[r["command"]] or r["route"] != "AXPress":
        raise ValueError("Expected a known target and an AXPress receipt")
    if (r["status"] == "hit") != (r["action"] == r["expected"]):
        raise ValueError("Mismatched result")
    if r["method"] == "deepseek" and not r.get("plan_ms"):
        raise ValueError("Missing planner timing")
    for total, first, last in [
        ("tail_to_send_ms", "asr_ms", "final_to_send_ms"),
        ("start_to_send_ms", "audio_ms", "tail_to_send_ms"),
        ("tail_to_receive_ms", "tail_to_send_ms", "send_to_receive_ms")
    ]:
        if abs(float(r[total]) - float(r[first]) - float(r[last])) > .003:
            raise ValueError("Inconsistent clock " + total)
    for field in ("audio_ms", "scan_ms", "final_to_send_ms", "send_to_receive_ms"):
        if float(r[field]) < 0:
            raise ValueError("Negative duration")


def records(number, mode, lines, suite=TESTS):
    if len(lines) > len(suite):
        raise ValueError("Unexpected additional reply")
    for i, (command, expected) in enumerate(suite.items()):
        row = dict(batch=number, command=command, expected=expected, mode=mode)
        if i == len(lines):
            # One terminated turn (possibly before input). Later prompts were not run.
            row.update(status="interrupted")
            yield row
            break
        entry = json.loads(lines[i])
        if entry["mode"] != mode:
            raise ValueError("Unexpected mode")
        row.update({k: round(v, 3) if isinstance(v, float) else v for k, v in entry.items()})
        row["status"] = "hit" if row["action"] == expected else "miss"
        validate_record(row)
        yield row


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cloud", action="store_true",
                        help="Uses paid ASR/planner quota and briefly opens a visible test window")
    parser.add_argument("--app", type=Path, default=Path.home() / "Applications/EMV.app")
    parser.add_argument("--rounds", type=int, choices=range(1, 6), default=1)
    parser.add_argument("--output", type=Path)
    parser.add_argument("--filters",action="store_true",help="Speak task-list filter requests")
    parser.add_argument("--vad",type=int,choices=[120,160,200,320,500,800])
    args = parser.parse_args()
    app = args.app.expanduser().resolve()
    if args.cloud and (args.output is None or not (app / "Contents/MacOS/EMV").is_file()):
        parser.error("Specify an installed EMV --app and new --output CSV.")
    with tempfile.TemporaryDirectory(prefix="emv-native-") as td:
        folder = Path(td).resolve()
        suite = FILTERS if args.filters else TESTS
        files = synthesize(folder, suite)
        seconds = args.rounds * sum(p.stat().st_size / 16000 + 1.24 for p in files)
        print(f"{args.rounds*8} turns, {seconds:.2f} s synthetic audio including padding.", flush=True)
        if not args.cloud:
            print("No requests or desktop actions performed.")
            return
        if seconds > 90:
            parser.error("Audio exceeds this script's 90-second cap.")
        with args.output.open("x", encoding="utf-8", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=FIELDS, lineterminator="\n")
            writer.writeheader()
            for n in range(1, args.rounds + 1):
                for mode in ["release", "vad"]:
                    flag = "--native-replay-live" if mode == "vad" else "--native-replay"
                    log = folder / f"{n}-{mode}.log"
                    err = log.with_suffix(".err")
                    env_args = ["--env", f"EMV_TEST_VAD_MS={args.vad}"] if args.vad else []
                    subprocess.run(["open", "-nW", app, "--stdout", log, "--stderr", err,
                                    *env_args, "--args", flag, *files], check=True, timeout=90)
                    lines = log.read_text().splitlines()
                    rows = list(records(n, mode, lines, suite))
                    writer.writerows(rows)
                    f.flush()
                    print(n, mode, [r["status"] for r in rows], flush=True)
                    if len(lines) < len(suite):
                        raise SystemExit("Interrupted. Check EMV permissions, network and foreground focus.")


if __name__ == "__main__":
    main()
