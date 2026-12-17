"""Recompute the installed-app experiments without a desktop, secrets or network."""
import csv
import math
import re
import statistics
from collections import Counter, defaultdict
from pathlib import Path

REPO = Path(__file__).resolve().parents[1]
ROOT = REPO / "docs" / "data"
EDITOR_FIXTURES = REPO / "Tests" / "LiveVerification" / "editor.csv"
EDITOR_COMMANDS = {"select": "全选", "bottom": "回到底部", "top": "回到顶部"}
EDITOR_BATCHES = ("editone", "editlive")
EDITOR_OUTCOMES = ("verified-correct", "verified-wrong", "unchanged", "rejected")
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
        raise ValueError(f"Missing field or invalid columns in {path}")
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
        observed = status == "verified" or (batch in EDITOR_BATCHES and status == "unchanged")
        if observed or any(k in ms for k in DISPATCH):
            check(all(k in ms for k in DISPATCH), ref)
            check(abs(ms["voiced_to_send_ms"] - ms["asr_ms"] - ms["final_to_send_ms"]) < .002, ref)
            check(abs(ms["start_to_send_ms"] - ms["voiced_ms"] - ms["voiced_to_send_ms"]) < .002, ref)
        if observed:
            check(ms.get("voiced_to_observed_ms", -1) >= ms["voiced_to_send_ms"], ref)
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


def editor_trials(groups):
    """Pair each run to its original PCM, independently of ASR and dispatch."""
    fixtures = read(EDITOR_FIXTURES)
    originals = matrix(fixtures, EDITOR_COMMANDS)
    check(len(originals) == 9, "duplicate editor fixture")
    for fixture in fixtures:
        check(EDITOR_COMMANDS[fixture["role"]] == fixture["input"], "editor fixture command")
    trials = {}
    for name in EDITOR_BATCHES:
        rows = groups.get(name, [])
        check(matrix(rows, EDITOR_COMMANDS).keys() == originals.keys(), name)
        trials[name] = []
        previous = None
        for index, (row, fixture) in enumerate(zip(rows, fixtures)):
            ref = (name, index)
            check(row["index"] == str(index) and row["batch"] == name and not row["utility"], ref)
            check(all(row[k] == fixture[k] for k in ("role", "voice", "input", "pcm_sha256")), ref)
            status = row["status"]
            check(status in ("rejected", "unchanged", "verified") and row["route"], ref)
            selection = None
            outcome = status
            if status == "rejected":
                check(not any(row[k] for k in (*DISPATCH, "voiced_to_observed_ms")), ref)
            else:
                # WorkflowTrial verifies the AX range for the recognized shortcut.
                # The CSV retains this verdict, not independent raw CFRange values.
                text = row["transcript"].strip()
                selection = next((k for k, cmd in EDITOR_COMMANDS.items()
                                  if text in (cmd, cmd + "。", cmd + ".")), None)
                check(selection is not None, ref)
                command = EDITOR_COMMANDS[selection]
                check(row["route"] == f'desktop("{command}", app: nil, title: nil)', ref)
                if previous is not None:
                    check((status == "unchanged") == (selection == previous), ref)
                if status == "verified":
                    outcome = "verified-correct" if selection == fixture["role"] else "verified-wrong"
            previous = selection
            trials[name].append(dict(row, selection=selection, outcome=outcome))
    return trials


def report_editor(groups):
    trials = editor_trials(groups)
    for name, rows in trials.items():
        report(name, rows, lambda r: r["outcome"] == "verified-correct",
               ("asr_ms", *DISPATCH, "voiced_to_observed_ms"))
        counts = Counter(row["outcome"] for row in rows)
        print(" ", {k: counts[k] for k in EDITOR_OUTCOMES})
        for row in rows:
            print(f"  {row['index']} {row['voice']} {row['input']} → {row['transcript']} "
                  f"selection={row['selection'] or '-'} {row['outcome']}")
    gaps = [float(b["voiced_to_send_ms"]) - float(a["voiced_to_send_ms"])
            for a, b in zip(*(trials[name] for name in EDITOR_BATCHES))
            if a["outcome"] == b["outcome"] == "verified-correct"]
    delta = f"{statistics.median(gaps):+.3f} ms" if gaps else "n/a"
    print(f"Editor matched correct changes {len(gaps)}/9, median hands-free minus hold {delta}")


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
    report_editor(groups)


RANGE_COMMANDS = {"select": "全选", "docend": "跳到文档末尾", "docstart": "跳到文档开头"}
RANGE_FIXTURES = EDITOR_FIXTURES.with_name("ranges.csv")
N = len("\n".join(f"EMV keyboard verification / row {i}" for i in range(1, 97)))
GOALS = {"select": (0, N), "docend": (N, 0), "docstart": (0, 0)}


def range_trials(rows):
    """Grade a new TextEdit file against the requested selection, never the transcript."""
    originals = read(RANGE_FIXTURES)
    check(len(matrix(originals, RANGE_COMMANDS)) == 9, "range fixture identities")
    check(len(rows) == len(originals), "range row count")
    result, prior = [], None
    for i, (r, original) in enumerate(zip(rows, originals)):
        ref = ("ranges", i)
        check(r["index"] == str(i) and r["build"] == "0.6.3", ref)
        check(all(r[k] == v for k, v in original.items()), ref)
        check(RANGE_COMMANDS[r["role"]] == r["input"] and int(r["document_length"]) == N, ref)

        def selection(prefix):
            loc, length = r[prefix + "_location"], r[prefix + "_length"]
            if loc == length == "":
                return None
            check(loc.isdecimal() and length.isdecimal() and int(loc) + int(length) <= N, ref)
            return int(loc), int(length)

        before, after = selection("before"), selection("after")
        check(before is not None and (prior is None or before == prior), ref)
        status = r["status"]
        check(status in {"verified", "unchanged", "not-sent", "not-observed", "rejected", "no-final"}, ref)
        ms = {k: float(v) for k, v in r.items() if k.endswith("_ms") and v}
        check(all(math.isfinite(v) and v >= 0 for v in ms.values()), ref)
        check(0 < ms["voiced_ms"] <= ms["duration_ms"] <= 10000, ref)
        if status != "no-final":
            check(ms.get("asr_ms", 0) > 0 and r["transcript"] and r["route"], ref)
        sent = all(k in ms for k in DISPATCH)
        check(sent or not any(k in ms for k in DISPATCH), ref)
        if sent:
            check(abs(ms["asr_ms"] + ms["final_to_send_ms"] - ms["voiced_to_send_ms"]) < .002, ref)
            check(abs(ms["voiced_ms"] + ms["voiced_to_send_ms"] - ms["start_to_send_ms"]) < .002, ref)
        if "voiced_to_observed_ms" in ms:
            check(sent and ms["voiced_to_observed_ms"] >= ms["voiced_to_send_ms"], ref)
        outcome = status
        if status in {"rejected", "no-final"}:
            check(not sent and after is None, ref)
            prior = before
        else:
            prior = after
            check(after is not None, ref)
            if status in {"verified", "unchanged"}:
                check(sent and "voiced_to_observed_ms" in ms and after in GOALS.values(), ref)
                check((before == after) == (status == "unchanged"), ref)
                if status == "verified":
                    outcome = "verified-correct" if after == GOALS[r["role"]] else "verified-wrong"
        result.append(dict(r, outcome=outcome))
    return result


def report_ranges():
    rows = range_trials(read("desktop-06/ranges-063.csv"))
    report("TextEdit ranges 0.6.3", rows, lambda r: r["outcome"] == "verified-correct",
           ("asr_ms", *DISPATCH, "voiced_to_observed_ms"))
    print(" ", dict(Counter(r["outcome"] for r in rows)))


def installed_checks():
    """Separate late verification from the original balanced voice cohorts."""
    rows = read("desktop-06/native.csv")
    check(len(rows) == 3 and {r["voice"] for r in rows} == VOICES, "native voices")
    accepted = []
    for i, r in enumerate(rows):
        ref = ("native", i)
        check(r["index"] == str(i) and r["build"] == "0.6.1" and
              r["input"] == "帮我把计数器清零" and r["role"] == "count", ref)
        check(r["method"] == "deepseek" and r["strategy"] == "predict", ref)
        check(re.fullmatch("[a-f0-9]{64}", r["pcm_sha256"]), ref)
        ms = {k: float(v) for k, v in r.items() if k.endswith("_ms") and v}
        check(all(math.isfinite(v) and (v >= 0 or k.endswith("_from_final_ms"))
                  for k, v in ms.items()), ref)
        check(0 < ms["first_partial_ms"] <= ms["audio_ms"] + ms["asr_ms"], ref)
        check(r["route"] in {"AXPress", "rejected"} and 0 <= int(r["drafts"]) <= 2, ref)
        if "plan_ms" in ms:
            check(0 < ms["model_first_ms"] <= ms["plan_ms"], ref)
            check(abs(ms["model_end_from_final_ms"] - ms["model_start_from_final_ms"]
                      - ms["plan_ms"]) < .002, ref)
        if r["route"] == "AXPress":
            check(r["action"] == "点击 重置" and r["text"].rstrip("。") == r["input"], ref)
            check(ms["send_to_receive_ms"] > 0 and ms["plan_wait_ms"] <= ms["final_to_send_ms"], ref)
            check(abs(ms["audio_ms"] + ms["asr_ms"] + ms["final_to_send_ms"]
                      - ms["start_to_send_ms"]) < .002, ref)
            check(0 <= ms["start_to_send_ms"] - ms["voiced_to_send_ms"] <= ms["audio_ms"], ref)
            accepted.append(r)
        else:
            check(not any(r[k] for k in (*DISPATCH, "send_to_receive_ms", "tail_to_draw_ms")), ref)
    print("Cross-process fixture reset receipts", len(accepted), "/", len(rows))
    for build, role, prompt, text, result in (
        ("0.6.2", "math", "二十三加四十八等于多少", "23+48等于多少？", "23+48=71"),
        ("0.6.3", "short063", "六加七", "6+7。", "13"),
    ):
        label = f"Installed {build} answer smoke"
        run = read("desktop-06/answer-" + build.replace(".", "") + ".csv")
        check(len(run) == 1, label)
        r = run[0]
        check(r["index"] == "0" and r["build"] == build and r["role"] == role
              and r["voice"] == "Tingting" and r["input"] == prompt and r["transcript"] == text
              and r["route"] == "answer" and r["status"] == "answered"
              and re.fullmatch("[a-f0-9]{64}", r["pcm_sha256"])
              and r["answer"].replace(" ", "").strip("。") == result, label)
        ms = {k: float(v) for k, v in r.items() if k.endswith("_ms")}
        check(all(math.isfinite(v) and v > 0 for v in ms.values()), label)
        check(ms["voiced_ms"] <= ms["duration_ms"]
              and ms["model_first_ms"] <= ms["model_total_ms"]
              and ms["asr_ms"] + ms["model_first_ms"] <= ms["voiced_to_reply_ms"] + .002, label)
        print(label, ms["voiced_to_reply_ms"], "ms")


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
    report_ranges()
    installed_checks()
    cloud()
