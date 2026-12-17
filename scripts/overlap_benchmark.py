#!/usr/bin/env python3
"""Stage one recorded batch of synthetic speech. Dry by default.

The optional --cloud path uses only EMV's child-window test, with the
credentials already held by EMV. It requires an authorized app, communicates
with both providers, can incur charges and briefly takes the foreground.
"""

import argparse
import csv
import hashlib
import json
import plistlib
import re
import subprocess
import tempfile
from pathlib import Path

from install_guard import inspect
from native_benchmark import interruption_reason
from overlap_report import DATA, read
from speech_benchmark import synthesize

GAP = re.compile(r"点击增加〔间隔(100|220|300|550)ms〕不要点击增加")
SOURCE = DATA / "overlap.csv"


def inputs(batches, samples):
    names = set()
    for r in batches:
        word = r["command"]
        if GAP.fullmatch(word):
            names.update(("点击增加", "不要点击增加"))
        elif re.fullmatch(r"[\u4e00-\u9fff，]{2,40}", word):
            names.add(word)
        else:
            raise ValueError("unexpected fixture name")
    if not samples:
        raise ValueError("missing fixture directory")
    return sorted(names)


def pcm(r, samples):
    word = r["command"]
    gap = GAP.fullmatch(word)
    if gap:
        return (
            (samples / "点击增加.pcm").read_bytes()
            + bytes(int(gap[1]) * 32)
            + (samples / "不要点击增加.pcm").read_bytes()
        )
    lead = int(r["lead_ms"])
    if lead not in (0, 160):
        raise ValueError("unknown leading silence")
    return bytes(32 * lead) + (samples / (word + ".pcm")).read_bytes()


def stage(rows, samples, folder):
    staged = []
    for i, r in enumerate(rows):
        data = pcm(r, samples)
        if len(data) % 2 or not 3200 <= len(data) <= 320000:
            raise ValueError("bad sample length")
        if hashlib.sha256(data).hexdigest() != r["pcm_sha256"]:
            raise ValueError(
                f"{r['batch']}.{r['i']} differs from the recorded PCM. "
                "Use the original Tingting voice/ffmpeg version or --samples."
            )
        path = folder / f"{i}.pcm"
        path.write_bytes(data)
        staged.append(path)
    if not 1 <= len(rows) <= 20:
        raise ValueError("invalid batch size")
    return staged


def command(rows, paths, app, tmp):
    first = rows[0]
    env = {
        "EMV_TEST_VAD_MS": "200",
        "EMV_TEST_STRATEGY": first["strategy"],
        "EMV_TEST_DIAGNOSTICS": str(int(int(first["batch"]) >= 9)),
        "EMV_TEST_TWO_STEP": str(int(first["kind"] == "two")),
    }
    args = ["/usr/bin/open", "-nW", app, "--stdout", tmp / "out", "--stderr", tmp / "err"]
    for k, v in env.items():
        args += ["--env", k + "=" + v]
    mode = "--native-replay-live" if first["mode"] == "vad" else "--native-replay"
    return args + ["--args", mode, *paths]


def grade(template, event, build, error):
    fields = ("batch i suite strategy mode lead_ms exposure kind command expected pcm_sha256").split()
    out = {k: template[k] for k in fields}
    out["build"] = build
    if event is None:
        out.update(status="interrupted", reason=interruption_reason(error))
        return out
    if event.get("mode") != out["mode"] or event.get("strategy") != out["strategy"]:
        raise ValueError("mode mismatch")
    for k, v in event.items():
        if k not in out and k not in ("status", "reason"):
            out[k] = v
    route, action = out["route"], out["action"]
    if route == "rejected":
        out.update(status="rejected", reason="not_executed")
    elif route == "veto" and action == out["expected"] == "停止":
        out["status"] = "veto"
    elif route == "veto" and action == "停止":
        out.update(status="rejected", reason="veto_on_valid")
    elif route == "AXPress":
        if out["voiced_to_send_ms"] < 0:
            out.update(status="premature", reason="split_before_correction")
        elif action == out["expected"]:
            out["status"] = "hit"
        else:
            out.update(status="miss", reason="wrong_target")
    else:
        raise ValueError("unexpected native response")
    return out


def supports_protocol(build, batch):
    # 0.5.x adds the optional local "view" source to the same AX receipt.
    # Preserve the older build's limit on the two-step and diagnostic modes.
    if build == "0.4.0":
        return 1 <= batch < 9
    return build in {
        "0.4.1", "0.4.2", "0.5.0", "0.5.1", "0.6.0", "0.6.1", "0.6.2", "0.6.3", "0.6.4", "0.6.5",
        "0.6.6", "0.6.7", "0.6.8", "0.6.9"
    } and 1 <= batch <= 20


def run_cloud(rows, paths, app, tmp, output):
    inspect(app)
    build = plistlib.loads((app / "Contents/Info.plist").read_bytes())["CFBundleShortVersionString"]
    if not supports_protocol(build, int(rows[0]["batch"])):
        raise ValueError("unsupported child-window test protocol")
    if output is None:
        raise ValueError("--output is required for a paid run")
    with SOURCE.open(encoding="utf-8") as f:
        keys = next(csv.reader(f)) + ["correction_wait_ms"]
    # Reserve a new file before invoking open so a bad path never costs a request.
    with output.open("x", encoding="utf-8", newline="") as f:
        writer = csv.DictWriter(f, fieldnames=keys, extrasaction="ignore", lineterminator="\n")
        writer.writeheader()
        result = subprocess.run(command(rows, paths, app, tmp), check=False)
        events = (tmp / "out").read_text().splitlines() if (tmp / "out").exists() else []
        error = (tmp / "err").read_text() if (tmp / "err").exists() else ""
        if len(events) > len(rows):
            raise ValueError("unexpected extra records")
        for i, r in enumerate(rows):
            event = json.loads(events[i]) if i < len(events) else None
            row = grade(r, event, build, error)
            writer.writerow(row)
            f.flush()
            if event is None:
                break
    attempts = read(output)
    print("Checked", len(attempts), "trials.", [r["status"] for r in attempts])
    if len(events) != len(rows) or result.returncode:
        raise SystemExit("Interrupted. Results saved, no retry.")


def main():
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--batch", type=int, choices=range(1, 21))
    p.add_argument("--samples", type=Path, help="optional original PCM folder, verified by hash")
    p.add_argument("--app", type=Path, default=Path.home() / "Applications/EMV.app")
    p.add_argument("--output", type=Path, help="fresh CSV path for a cloud run")
    p.add_argument(
        "--cloud", action="store_true", help="paid speech, inference and visible child-window clicks"
    )
    args = p.parse_args()
    if args.cloud and (not args.batch or not args.output):
        p.error("--cloud needs one --batch and a fresh --output path")
    rows = [r for r in read() if not args.batch or int(r["batch"]) == args.batch]
    with tempfile.TemporaryDirectory(prefix="emv-phrases-") as td:
        tmp = Path(td).resolve()
        samples = args.samples or tmp
        names = inputs(rows, samples)
        if not args.samples:
            synthesize(samples, names)
        for batch in dict.fromkeys(r["batch"] for r in rows):
            group = [r for r in rows if r["batch"] == batch]
            files = stage(group, samples, tmp)
            seconds = sum(p.stat().st_size / 32000 for p in files)
            reserve = seconds + len(files) * (1 if group[0]["mode"] == "vad" else 0.24)
            if reserve > 60:
                raise ValueError("exceeds the single-batch cap")
            print(
                "Verified",
                batch,
                len(files),
                "input hashes,",
                round(reserve, 2),
                "s incl. flush allowance, at most",
                len(files) * 3,
                "planner calls",
                flush=True,
            )
            if args.cloud:
                run_cloud(group, files, args.app.expanduser().resolve(), tmp, args.output.resolve())
        if not args.cloud:
            print("Offline only. No app launched, no credentials used.")


if __name__ == "__main__":
    main()
