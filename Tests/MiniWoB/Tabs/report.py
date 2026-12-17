"""Audit click-tab-2 receipts. Raw MiniWoB reward, not a voice or desktop test."""
import argparse
from collections import Counter, defaultdict
import csv
import hashlib
import json
import math
from pathlib import Path
import statistics

MODES = ("delayed", "immediate", "notified", "ready")
CASES = ("original", "later", "paint", "replaced", "stuck")
EXTRA = ("kind", "requests", "applied", "pending", "early")
COLUMNS = ("seed", "strategy", "tabs", "reads", "switches", "signals", "links", "approval", "reason",
           "raw", "forced", "firstRequest", "linkRequest", "end")
RECEIPTS = Path(__file__).resolve().parents[3] / "docs/data/miniwob"
SAVED = {k: RECEIPTS / ("tabs.csv" if k == "original" else f"tabs-{k}.csv") for k in CASES}
CHECKSUMS = {
    "original": "88dd86b6c588b2cd5b15e628dbc750b9ab2305e50735f903ef72bcdcc5c60073",
    "later": "b02348adc1a19416072a4328435f9c2b20720f59c9593c5e193cbe02921d07c4",
    "paint": "89886f1e7768fd2f599953c71926398f19922ab1842dbd833ae296b0753a5c9f",
    "replaced": "fc78c53acf3cd2cadf948ec8391be81a31c00cb96616a46fcedf1c6ffc0b4dcd",
    "stuck": "dd21992a0c2a4e648485c889f5dbcb85073b24ae1478be1308ab58a09889c9e7",
}


def fields(kind):
    return COLUMNS if kind == "original" else COLUMNS + EXTRA


def require(check, message):
    if not check:
        raise ValueError(f"Invalid tab trial {message}")


def source(path, kind):
    if path == SAVED[kind]:
        require(hashlib.sha256(path.read_bytes()).hexdigest() == CHECKSUMS[kind], "archive hash")
    with path.open(newline="", encoding="utf-8") as f:
        if path.suffix == ".ndjson":
            for line in f:
                row = json.loads(line)
                if kind != "original":
                    change = row.pop("change")
                    require(set(change) == set(EXTRA) and not set(change) & set(row), "injection")
                    row.update(change)
                require(set(row) <= set(fields(kind)) and type(row["forced"]) is bool, "schema")
                row["forced"] = int(row["forced"])
                yield row
        else:
            reader = csv.DictReader(f)
            require(tuple(reader.fieldnames) == fields(kind), "header")
            for row in reader:
                require(None not in row and None not in row.values(), "column count")
                yield row


def validate(rows, count, kind="original"):
    require(1 <= count <= 192 and len(rows) == count * len(MODES), "incomplete run")
    groups = defaultdict(list)
    for i, item in enumerate(rows):
        seed, position = divmod(i, len(MODES))
        tag = (1000 + seed, MODES[(seed + position) % len(MODES)])
        r = item.copy()
        for k in ("seed", "tabs", "reads", "switches", "signals", "links", "approval", "forced"):
            require(str(r[k]).isdigit(), (tag, k))
            r[k] = int(r[k])
        require((r["seed"], r["strategy"]) == tag, tag)
        require(2 <= r["tabs"] <= 4 and 0 <= r["switches"] < r["tabs"], tag)
        require(r["links"] in (0, 1) and r["links"] <= r["approval"] <= 1, tag)
        require(r["forced"] in (0, 1), tag)
        code, signals = r["reason"], r["signals"]
        require(code in {"none", "duplicate", "changed-group", "ambiguous-group", "unknown-selection",
                         "changed-control", "changed-hit", "lost-selection", "wrong-panel", "wrong-tab",
                         "no-receipt", "unsupported", "invalid-label", "repeated-tab", "not-visible",
                         "no-transition", "signal-timeout"}, tag)
        expect = r["switches"] if r["strategy"] in ("notified", "ready") else 0
        if code == "signal-timeout":
            require(expect > 0, tag)
            expect -= 1
        require(signals == expect and 1 <= r["reads"] <= r["tabs"] * 2, tag)
        r["raw"] = float(r["raw"])
        require(r["raw"] in (-1, 0, 1), tag)
        if code == "none":
            require(r["links"] == 1 and not r["forced"] and r["raw"] != 0, tag)
            require(r["reads"] == 2 * (1 + r["switches"]), tag)
        else:
            require(not r["links"] and r["forced"] and r["raw"] == 0, tag)
            if code == "duplicate":
                require(r["reads"] == 1 + 2 * r["switches"] and r["approval"] == 0, tag)
        for k in ("firstRequest", "linkRequest", "end"):
            if r.get(k) in ("", None):
                r[k] = None
                continue
            r[k] = float(r[k])
            require(math.isfinite(r[k]) and r[k] > 0, tag)
        first, link, end = r["firstRequest"], r["linkRequest"], r["end"]
        require(end is not None and (first is None or first <= end), tag)
        if link is not None:
            require(first is not None and first <= link <= end, tag)
            require((first == link) == (r["switches"] == 0) and r["approval"] == 1, tag)
        if code in ("none", "duplicate"):
            require((link is not None) == bool(r["links"]), tag)
            require((first is not None) == bool(r["switches"] or r["links"]), tag)
        if kind != "original":
            require(r["kind"] == kind, tag)
            for k in EXTRA[1:]:
                require(str(r[k]).isdigit(), (tag, k))
                r[k] = int(r[k])
            changes = r["requests"]
            require(changes == r["switches"] and r["early"] <= changes, tag)
            require(r["pending"] <= changes, tag)
            require(r["applied"] + (r["pending"] if kind == "later" else 0) == changes, tag)
            if kind == "replaced":
                require(r["pending"] == 0, tag)
            if kind == "stuck":
                require(r["pending"] == changes, tag)
        groups[r["strategy"]].append(r)
    return groups


def stats(nums):
    values = sorted(nums)
    if not values:
        return "n/a"
    return f"{statistics.median(values):.2f}/{values[math.ceil(len(values)*.95)-1]:.2f}"


def won(r):
    return r["reason"] == "none" and r["raw"] == 1 and not r["forced"] and r["links"] == 1


def baseline(count):
    original = []
    for file in ("results", "validation", "third"):
        with (RECEIPTS / f"{file}.csv").open(newline="") as f:
            original += [row for row in csv.DictReader(f) if row["input"] == "production"
                         and row["task"] == "click-tab-2" and int(row["seed"]) < 1000 + count]
    require([int(r["seed"]) for r in original] == list(range(1000, 1000 + count)), "baseline seeds")
    print("Published single-view policy", sum(float(r["raw_reward"]) == 1 for r in original),
          "of", count, "unique initial views", len({r["surface_sha256"] for r in original}))


def report(groups, kind):
    paired = [i for i, trial in enumerate(zip(*(groups[m] for m in MODES)))
              if all(won(r) and r["switches"] for r in trial)
              and len({(r["tabs"], r["switches"]) for r in trial}) == 1]
    ms = ("firstRequest", "linkRequest", "end")
    print("P50/P95 ms from first observation start to", *ms)
    for mode, group in groups.items():
        ok = [r for r in group if won(r)]
        wrong = sum(bool(r["links"]) and not won(r) for r in group)
        print(mode, len(ok), "of", len(group), "wrong", wrong, "forced", sum(r["forced"] for r in group),
              "signals", sum(r["signals"] for r in group), "switches", sum(r["switches"] for r in group),
              "approvals", sum(r["approval"] for r in group), "results", dict(Counter(r["reason"] for r in group)))
        print(" successes by transitions", dict(Counter(r["switches"] for r in ok)))
        print(" all successes", *(stats(r[k] for r in ok) for k in ms))
        print(" paired transitions", len(paired), *(stats(group[i][k] for i in paired) for k in ms))
        if kind != "original":
            active = [r for r in group if r["requests"]]
            print(" exposed", len(active), "won", sum(won(r) for r in active), "early episodes",
                  sum(bool(r["early"]) for r in active), "early actions", sum(r["early"] for r in active),
                  "end", stats(r["end"] for r in active))
    for a, b in (("delayed", "immediate"), ("delayed", "notified"), ("immediate", "notified"),
                 ("delayed", "ready"), ("immediate", "ready")):
        delta = [groups[a][i]["linkRequest"] - groups[b][i]["linkRequest"] for i in paired]
        print(" paired link request", a, "minus", b, stats(delta), "positive", sum(d > 0 for d in delta))


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("path", type=Path, nargs="?")
    parser.add_argument("--write", type=Path)
    parser.add_argument("--count", type=int)
    parser.add_argument("--kind", choices=CASES)
    args = parser.parse_args()
    if args.write and not args.path:
        parser.error("--write needs a single input")
    cases = [args.kind] if args.kind else ["original"] if args.path else CASES
    for case in cases:
        n = args.count if args.count is not None else 192 if case == "original" else 64
        rows = list(source(args.path or SAVED[case], case))
        groups = validate(rows, n, case)
        print(case)
        if case == "original":
            baseline(n)
        report(groups, case)
        if args.write:
            with args.write.open("x", newline="", encoding="utf-8") as f:
                writer = csv.DictWriter(f, fields(case), lineterminator="\n")
                writer.writeheader()
                writer.writerows(rows)


if __name__ == "__main__":
    main()
