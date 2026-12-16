#!/usr/bin/env python3
"""Generate offline fixtures or replay them via an explicitly selected EMV app.

Without --cloud this never opens the app, the Keychain or the network.
No microphone, screen recording or desktop inputs. The seven short prompts are
fixed on purpose. This is a latency test, not a measure of general ASR accuracy.
"""
import argparse
import csv
import json
from pathlib import Path
import subprocess
import tempfile

CASES = {
    "点击增加": "点击 增加",
    "点击减少": "点击 减少",
    "向下滚动": "向下滚动",
    "指向重置": "指向 重置",
    "切换到下一个标签页": "下一个标签页",
    "帮我把计数器清零": "点击 重置",
    "把这个数字加一": "点击 增加",
}
CHALLENGE = {
    "下一个标签页": "下一个标签页",
    "不要点击增加": "none",
    "停止": "停止",
    "向上滚动": "向上滚动",
    "往下滚一点": "向下滚动",
    "把计数器归零": "点击 重置",
    "指一下减少": "指向 减少",
    "放大": "放大",
    "新建标签页": "新建标签页",
    "点一下增加": "点击 增加",
    "点击": "none",
    "缩小": "缩小",
}
FIELDS = (
    "mode n command expected text method action ok audio_ms ready_ms first_ms partials "
    "last_correct_partial_ms asr_ms plan_ms post_final_ms dispatch_ms"
).split()


def synthesize(directory, cases):
    files = []
    for name in cases:
        speech = directory / (name + ".aiff")
        audio = directory / (name + ".pcm")
        # The older challenge set used Tingting's default speed and kept its
        # native trailing silence. Reproduce the input samples byte for byte.
        rate = "180" if name in CHALLENGE else "195"
        subprocess.run(["say", "-v", "Tingting", "-r", rate, "-o", speech, name], check=True)
        filters = [] if name in CHALLENGE else [
            "-af", "areverse,silenceremove=start_periods=1:start_threshold=-50dB:start_silence=0.04,areverse"
        ]
        subprocess.run([
            "ffmpeg", "-nostdin", "-v", "error", "-i", speech, *filters,
            "-ac", "1", "-ar", "16000", "-f", "s16le", audio
        ], check=True)
        if not 3200 <= audio.stat().st_size <= 20 * 32000:
            raise ValueError("Unexpected sample length")
        files.append(audio)
    return files


def batch(lines, cases, mode, n):
    if len(lines) != len(cases):
        raise ValueError("Incomplete replay. No missing rows will be interpreted as successes.")
    for command, line in zip(cases, lines):
        record = json.loads(line)
        if record["mode"] != mode:
            raise ValueError("Incorrect endpoint mode")
        record["post_final_ms"] = round(record["post_final_ms"], 3)
        record.update(n=n, command=command, expected=cases[command],
                      ok=int(record["action"] == cases[command]))
        yield record


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--app", type=Path, default=Path.home() / "Applications/EMV.app")
    parser.add_argument("--cloud", action="store_true",
                        help="Send synthetic PCM to the configured ASR and use the planner. Costs may apply.")
    parser.add_argument("--rounds", type=int, choices=range(1, 11), default=1)
    parser.add_argument("--challenge", action="store_true",
                        help="Run 12 additional expressions in release mode instead of the usual suite.")
    parser.add_argument("--output", type=Path, help="New CSV file. Existing files will not be overwritten.")
    args = parser.parse_args()
    binary = args.app.expanduser().resolve() / "Contents/MacOS/EMV"
    if args.cloud and (not args.output or not binary.is_file()):
        parser.error("--cloud requires a valid --app and --output")
    cases = CHALLENGE if args.challenge else CASES
    modes = ["release"] if args.challenge else ["release", "vad"]
    with tempfile.TemporaryDirectory(prefix="emv-bench-") as td:
        files = synthesize(Path(td), cases)
        upper = args.rounds * sum(
            p.stat().st_size / 32000 + (1 if mode == "vad" else 0.24)
            for mode in modes for p in files
        )
        print(f"{len(cases)*len(modes)*args.rounds} turns, {upper:.2f} s audio with padding.")
        if not args.cloud:
            print("Dry run. No cloud requests.")
            return
        if upper > 300:
            parser.error("Audio exceeds this script's 300 second cap")
        with args.output.open("x", encoding="utf-8", newline="") as f:
            writer = csv.DictWriter(f, fieldnames=FIELDS, lineterminator="\n", extrasaction="ignore")
            writer.writeheader()
            for n in range(1, args.rounds + 1):
                for mode in modes:
                    flag = "--replay-live" if mode == "vad" else "--replay"
                    result = subprocess.run([binary, flag, *files], stdout=subprocess.PIPE,
                                            text=True, timeout=90, check=True)
                    rows = list(batch(result.stdout.splitlines(), cases, mode, n))
                    writer.writerows(rows)
                    f.flush()
                    print(f"{n} {mode} {sum(x['ok'] for x in rows)}/{len(cases)}", flush=True)


if __name__ == "__main__":
    main()
