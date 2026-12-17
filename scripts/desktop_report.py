"""Recompute the installed-app experiments without a desktop, secrets or network."""
import csv
import math
import re
import statistics
from collections import Counter, defaultdict
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1] / "docs" / "data"
UTILITIES = {
    "clock": "com.apple.clock", "clock2": "com.apple.clock",
    "calc": "com.apple.calculator", "calculator": "com.apple.calculator",
    "dict": "com.apple.Dictionary", "dict2": "com.apple.Dictionary",
}
VOICES = {"Tingting", "Eddy", "Meijia"}
QA = {"math", "color", "geo", "explain", "mac", "qclose"}
PAIRS = (("utilwarm2", "utilpair"), ("utilpairlive", "utillive"))
DISPATCH = ("final_to_send_ms", "voiced_to_send_ms", "start_to_send_ms")
RESPONSE = ("model_first_ms", "model_total_ms", "voiced_to_reply_ms")


def read(path):
    with (ROOT / path).open(encoding="utf-8", newline="") as source:
        rows = list(csv.DictReader(source))
    if not rows or any(None in row or None in row.values() for row in rows):
        raise ValueError("Missing field or invalid columns in " + path)
    return rows


def check(ok, row):
    if not ok:
        raise ValueError("Invalid result at " + str(row))


def validate_voice(rows):
    groups = defaultdict(list)
    identity = {}
    for row in rows:
        batch = row["batch"]
        ref = (batch, row["index"])
        check(int(row["index"]) == len(groups[batch]), ref)
        groups[batch].append(row)
        check(row["build"] == ("0.6.0" if batch in {"cases6", "cases6b", "verify6", "voices1"}
                               else "0.6.1"), ref)
        check(row["voice"] in VOICES and row["input"] and row["transcript"], ref)
        digest = row["pcm_sha256"]
        check(re.fullmatch("[a-f0-9]{64}", digest), ref)
        meta = (row["voice"], row["input"], row["duration_ms"], row["voiced_ms"])
        check(identity.setdefault(digest, meta) == meta, ref)
        ms = {k: float(v) for k, v in row.items() if k.endswith("_ms") and v}
        check(all(math.isfinite(value) and value >= 0 for value in ms.values()), ref)
        check(0 < ms["voiced_ms"] <= ms["duration_ms"] <= 10000 and ms["asr_ms"] > 0, ref)
        check(ms["first_partial_ms"] <= ms["voiced_ms"] + ms["asr_ms"] + 0.002, ref)
        status = row["status"]
        check(status in {"verified", "not-sent", "rejected", "classified", "answered",
                         "unchanged", "not-observed"}, ref)
        if row["utility"]:
            check(UTILITIES.get(row["role"]) == row["utility"], ref)
        if status == "verified" and row["role"] in UTILITIES:
            check(row["utility"] and "WindowOperation.activate" in row["route"], ref)
        if status == "verified" or any(k in ms for k in DISPATCH):
            check(abs(ms["voiced_to_send_ms"] - ms["asr_ms"] - ms["final_to_send_ms"]) < .002, ref)
            check(abs(ms["start_to_send_ms"] - ms["voiced_ms"] - ms["voiced_to_send_ms"]) < .002, ref)
        if status == "verified":
            check(ms["voiced_to_observed_ms"] >= ms["voiced_to_send_ms"], ref)
        if status in {"answered", "rejected", "classified"}:
            check(not any(k in ms for k in DISPATCH) and not row["utility"], ref)
        if status == "answered":
            check(row["role"] in QA and row["route"] == "answer" and row["answer"].strip(), ref)
            check(ms["model_first_ms"] <= ms["model_total_ms"], ref)
            check(ms["voiced_to_reply_ms"] + .002 >= ms["asr_ms"] + ms["model_first_ms"], ref)
        else:
            check(not row["answer"] and not any(k in ms for k in RESPONSE), ref)
    return groups


def report(label, rows, success, columns):
    valid = [r for r in rows if success(r)] if success else rows
    print(f"{label}  {len(valid)}/{len(rows)}" if success else f"{label}  n={len(rows)}")
    for name in columns:
        data = sorted(float(r[name]) for r in valid if r[name])
        if not data:
            continue
        p50 = statistics.median(data)
        p95 = data[math.ceil(.95 * len(data)) - 1]
        print(f"  {name:<24} n={len(data):2d}  median {p50:8.2f}  p95 {p95:8.2f}"
              f"  <500 ms {sum(x < 500 for x in data)}")


def matrix(rows, roles):
    expected = Counter((v, role) for v in VOICES for role in roles)
    check(Counter((r["voice"], r["role"]) for r in rows) == expected, "unbalanced fixtures")
    return {r["pcm_sha256"]: r for r in rows}


def voice():
    groups = validate_voice(read("desktop-06/voice.csv"))
    paired = []
    for left, right in PAIRS:
        runs = groups[left] + groups[right]
        paired.append(matrix(runs, UTILITIES))
        check(len(paired[-1]) == 18, "duplicate PCM")
    key, live = paired
    check(key.keys() == live.keys(), "inconsistent audio between modes")
    for label, trial in [("Hold", list(key.values())), ("Hands-free", list(live.values())),
                         ("Cold initial", groups["utilfirst"]), ("Cold retest", groups["utilcold"]),
                         ("Warm preflight", groups["utilwarm"])]:
        if len(trial) < 18:
            check(len(trial) == 3 and len({r["utility"] for r in trial}) == 3, label)
        report(label, trial, lambda r: r["status"] == "verified",
               ("asr_ms", *DISPATCH, "voiced_to_observed_ms"))
        print(" ", dict(Counter(r["status"] for r in trial)))
    joint = [k for k in key if key[k]["status"] == live[k]["status"] == "verified"]
    gaps = [float(live[k]["voiced_to_send_ms"]) - float(key[k]["voiced_to_send_ms"]) for k in joint]
    print(f"Matched successes {len(joint)}/18, median per-pair difference {statistics.median(gaps):.2f} ms")
    questions = groups["answers061"]
    matrix(questions, QA)
    report("Voice answers", questions, lambda r: r["status"] == "answered", ("asr_ms", *RESPONSE))
    repeat = groups["snap061"]
    matrix(repeat, ["voiceChrome"])
    check(all(r["status"] == "classified" for r in repeat), "classify only")
    print("Chrome target", sum('closeAll, app: Optional("Chrome")' in r["route"] for r in repeat), "/ 3")
    for name in ("editone", "editlive"):
        if name in groups:
            matrix(groups[name], ["select", "bottom", "top"])
            report(name, groups[name], lambda r: r["status"] == "verified",
                   ("asr_ms", *DISPATCH, "voiced_to_observed_ms"))


def cloud():
    rows = read("desktop-06/cloud.csv")
    check([int(r["id"]) for r in rows] == list(range(1, 39)), "missing live requests")
    for row in rows:
        ref = row["id"]
        first, total = float(row["first_ms"]), float(row["total_ms"])
        check(math.isfinite(total) and 0 < first <= total, ref)
        if row["kind"] == "answer":
            check(row["answer"] and not row["clicked"] and int(row["updates"]) >= 1, ref)
        else:
            check(row["ok"] in ("True", "False") and int(row["count"]) > 0, ref)
            check(0 < int(row["clicked"]) <= int(row["count"]) and row["review"] == "True"
                  if row["clicked"] else row["ok"] == "False", ref)
            if row["plan_ms"]:
                check(first <= float(row["plan_ms"]) <= total, ref)
            if row["ok"] == "True":
                check(row["clicked"] and not row["error"] and row["plan_ms"], ref)
    answers, trials = rows[:6], rows[6:]
    check(all(r["kind"] == "answer" for r in answers), "wrong task order")
    report("Text answers", answers, lambda r: not r["error"], ("first_ms", "total_ms"))
    tasks = ("click-button", "click-link", "click-tab", "click-dialog-2")
    expected = {(t, str(i)) for t in tasks for i in range(1064, 1072)}
    check({(r["kind"], r["seed"]) for r in trials} == expected, "missing task or seed")
    local = {(r["task"], r["seed"]): r for r in read("miniwob/validation.csv")
             if r["input"] == "production"}
    report("Forced planner (timings include failures)", trials, None,
           ("first_ms", "plan_ms", "total_ms"))
    pairs = Counter()
    for row in trials:
        key = (row["kind"], row["seed"])
        original = local[key]
        check(int(original["controls"]) == int(row["count"]), key)
        passed = original["raw_reward"] == "1" and original["forced"] == "0" and not original["error"]
        pairs[passed, row["ok"] == "True"] += 1
    print("Same MiniWoB++ task/seed pairs (local, planner)", dict(pairs))
    print("Planner rewards", dict(Counter(r["kind"] for r in trials if r["ok"] == "True")))


if __name__ == "__main__":
    voice()
    cloud()
