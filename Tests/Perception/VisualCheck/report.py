"""Validate paired cases and summarize saved replay timings, Python 3.9+."""
import csv
import math
import statistics
import sys
from pathlib import Path

HERE = Path(__file__).resolve().parent
POLICIES = ("ax", "timing", "whole", "latest", "box", "padded")
GOOD = set("steady progress toast outsideScroll nearProgress hover insideProgress "
           "briefCover broadHint droppedOK oldOK reorderedOK remoteDot".split())
BAD = set("axSwap axModal moved newFace cover unreportedPixel briefRebind "
          "hiddenSwap afterLastFrame otherDestination droppedChange oldChange edgeWarning".split())
PAIRS = (("steady", "hiddenSwap"), ("steady", "afterLastFrame"), ("toast", "otherDestination"),
         ("briefCover", "briefRebind"), ("droppedOK", "droppedChange"), ("oldOK", "oldChange"))
COLUMNS = "seed scale case policy valid permit total_ns final_ns".split()


def require(condition, location):
    if not condition:
        raise ValueError(f"Invalid replay record {location}")


def read(path):
    table = {}
    with path.open(newline="") as stream:
        records = csv.DictReader(stream)
        require(records.fieldnames == COLUMNS, "header")
        for row in records:
            seed, name, mode = int(row["seed"]), row["case"], row["policy"]
            key = seed, name, mode
            require(key not in table and None not in row and None not in row.values(), key)
            require(seed in range(12) and name in GOOD | BAD and mode in POLICIES, key)
            require(int(row["scale"]) == 1 + seed % 2, key)
            require(row["valid"] == str(int(name in GOOD)) and row["permit"] in ("0", "1"), key)
            total, final = int(row["total_ns"]), int(row["final_ns"])
            # Two simulated AX flags may cost less than a single clock tick.
            require((mode == "ax" or total > 0) and 0 <= final <= total, key)
            table[key] = (row["permit"] == "1", total, final)
    require(len(table) == 12 * 26 * len(POLICIES), "missing case")
    for seed in range(12):
        for name in GOOD | BAD:
            ax, timing, whole, latest, box, padded = [
                table[seed, name, m][0] for m in POLICIES]
            require(ax == (name not in ("axSwap", "axModal")), (seed, name, "AX"))
            require(whole <= padded <= box <= timing <= ax, (seed, name, "containment"))
            require(padded <= latest <= timing, (seed, name, "history"))
        for a, b in PAIRS:
            for m in POLICIES:
                require(table[seed, a, m][0] == table[seed, b, m][0], (seed, a, b, m))
        # A missed dirty hint and a transient change must still revoke.
        require(not table[seed, "unreportedPixel", "box"][0], "missed pixel")
        require(not table[seed, "briefRebind", "padded"][0], "transient")
        require(table[seed, "progress", "padded"][0], "unrelated progress")
        require(not table[seed, "oldOK", "timing"][0], "idle pixel age")
        require(not table[seed, "droppedOK", "timing"][0], "sequence gap")
    return table


def times(ns):
    values = sorted(t / 1e3 for t in ns)
    return f"{statistics.median(values):.3f}/{values[math.ceil(.95 * len(values)) - 1]:.3f}"


def report(table):
    print("policy hit miss error stopped | total P50/P95 us | final P50/P95 us")
    for mode in POLICIES:
        rows = [(name, *r) for (_, name, m), r in table.items() if m == mode]
        hits = sum(permit and name in GOOD for name, permit, _, _ in rows)
        errors = sum(permit and name in BAD for name, permit, _, _ in rows)
        print(mode, hits, 12 * len(GOOD) - hits, errors, 12 * len(BAD) - errors,
              "|", times(r[2] for r in rows), "|", times(r[3] for r in rows))
    for other in POLICIES[:-1]:
        # Positive deltas mean fewer errors, or more valid permissions.
        avoided = restored = losses = new_errors = 0
        delta = []
        for (seed, name, m), (permit, elapsed, _) in table.items():
            if m != "padded":
                continue
            baseline, cost, _ = table[seed, name, other]
            avoided += name in BAD and baseline and not permit
            restored += name in GOOD and not baseline and permit
            losses += name in GOOD and baseline and not permit
            new_errors += name in BAD and not baseline and permit
            delta.append(elapsed - cost)
        print("padded vs", other, "errors prevented/introduced", avoided, new_errors,
              "valid recovered/lost", restored, losses, "paired cost delta us", times(delta))
    for name in sorted(GOOD | BAD):
        print(name, "valid" if name in GOOD else "invalid",
              *(sum(table[i, name, policy][0] for i in range(12)) for policy in POLICIES))


if __name__ == "__main__":
    report(read(Path(sys.argv[1]) if len(sys.argv) > 1 else HERE / "measurements.csv"))
