#!/usr/bin/env python3
"""Offline reaggregation of the speech, planner, local model and draft timing experiments."""

import collections
import csv
import json
import math
import statistics

from overlap_report import DATA

NAMES = [
    ("ab-speech-ab", "asr_ms", "match"),
    ("ab-speech-tail", "asr_ms", "match"),
    ("ab-effort", "action_ms", "hit"),
    ("ab-wire", "action_ms", "hit"),
    ("ab-prompt", "action_ms", "hit"),
    ("ab-prefix", "action_ms", "hit"),
    ("ab-branch", "action_ms", "hit"),
    ("local-sense", "after_release_ms", "correct"),
    ("local-zip720", "after_release_ms", "correct"),
    ("local-small720", "after_release_ms", "correct"),
    ("local-weak", "plan_ms", "correct"),
    ("local-few", "plan_ms", "correct"),
]


def records(name):
    with (DATA / f"{name}.csv").open(encoding="utf-8") as f:
        data = list(csv.DictReader(f))
    if not data or any(None in d or None in d.values() for d in data):
        raise ValueError("Malformed " + name)
    return data


def med(g, field):
    values = [float(v[field]) for v in g if v.get(field, "") != ""]
    if not all(map(math.isfinite, values)):
        raise ValueError(field)
    return round(statistics.median(values), 4) if values else None


def summary():
    rows = []
    for name, metric, success in NAMES:
        groups = collections.defaultdict(list)
        for row in records(name):
            if row[success] not in ("0", "1") or not float(row[metric]) > 0:
                raise ValueError("invalid observation")
            groups[row.get("mode", "all")].append(row)
        for m, g in groups.items():
            result = dict(
                dataset=name,
                mode=m,
                n=len(g),
                metric=metric,
                correct=sum(int(r[success]) for r in g),
                p50=med(g, metric),
                first=med(g, "first_ms"),
                headroom=med(g, "headroom_ms"),
                unsafe=sum(int(r.get("unsafe", 0)) for r in g),
                negative=sum(r.get("expected") == "X" for r in g),
            )
            rows.append(result)
    return rows


def leads():
    rows = records("draft-lead")
    groups = collections.defaultdict(list)
    for r in rows:
        if not (0 <= int(r["drafts"]) <= 2 and float(r["lead_ms"]) >= 0):
            raise ValueError("invalid proposal")
        key = r["build"] + "-" + r["strategy"]
        groups[key].append(r)
    result = {}
    indices = {}
    timing = {k: records(k) for k in ("ab-speech-ab", "ab-speech-tail")}
    for label, g in groups.items():
        indices[label] = {(r["dataset"], r["row"]): r for r in g}
        if len(g) != len(indices[label]):
            raise ValueError("repeated timing trace")
        for r in g:
            ref = timing[r["dataset"]][int(r["row"]) - 1]
            if (
                r["mode"] != ref["mode"]
                or r["command"] != ref["command"]
                or ref["match"] != "1"
                or abs(float(r["start_from_tail_ms"]) + float(r["lead_ms"]) - float(ref["asr_ms"]))
                > 0.002
            ):
                raise ValueError("trace does not match recording")
    base = indices["source-predict"]
    subset = indices["plus-zip720-predict"].keys()
    if (
        indices["0.4.1-predict"].keys() != base.keys()
        or indices["source-exact"].keys() != base.keys()
        or indices["plus-small720-predict"].keys() != subset
        or not subset <= base.keys()
    ):
        raise ValueError("cohort drift")
    groups["matched-source"] = [base[k] for k in subset]
    for label, g in groups.items():
        result[label] = dict(
            n=len(g),
            vocabulary=len({r["command"] for r in g}),
            compatible=sum(r["source"] != "final" for r in g),
            drafts=sum(int(r["drafts"]) for r in g),
            p50=med(g, "lead_ms"),
            over500=sum(float(r["lead_ms"]) >= 500 for r in g),
        )
    return result


if __name__ == "__main__":
    for row in summary():
        print(
            row["dataset"],
            row["mode"],
            f"{row['correct']}/{row['n']}",
            row["metric"],
            row["p50"],
            "unsafe",
            row["unsafe"],
        )
    print("Median headroom (56 ASR trials)", med(records("ab-speech-ab"), "headroom_ms"))
    print(json.dumps(leads(), indent=2))
