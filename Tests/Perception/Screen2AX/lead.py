"""Replay the model prefix and complete decision only, relative to a final query.

Each task is an independent query about its own image. Its window prefix may
start early. No query tokens are processed before finalization. Windows are
static images, not a time series. No speech, capture, OCR, AX, model loading,
queueing, cancellation, revalidation or dispatch costs are simulated here.
"""
import argparse
from collections import Counter, defaultdict
import hashlib

from evaluate import require, stats
from points import FILE, ROOT, pair, read
from rank_report import ALL, EXPECTED, audit, decisions

MS = 1_000_000
LEADS = (0, 300, 600, 1000, 1500, None)  # None means the prefix is already complete.
DEADLINES = (100, 500)
COUNTS = ("covered", "hit", "wrong", "skip", "late")


def load():
    files = [ROOT / "basic.csv", ROOT / "linked.csv"]
    digests = [
        "dec94bccc2a2b8fd9a43828bed70b9e63a2560455b28f2cdfef010b52ade28ef",
        "0b03dbd628139c33221ad80917ccf01fe89acf25b09e53594f708a3e51ad90d4",
    ]
    for path, expected in zip(files + [FILE], digests + [EXPECTED]):
        require(hashlib.sha256(path.read_bytes()).hexdigest() == expected, path.name)
    pages = read(FILE)
    gold = pair(pages, ROOT / "measurements.csv")
    return audit(decisions(files), pages, gold, ALL)


def wait_ns(row, lead_ms):
    # A fully prepared prefix cannot reduce the final decision time. The
    # measured decision includes validating the output and restoring the cache.
    require(lead_ms is None or lead_ms >= 0, "negative lead")
    remaining = 0 if lead_ms is None else max(0, row["setup"] - lead_ms * MS)
    return remaining + row["decision"]


def required_leads(group, deadline_ms):
    """Minimum advance in ns, only for eventual hits feasible at this deadline."""
    limit = deadline_ms * MS
    return [max(0, r["setup"] + r["decision"] - limit) for r in group
            if r["outcome"] == "hit" and r["decision"] <= limit]


def replay(group, lead_ms, deadline_ms):
    """Count tasks within each image. A late skip is late, not a timely skip."""
    by_image = defaultdict(Counter)
    for task, r in enumerate(group):
        require(r["task"] == task, "missing or misaligned task")
        counts = by_image[r["image"]]
        if wait_ns(r, lead_ms) <= deadline_ms * MS:
            counts["covered"] += r["covered"]
            counts[r["outcome"]] += 1
        else:
            counts["late"] += 1
    return by_image


def totals(by_image):
    return Counter({k: sum(c[k] for c in by_image.values()) for k in COUNTS})


def sensitivity(cold, valid, k):
    """Exactly k window prefixes remain valid, whether finished or in progress.

    Discard an invalid prefix at finalization. Rebuild on the current target
    (same saved task, full setup). No prior point is reused. The mean assumes
    a uniformly selected k-window subset. Bounds put the k valid windows at
    the smallest/largest observed gains, not a prediction or a routing rule.
    """
    n = len(cold)
    require(n and cold.keys() == valid.keys() and 0 <= k <= n, "window subset")
    old, new = totals(cold), totals(valid)
    mean = {s: ((n - k) * old[s] + k * new[s]) / n for s in COUNTS}
    gain = sorted(valid[i]["hit"] - cold[i]["hit"] for i in cold)
    require(gain[0] >= 0, "negative cache gain")
    return mean, old["hit"] + sum(gain[:k]), old["hit"] + sum(gain[n - k:])


def report(groups, frames, arms, mixtures=False):
    print("Offline model time only. Each query starts at finalization. No desktop actions.")
    print("Each image is a window. prep = prefixes complete at finalization.")
    print("all_cov = tasks with a target among candidates, due_cov = those with a timely decision.")
    print("hit + wrong + skip (including invalid) + late = tasks. hit_img = images with any timely hit.")
    print("Invalid window: rebuild at finalization (lead 0). warm = already prepared.")
    if mixtures:
        print("Uniform k valid images: expected counts, min/max timely hits over all k-image subsets.")
        print("arm lead_ms deadline_ms k images due_cov hit wrong skip late min_hit max_hit")
    else:
        print("arm lead_ms deadline_ms prep images all_cov due_cov hit wrong skip late hit_img")
    for arm in arms:
        group = groups[arm]
        setup = [pref for (name, _), (_, pref, _) in frames.items() if name == arm]
        for deadline in DEADLINES:
            cold = replay(group, 0, deadline)
            require(len(setup) == len(cold), "image count")
            for lead in LEADS:
                label = lead if lead is not None else "warm"
                valid = replay(group, lead, deadline)
                n = len(valid)
                if mixtures:
                    for k in (0, n // 4, n // 2, 3 * n // 4, n):
                        mean, low, high = sensitivity(cold, valid, k)
                        print(arm, label, deadline, k, n, *(f"{mean[s]:.2f}" for s in COUNTS), low, high)
                else:
                    complete = sum(lead is None or p <= lead * MS for p in setup)
                    result = totals(valid)
                    print(arm, label, deadline, complete, n, sum(r["covered"] for r in group),
                          *(result[k] for k in COUNTS), sum(c["hit"] > 0 for c in valid.values()))
    if not mixtures:
        print("arm deadline_ms feasible_hits eventual_hits required_lead_ms_P50/P95_for_feasible_hits")
        for arm in arms:
            for d in DEADLINES:
                group = groups[arm]
                leads = required_leads(group, d)
                print(arm, d, len(leads), sum(r["outcome"] == "hit" for r in group),
                      stats(leads) if leads else "n/a")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--arm", choices=ALL, action="append", help="Repeat to restrict displayed arms")
    parser.add_argument("--sensitivity", action="store_true", help="Vary valid windows from 0 to 164")
    args = parser.parse_args()
    report(*load(), args.arm or ALL, args.sensitivity)
