"""Audit a MiniWoB++ run or the public CSV. The runner only accepts local synthetic tasks."""
import argparse
import csv
import hashlib
import itertools
import json
from collections import Counter
from pathlib import Path

TASKS = (
    "click-button", "click-link", "click-tab", "click-option", "click-checkboxes",
    "click-button-sequence", "click-dialog-2", "click-checkboxes-soft", "click-tab-2",
)
MODES = ("original", "single", "production", "literal")
FIELDS = (
    "task", "seed", "input", "instruction", "surface_sha256", "controls", "steps",
    "desktop", "click_ids", "simulated_reviews", "skipped", "forced", "raw_reward", "reward", "error",
)


def export(row):
    view = [row["instruction"], row["controls"]]
    digest = hashlib.sha256(json.dumps(view, sort_keys=True).encode()).hexdigest()
    if row["input"] in ("original", "single") and row["commands"] != [row["instruction"]]:
        raise ValueError("Original text was altered")
    score = row["score"]
    return dict(
        task=row["task"], seed=str(row["seed"]), input=row["input"],
        instruction=row["instruction"], surface_sha256=digest, controls=str(len(row["controls"])),
        desktop=str(int(row["desktop"])) if row["input"] == "production" else "",
        steps=str(len(row["commands"])), click_ids="|".join(map(str, row["clicks"])),
        simulated_reviews="|".join(map(str, row["simulatedReviews"])),
        skipped="|".join(map(str, row["skipped"])),
        forced=str(int(score["forced"])), raw_reward=str(score["raw"]), reward=str(score["reward"]),
        error=row.get("error", ""),
    )


def indices(column):
    return [int(i) for i in column.split("|")] if column else []


def passed(row):
    return row["forced"] == "0" and not row["error"] and float(row["raw_reward"]) == 1


def validate(rows, seeds, first=1000):
    if not (1 <= seeds <= 1000 and 0 <= first <= 999999):
        raise ValueError("Invalid number of seeds")
    keys = [(r["task"], int(r["seed"]), r["input"]) for r in rows]
    if keys != list(itertools.product(TASKS, range(first, first + seeds), MODES)):
        raise ValueError("Unpaired, incomplete, duplicate or out-of-order episodes")
    views = {}
    for row, (task, seed, mode) in zip(rows, keys):
        view = row["surface_sha256"], row["instruction"], row["controls"]
        if (not view[1] or len(view[0]) != 64 or len(bytes.fromhex(view[0])) != 32
                or view != views.setdefault((task, seed), view)):
            raise ValueError("Missing or unpaired surface")
        raw, reward = float(row["raw_reward"]), float(row["reward"])
        forced, steps = row["forced"], int(row["steps"])
        ids = indices(row["click_ids"])
        reviews, skipped = indices(row["simulated_reviews"]), indices(row["skipped"])
        sent = len(ids) + len(skipped)
        if (len(set(reviews + skipped)) != len(reviews) + len(skipped)
                or any(not 1 <= i <= sent for i in reviews + skipped)
                or (mode == "production" and (row["desktop"] not in ("0", "1")
                    or (row["desktop"] == "0" and (sent or row["error"] != "not-desktop"))))
                or (mode != "production" and (row["desktop"] or skipped))):
            raise ValueError("Invalid dispatch, review or skip trace")
        if not (-1 <= raw <= 1 and min(raw, 0) <= reward <= max(raw, 0)):
            raise ValueError("Invalid score")
        if forced not in ("0", "1") or (forced == "1" and (raw or reward)):
            raise ValueError("Invalid forced stop")
        if (steps < 1 or steps > {"production": 5, "literal": 7}.get(mode, 1) or sent > steps
                or int(row["controls"]) < 0 or any(not 1 <= i <= int(row["controls"]) for i in ids)
                or (not row["error"] and sent != steps) or (passed(row) and not ids)):
            raise ValueError("Inconsistent click trace")


def report(rows):
    for mode in MODES:
        group = [r for r in rows if r["input"] == mode]
        unique = {}
        for r in group:
            unique.setdefault((r["task"], r["surface_sha256"]), r)
        groups = [("all", group), ("unique views", list(unique.values()))]
        first = min(int(r["seed"]) for r in group)
        last = max(int(r["seed"]) for r in group)
        if last - first >= 32:
            size = 32 if last - first < 64 else 64
            for start in range(first, last + 1, size):
                end = min(last, start + size - 1)
                groups.append((f"{start}–{end}", [r for r in group if start <= int(r["seed"]) <= end]))
        for name, part in groups:
            if not part:
                continue
            passed_count = sum(map(passed, part))
            clicks = sum(len(indices(r["click_ids"])) for r in part)
            reviews = sum(len(indices(r["simulated_reviews"])) for r in part)
            unassisted = sum(passed(r) and not r["simulated_reviews"] for r in part)
            forced = sum(int(r["forced"]) for r in part)
            print(f"{mode} {name}: {passed_count}/{len(part)} ({passed_count/len(part):.1%}), "
                  f"{clicks} clicks, {forced} early stops, {reviews} simulated approvals, "
                  f"{unassisted} solved without approval")
        print("  errors", dict(Counter(r["error"] for r in group if r["error"])))
    for task in TASKS:
        values = [sum(passed(r) for r in rows if r["task"] == task and r["input"] == mode) for mode in MODES]
        print(task, dict(zip(MODES, values)))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("csv", type=Path, nargs="+", help="Consecutive equal-size batches")
    parser.add_argument("--from-run", type=Path)
    parser.add_argument("--seeds", type=int, default=64)
    parser.add_argument("--first-seed", type=int, default=1000)
    args = parser.parse_args()
    if args.from_run:
        if len(args.csv) != 1:
            parser.error("One output required per run")
        with args.from_run.open(encoding="utf-8") as stream:
            rows = [export(json.loads(line)) for line in stream]
        validate(rows, args.seeds, args.first_seed)
        with args.csv[0].open("x", encoding="utf-8", newline="") as stream:
            writer = csv.DictWriter(stream, fieldnames=FIELDS, lineterminator="\n")
            writer.writeheader()
            writer.writerows(rows)
    else:
        rows = []
        for batch, path in enumerate(args.csv):
            with path.open(encoding="utf-8", newline="") as stream:
                part = list(csv.DictReader(stream))
            validate(part, args.seeds, args.first_seed + batch * args.seeds)
            rows.extend(part)
    report(rows)


if __name__ == "__main__":
    main()
