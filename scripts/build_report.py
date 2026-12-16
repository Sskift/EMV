#!/usr/bin/env python3
"""Build the local evidence viewer. No network. Optional audio must match the bundled PCM hash."""

import argparse
import base64
import hashlib
import io
import json
import statistics
import struct
import wave
from pathlib import Path

from model_report import leads, records, summary
from overlap_report import DATA, GROUPS, group, paired, read, stats


def demo(row, samples):
    if not samples:
        return None
    pcm = (samples / (row["command"] + ".pcm")).read_bytes()
    if hashlib.sha256(pcm).hexdigest() != row["pcm_sha256"]:
        raise ValueError("Mismatched synthetic demo audio")
    levels = []
    for at in range(0, len(pcm), 640):
        frame = [x[0] for x in struct.iter_unpack("<h", pcm[at : at + 640])]
        levels.append(round((sum(v * v for v in frame) / len(frame)) ** 0.5))
    output = io.BytesIO()
    with wave.open(output, "wb") as f:
        f.setnchannels(1)
        f.setsampwidth(2)
        f.setframerate(16000)
        f.writeframes(pcm)
    return {"waveform": levels, "audio": base64.b64encode(output.getvalue()).decode("ascii")}


def build(samples=None):
    rows = read()
    for r in rows:
        r["id"] = r["batch"] + "." + r["i"]
    by_id = {r["id"]: r for r in rows}
    a, b = by_id["09.4"], by_id["10.4"]
    assert a["pcm_sha256"] == b["pcm_sha256"] and a["status"] == b["status"] == "hit"
    groups = {
        key: dict(name=v[0], rows=[r["id"] for r in group(rows, key)], **stats(group(rows, key)))
        for key, v in GROUPS.items()
    }
    both = paired(rows)
    diffs = [y["voiced_to_send_ms"] - x["voiced_to_send_ms"] for x, y in both]
    data = {
        "rows": rows,
        "groups": groups,
        "pairs": [[x["id"], y["id"]] for x, y in both],
        "saving": statistics.median(diffs),
        "models": summary(),
        "leads": leads(),
        "demo": demo(a, samples),
        "repos": records("skydive-repositories"),
        "queries": records("skydive-queries"),
    }
    encoded = json.dumps(data, ensure_ascii=False, separators=(",", ":"), allow_nan=False)
    encoded = encoded.replace("<", r"\u003c").replace("&", r"\u0026")
    root = DATA.parent / "viewer"
    template = (root / "index.html").read_text(encoding="utf-8")
    for key, file in [("@@STYLE@@", "styles.css"), ("@@SCRIPT@@", "reader.js")]:
        content = (root / file).read_text(encoding="utf-8")
        assert not any(t in content for t in ["</script>", "</style>"])
        assert template.count(key) == 1
        template = template.replace(key, content)
    assert template.count("@@TRIALS@@") == 1
    return template.replace("@@TRIALS@@", encoded)


if __name__ == "__main__":
    p = argparse.ArgumentParser(description=__doc__)
    p.add_argument("--samples", type=Path, help="verified synthetic audio directory")
    p.add_argument("output", type=Path)
    args = p.parse_args()
    if args.output.suffix.lower() != ".html":
        p.error("choose an HTML output")
    html = build(args.samples)
    args.output.parent.mkdir(parents=True, exist_ok=True)
    args.output.write_text(html, encoding="utf-8")
    print("Wrote", args.output.name, len(html.encode("utf-8")), "bytes")
