"""Verify recorded outcomes and fail closed on empty, incomplete or corrupt evidence. Offline."""

import collections
import csv
import plistlib
import re
import statistics
import tempfile
from pathlib import Path

import model_report as models
import overlap_report as audit
from overlap_benchmark import command, grade, supports_protocol

version = plistlib.loads((audit.DATA.parents[1] / "Info.plist").read_bytes())["CFBundleShortVersionString"]
assert all(supports_protocol(version, batch) for batch in range(1, 21))
assert supports_protocol("0.4.0", 8) and not supports_protocol("0.4.0", 9)
assert not supports_protocol("unknown", 1) and not supports_protocol(version, 21)
assert not supports_protocol(version, 0)

raw = models.records("overlap")
rows = audit.read()
assert len(rows) == len(raw) == 141
assert collections.Counter(r["status"] for r in rows) == dict(
    hit=117, veto=9, rejected=7, interrupted=4, premature=3, miss=1
)
assert all(r["kind"] == "pause" for r in rows if r["status"] == "premature")
fast = audit.stats(audit.group(rows, "predict"))
assert [fast[k] for k in ("hits", "attempts", "under500", "under1000")] == [27, 28, 16, 26]
assert 375 < fast["p50"] < 376 and 865 < fast["p95"] < 866
pairs = audit.paired(rows)
diff = [b["voiced_to_send_ms"] - a["voiced_to_send_ms"] for a, b in pairs]
assert len(diff) == 12 and min(diff) > 0 and round(statistics.median(diff), 2) == 460.54
assert audit.stats(audit.group(rows, "two"))["hits"] == 13
assert audit.stats(audit.group(rows, "two"))["voiced_to_applied_ms"] == 434.021
assert audit.stats([r for r in rows if r["kind"] == "pause"])["p50"] is None
assert audit.stats([dict(status="hit", voiced_to_send_ms=500)])["under500"] == 0
with tempfile.TemporaryDirectory(prefix="emv-records-") as td:
    root = Path(td)
    path = root / "timing.csv"

    def refuse(trials):
        with path.open("w", newline="") as f:
            w = csv.DictWriter(f, fieldnames=list(raw[0]))
            w.writeheader()
            w.writerows(trials)
        try:
            audit.read(path)
        except ValueError:
            return
        raise AssertionError("unreliable evidence accepted")

    refuse([])
    refuse([raw[0], raw[0]])
    for field, value in [
        ("route", "preview"),
        ("pcm_sha256", "z" * 64),
        ("voiced_to_send_ms", ""),
        ("tail_to_receive_ms", "0"),
        ("model_end_from_final_ms", "NaN"),
        ("drafts", "3"),
        ("action", "点击 其他"),
        ("model_first_ms", "-1"),
        ("start_to_send_ms", "0"),
    ]:
        refuse([{**raw[0], field: value}])
    refuse([dict(next(r for r in raw if r["status"] == "veto"), voiced_to_send_ms="0")])
    two = next(r for r in raw if r["kind"] == "two" and r["status"] == "hit")
    refuse([dict(two, verified_filter="其他")])
    for r in rows:
        if r["status"] != "interrupted":
            assert grade(r, r, r["build"], "")["status"] == r["status"]
    for tag in ("11", "19", "20"):
        g = [r for r in rows if r["batch"] == tag]
        paths = [root / (str(i) + ".pcm") for i in range(len(g))]
        args = command(g, paths, root / "EMV.app", root)
        assert ("EMV_TEST_TWO_STEP=1" in args) == (tag == "19")
        assert ("--native-replay-live" in args) == (tag == "20")
        assert all(r["command"] not in str(args) for r in g)
assert sum(r["n"] for r in models.summary()) == 92 + 18 + 12 + 20 + 6 + 8 + 3 * 33 + 540
assert models.leads()["source-predict"]["over500"] == 61
assert len(models.records("guard-replay")) == 12
repos = models.records("skydive-repositories")
assert len({r["repo"] for r in repos}) == len(repos)
for r in repos:
    assert r["link"].startswith("https://github.com/" + r["repo"])
    assert all(v.lstrip()[:1] not in ["+", "=", "-", "@"] for v in r.values())
    if r["sha"]:
        assert re.fullmatch("[a-f0-9]{40}([a-f0-9]{24})?", r["sha"])
        assert "/" + r["sha"] in r["link"]
    else:
        assert r["category"] == "仅元数据"
print(
    "PASS 141 native attempts, 12 paired effects, malformed data checks, model cohorts and research index"
)
