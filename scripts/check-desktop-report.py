"""Offline regression tests for the paired TextEdit evidence and timing denominator."""
import contextlib
import io
import json
import unittest
from collections import Counter

import desktop_report as audit
import front_report as front
import named_editor_report as named
import panel_report as panel
import prefetch_report as prefetch
import selection_report
import window_receipts as receipt


class SelectionRefresh(unittest.TestCase):
    def test_require_pairs_and_both_schedules(self):
        raw = selection_report.SOURCE.read_text().splitlines()
        self.assertEqual(len(selection_report.read(raw)), 24)
        for rows in (raw[1:], raw[:-1], raw + [raw[1]], raw[:1] + [raw[2], raw[1]] + raw[3:]):
            with self.assertRaises(ValueError):
                selection_report.read(rows)
        for row in ("1,0,1,0,225", "1,0,3,3,219", "1,0,3,3,nan", "1,0,3,3,inf", raw[2]):
            with self.assertRaises(ValueError):
                selection_report.read(raw[:1] + [row] + raw[2:])


class TargetReceipts(unittest.TestCase):
    def test_pair_callbacks_are_not_approvals(self):
        observations = receipt.pairs()
        self.assertEqual([x[1] for x in observations], [2, 1, 2, 2])
        self.assertEqual([x[2] for x in observations], [96848, 30338401, 74641, 139516])
        self.assertEqual(receipt.diagnostic(), 6)
        log = b"start,0,0\nsun,1,6\narchive,2,11\ngrace_end,2,3000011\n"
        self.assertEqual(receipt.journal(log, "sun"), (5, 3000000))
        with self.assertRaises(ValueError):
            receipt.journal(log, "archive")
        for bad in (log[:-1], log + b"\n", log + log, log.replace(b"sun", b"archive"),
                    log.replace(b",1,", b",2,"), log.replace(b"6\n", b"16\n"),
                    log.replace(b"3000011", b"3000010"), log.replace(b",11", b",=11"),
                    log.replace(b"grace_end", b"exit"), log.replace(b",6", b",6,ignored")):
            with self.subTest(log=bad), self.assertRaises(ValueError):
                receipt.journal(bad, "sun")

    def test_reissuing_never_counts_as_first_attempt(self):
        rows = audit.read("desktop-06/dashboard-068.csv")
        observed = receipt.dashboard(rows)
        self.assertEqual(observed["switch"].count(None), 2)
        self.assertEqual(observed["front"], [(0, 77, 282), (0, 98, 228)])
        self.assertEqual(len(observed["document"]), 4)
        for index, key, value in [(0, "first_ms", "100"), (12, "last_ms", "102"),
                                  (7, "switch_ms", "180"), (1, "observed", "fourteen"),
                                  (6, "switch_ms", ""), (1, "last_ms", "77")]:
            copy = [row.copy() for row in rows]
            copy[index][key] = value
            with self.subTest(field=key), self.assertRaises(ValueError):
                receipt.dashboard(copy)


class EditorTests(unittest.TestCase):
    def setUp(self):
        self.rows = [r for r in audit.read("desktop-06/voice.csv") if r["batch"] in audit.EDITOR_BATCHES]

    def trials(self, rows):
        return audit.editor_trials(audit.validate_voice(rows))

    def test_original_target_and_selected_range(self):
        pairs = self.trials(self.rows)
        for name, expected in [("editone", 6), ("editlive", 7)]:
            rows = pairs[name]
            with self.subTest(name=name):
                counts = Counter(row["outcome"] for row in rows)
                self.assertEqual([counts[k] for k in audit.EDITOR_OUTCOMES], [expected, 1, 1, 7 - expected])
                self.assertEqual(rows[4]["role"], "bottom")
                self.assertEqual(rows[4]["selection"], "top")
                self.assertEqual(rows[4]["outcome"], "verified-wrong")
                self.assertEqual(rows[5]["outcome"], "unchanged")
        self.assertIsNone(pairs["editone"][7]["selection"])

    def test_only_correct_changes_contribute_to_latency(self):
        result = io.StringIO()
        with contextlib.redirect_stdout(result):
            audit.report_editor(audit.validate_voice(self.rows))
        lines = [" ".join(line.split()) for line in result.getvalue().splitlines()]
        self.assertIn("voiced_to_send_ms n= 6 median 373.66 p95 538.24 <500 ms 5", lines)
        self.assertIn("voiced_to_send_ms n= 7 median 702.17 p95 706.42 <500 ms 0", lines)
        self.assertIn("voiced_to_observed_ms n= 6 median 412.64 p95 546.45 <500 ms 5", lines)
        self.assertIn("voiced_to_observed_ms n= 7 median 1088.47 p95 1101.53 <500 ms 0", lines)
        self.assertIn("Editor matched correct changes 6/9, median hands-free minus hold +324.584 ms", lines)

    def test_corrupt_evidence_is_rejected(self):
        for batch in audit.EDITOR_BATCHES:
            with self.subTest(missing=batch), self.assertRaises(ValueError):
                self.trials([r for r in self.rows if r["batch"] != batch])
        with self.assertRaises(ValueError):
            self.trials(self.rows[:-1])
        for index, key, value in [
            (0, "pcm_sha256", "a" * 64), (1, "input", "回到顶部"), (1, "role", "top"),
            (2, "voice", "Eddy"), (3, "index", "4"), (4, "transcript", "回到底部。"),
            (4, "route", self.rows[1]["route"]), (4, "status", "unchanged"),
            (5, "status", "verified"), (5, "voiced_to_observed_ms", ""),
            (5, "start_to_send_ms", ""), (7, "voiced_to_observed_ms", "500"),
            (8, "voiced_to_observed_ms", "1"), (8, "status", "not-observed"),
        ]:
            with self.subTest(index=index, key=key), self.assertRaises(ValueError):
                rows = [r.copy() for r in self.rows]
                rows[index][key] = value
                self.trials(rows)

    def test_agreeing_runs_cannot_redefine_original_pcm(self):
        rows = [dict(row, pcm_sha256="a" * 64) if row["index"] == "0" else row for row in self.rows]
        with self.assertRaises(ValueError):
            self.trials(rows)

    def test_wrong_selection_is_not_specific_to_eddy(self):
        rows = [row.copy() for row in self.rows]
        rows[0].update(transcript="回到顶部。", route=rows[2]["route"])
        rows[9].update(transcript="回到顶部。", route=rows[2]["route"])
        for trial in self.trials(rows).values():
            self.assertEqual(trial[0]["outcome"], "verified-wrong")


class RangeTests(unittest.TestCase):
    def setUp(self):
        # Construct unit-test records in memory. Never write them to the measured CSVs.
        self.rows = []
        before = (0, 0)
        for i, r in enumerate(audit.read(audit.RANGE_FIXTURES)):
            after = audit.GOALS[r["role"]]
            self.rows.append(dict(
                r, index=str(i), build="0.6.3", status="verified", transcript=r["input"],
                route="test", before_location=str(before[0]), before_length=str(before[1]),
                after_location=str(after[0]), after_length=str(after[1]), document_length=str(audit.N),
                asr_ms="350", duration_ms="1050", voiced_ms="1000", final_to_send_ms="10",
                voiced_to_send_ms="360", start_to_send_ms="1360", voiced_to_observed_ms="400"))
            before = after

    def test_direction_uses_observation(self):
        self.assertTrue(all(r["outcome"] == "verified-correct" for r in audit.range_trials(self.rows)))
        self.rows[1].update(after_location="0", after_length="0")
        self.rows[2].update(before_location="0", before_length="0", status="unchanged")
        results = audit.range_trials(self.rows)
        self.assertEqual(results[1]["outcome"], "verified-wrong")
        self.assertEqual(results[2]["outcome"], "unchanged")

    def test_no_dispatch_is_not_a_success(self):
        self.rows[-1].update(status="rejected", after_location="", after_length="",
                             voiced_to_observed_ms="", **{k: "" for k in audit.DISPATCH})
        results = audit.range_trials(self.rows)
        self.assertEqual(len(results), 9)
        self.assertEqual(results[-1]["outcome"], "rejected")

    def test_inconsistent_offsets_and_missing_rows(self):
        for field, v in [("before_location", "-1"), ("after_length", "1"),
                         ("before_length", "0"), ("document_length", "40"), ("role", "docstart"),
                         ("pcm_sha256", "00"), ("voiced_to_send_ms", "NaN"),
                         ("voiced_to_observed_ms", "100"), ("start_to_send_ms", "")]:
            with self.subTest(field=field), self.assertRaises(ValueError):
                rows = [r.copy() for r in self.rows]
                rows[1][field] = v
                audit.range_trials(rows)
        with self.assertRaises(ValueError):
            audit.range_trials(self.rows[:-1])



class NamedTests(unittest.TestCase):
    def setUp(self):
        self.rows = []
        prior = (0, 0)
        for i, key in enumerate(named.KEYS):
            goal = audit.GOALS[key]
            warm = bool(i % 2)
            self.rows.append(dict(index=i, prepare=warm, reused=warm, lead_ms=300 if warm else 0,
                                  verified=True, document_length=audit.N, before_location=prior[0],
                                  before_length=prior[1], after_location=goal[0], after_length=goal[1],
                                  final_to_switch_ms=7, final_to_key_ms=10 if warm else 12,
                                  final_to_range_ms=20))
            prior = goal

    def traced(self):
        return [dict(r, panel_enabled=True, prewarmed=True, panel_setup_ms=125 if i == 0 else 0,
                     milestones_ms=dict(zip(named.STAGES, [1, 2, 3, 6, 7.5, 8, 8.5, 9, 10])),
                     focus_reads=dict(front=1, focus=1, both=1, snapshots=1, transient=0,
                                      main_only=0, missing=0))
                for i, r in enumerate(self.rows)]

    def test_complete_ordered_milestones(self):
        rows = self.traced()
        named.verify(rows)
        named.verify([dict(r, prewarmed=False, panel_enabled=False, panel_setup_ms=0) for r in rows])
        data = rows[0]["milestones_ms"]
        for k, v in (("feedback", 6.25), ("lookup", False), ("focused", 6.9),
                     ("preflight", 7.1), ("dispatch", 12.5), ("dispatch", float("nan")),
                     ("dispatch", float("inf")), ("raw_label", "text"), ("proof", -0.1)):
            with self.subTest(field=k), self.assertRaises(ValueError):
                named.verify([dict(rows[0], milestones_ms={**data, k: v}), *rows[1:]])
        for i, k, v in ((0, "panel_enabled", False), (0, "prewarmed", 1), (1, "prewarmed", False),
                        (1, "panel_setup_ms", 1), (0, "panel_setup_ms", 0), (0, "milestones_ms", [])):
            with self.subTest(index=i, field=k), self.assertRaises(ValueError):
                named.verify([*rows[:i], {**rows[i], k: v}, *rows[i+1:]])
        for field in (*named.TRACE_FIELDS, "focus_reads"):
            with self.subTest(field=field), self.assertRaises(ValueError):
                named.verify([{k: v for k, v in rows[0].items() if k != field}, *rows[1:]])
        with self.assertRaises(ValueError):
            named.verify([self.rows[0], *rows[1:]])

    def test_partial_milestones_do_not_manufacture_success(self):
        row = self.traced()[0]
        keys = named.TRACE_FIELDS | named.STOP_FIELDS | {"focus_reads"}
        fail = {**{k: v for k, v in row.items() if k in keys}, "verified": False, "stage": "key"}
        for i in range(len(named.STAGES) + 1):
            trail = {k: row["milestones_ms"][k] for k in named.STAGES[:i]}
            good = dict(fail, stage="window" if i < 5 else "key", milestones_ms=trail)
            named.verify([good], allow_stops=True)
            with self.assertRaises(ValueError):
                named.verify([dict(good, stage="key" if i < 5 else "window")], allow_stops=True)
        for bad in (dict(fail, milestones_ms={"selected": 2}), dict(fail, stage="range"),
                    dict(fail, focus_reads={**row["focus_reads"], "front": 0, "both": 0})):
            with self.assertRaises(ValueError):
                named.verify([bad], allow_stops=True)
        missed = dict(fail, stage="range", final_to_switch_ms=7, final_to_key_ms=12)
        named.verify([missed], allow_stops=True)
        named.verify([dict(missed, after_location=0, after_length=0)], allow_stops=True)
        for extra in ({"after_length": 0}, {"after_location": 0, "after_length": audit.N},
                      {"after_location": audit.N, "after_length": 1}, {"final_to_range_ms": 14}):
            with self.assertRaises(ValueError):
                named.verify([{**missed, **extra}], allow_stops=True)

    def test_prewarm_evidence_and_denominators(self):
        runs = panel.read_runs()
        self.assertEqual(len(runs), 12)
        groups = panel.groups(runs)
        self.assertEqual([len(rows) for rows in groups.values()], [6, 6, 24, 36])
        self.assertEqual(sum(r["reused"] for r in groups["draft"]), 34)
        self.assertTrue(all(r["verified"] for rows in groups.values() for r in rows))
        pairs = panel.paired(runs)
        self.assertEqual([len(items) for items in pairs.values()], [6, 12, 18])
        drafts = panel.same_goal(runs)
        self.assertEqual(len(drafts), 24)
        self.assertTrue(all(a["index"] > 0 and not a["prepare"] and b["prepare"]
                            and named.KEYS[a["index"]] == named.KEYS[b["index"]] for a, b in drafts))
        self.assertEqual(panel.stats(a[named.TIMES[1]] - b[named.TIMES[1]] for a, b in drafts)[0],
                         90.321)
        first = pairs["first"]
        self.assertTrue(all(not a["prewarmed"] and b["prewarmed"] for a, b in first))
        self.assertEqual([sum(a[k] > b[k] for a, b in first) for k in named.TIMES], [3, 4, 4])
        self.assertEqual(panel.stats(a[named.TIMES[1]] - b[named.TIMES[1]] for a, b in first)[0],
                         30.761)
        self.assertTrue(all(panel.split(a)["preflight"] > panel.split(b)["preflight"]
                            for a, b in first))
        self.assertEqual(panel.observation(runs),
                         {"notify": (1451, 862, 862, 29, 29), "poll": (1452, 865, 596, 29, 0)})
        for repeat in (False, True):
            samples = panel.hidden(repeat)
            self.assertEqual([len(g) for g in samples.values()], [10, 10])
        for data, arm in ((runs[40], True), (runs[41], False), (self.rows, False)):
            with self.assertRaises(ValueError):
                panel.arm(data, arm)
        late = list(runs[40])
        late[1] = dict(late[1], lead_ms=1)
        with self.assertRaises(ValueError):
            panel.arm(late, False)
        with self.assertRaises(ValueError):
            panel.paired({n: runs[n] for n in runs if n != 40})
        with self.assertRaises(ValueError):
            panel.split(dict(runs[40][2], verified=False))

    def test_include_cache_misses_and_pair_by_goal(self):
        self.rows[1]["reused"] = False
        result = io.StringIO()
        with contextlib.redirect_stdout(result):
            named.report([self.rows])
        self.assertIn("attempted prefetch verified 3 used 2", result.getvalue())
        self.assertIn("paired median saved final_to_key_ms 2 faster 3 of 3", result.getvalue())

    def test_interruption_is_not_a_receipt(self):
        first = dict(index=0, document_length=audit.N, lead_ms=0.003,
                     before_location=0, before_length=0, stage="key",
                     prepare=False, reused=False, verified=False)
        self.assertEqual(named.interrupted([first]), 1)
        for k, v in (("index", False), ("stage", "range"), ("lead_ms", float("inf")),
                     ("verified", True), ("before_length", -1), ("final_to_key_ms", 12)):
            with self.subTest(field=k), self.assertRaises(ValueError):
                named.interrupted([{**first, k: v}])
        with self.assertRaises(ValueError):
            named.interrupted([first, first])
        with self.assertRaises(ValueError):
            named.verify([first, *self.rows[1:]])

    def test_stopped_trials_preserve_their_own_denominator(self):
        first, second = [
            {**{k: v for k, v in row.items() if k in named.STOP_FIELDS},
             "verified": False, "stage": "window"}
            for row in self.rows[:2]
        ]
        run = [self.rows[0], second]
        result = io.StringIO()
        with contextlib.redirect_stdout(result):
            named.report_attempts([[first], run, self.rows])
        report = result.getvalue()
        for line in ("Complete batches 1 / 3", "verified / attempted: 7 / 9",
                     "stopped at window 2", "early draft True prefetch used 4 verified 3 / 4",
                     "select verified only 3", "docend verified only 2"):
            self.assertIn(line, report)
        self.assertNotIn("paired median", report)
        with self.assertRaises(ValueError):
            named.verify(run)
        for bad in ([], [self.rows[0]], [first, self.rows[1]], [*run, *self.rows[2:]],
                    [second], [*self.rows, second]):
            with self.subTest(length=len(bad)), self.assertRaises(ValueError):
                named.verify(bad, allow_stops=True)
        for field, v in (("stage", "range"), ("index", True), ("after_location", 1),
                         ("prepare", False), ("verified", 0), ("before_length", 4),
                         ("final_to_key_ms", 0), ("lead_ms", float("nan"))):
            with self.subTest(field=field), self.assertRaises(ValueError):
                named.verify([run[0], {**second, field: v}], allow_stops=True)

    def test_installed_window_and_keypad_evidence(self):
        # The first six stress batches failed in a window transition. A partial
        # batch must remain visible even when later attempts are successful.
        root = audit.ROOT / "desktop-06"
        runs = [[json.loads(s) for s in (root / "named-066" / f"{i:02d}.ndjson").read_bytes().splitlines()]
                for i in range(1, 19)]
        counts = [len(named.verify(run, allow_stops=True)) for run in runs]
        self.assertEqual(counts, [6 if i in (7, 13) else 1 if i == 5 else 2 for i in range(1, 19)])
        self.assertTrue(all(run[-1]["stage"] == "window" for run in runs if len(run) < 6))
        self.assertEqual(sum(r["verified"] for run in runs for r in run), 27)
        self.assertTrue(all(not r["reused"] for n in (7, 10, 11) for r in runs[n-1]))
        pads = [json.loads(s) for s in (root / "keypad-066.ndjson").read_bytes().splitlines()]
        self.assertEqual(len(pads), 4)
        for r in pads:
            self.assertTrue(all(type(v) is int for v in r.values()))
            for key in ("scan_us", "verify_us"):
                self.assertGreater(r.pop(key), 0)
            self.assertEqual(r, dict(controls=20, matches=1, same=1, complete=0, AXSubrole=4,
                                     initial_attributes=1, recheck_attributes=1))

    def test_passive_observer_timeline(self):
        root = audit.ROOT / "desktop-06" / "front-066"
        for index, n in [(16, 92), (17, 89), (18, 94)]:
            with contextlib.redirect_stdout(io.StringIO()):
                result = front.summarize(root, index)
            self.assertEqual(result["notify"][0], n)
            self.assertEqual(result["poll"][0], n)
            self.assertEqual(result["poll"][-1], 0)
            self.assertEqual(result["notify"][-1], result["notify"][-2])
            self.assertGreater(result["poll"][-2], 30)
        rows = (root / "16-poll.txt").read_text().splitlines()
        for bad in (rows[:-1], rows[::-1], ["42 note calc", *rows], [*rows, "nan read calc calc 1"]):
            with self.assertRaises(ValueError):
                front.parse(bad, False)

    def test_focus_requires_a_simultaneous_target_read(self):
        data = dict(front=1, focus=2, both=1, snapshots=3, transient=1, missing=0, main_only=1)
        rows = [dict(row, focus_reads=data) for row in self.rows]
        named.verify(rows)
        for k, v in (("front", 4), ("both", 0), ("focus", 3), ("main_only", -1),
                     ("transient", False), ("snapshots", 1), ("both", 2), ("title", "doc")):
            with self.subTest(key=k), self.assertRaises(ValueError):
                named.verify([dict(rows[0], focus_reads={**data, k: v}), *rows[1:]])
        stopped = {**{k: v for k, v in self.rows[0].items() if k in named.STOP_FIELDS},
                   "verified": False, "stage": "window",
                   "focus_reads": {**data, "front": 0, "both": 0}}
        named.verify([stopped], allow_stops=True)

    def test_only_isolated_empty_lookups_are_allowed(self):
        line = lambda t, n: f"{t} read editor editor {n}"
        trace = [line(20 * i, n) for i, n in enumerate([1, 2, 0, 2, 1])]
        self.assertEqual(front.parse(trace, False)[0][2][-1], 0)
        for bad in (trace[:-1], [*trace[:3], line(48, 0), *trace[3:]],
                    [*trace[:3], line(99, 2), line(120, 1)], [line(0, 1), line(25, 0), line(40, 1)]):
            with self.assertRaises(ValueError):
                front.parse(bad, False)
        events = [(100, "calc"), (220, "editor")]
        for mismatch in ([], events[:1], list(reversed(events))):
            with self.assertRaises(ValueError):
                front.compare_events(events, mismatch)

    def test_observer_and_installed_diagnostic_change_separately(self):
        folder = prefetch.DATA / "front-066-followup"
        followup = prefetch.DATA / "named-066-followup"
        passed = total = 0
        for n in range(19, 23):
            rows = named.verify([json.loads(s) for s in (followup / f"{n}.ndjson").read_text().splitlines()],
                                allow_stops=True)
            self.assertEqual(rows[-1]["stage"], "window")
            passed += sum(r["verified"] for r in rows)
            total += len(rows)
            with contextlib.redirect_stdout(io.StringIO()):
                summary = front.summarize(folder, n, controller=n > 19)
            self.assertEqual(summary["poll"][-1], 0)
            for arm in set(summary) - {"poll"}:
                self.assertEqual(summary[arm][1], summary[arm][2])
        self.assertEqual((passed, total), (6, 10))

    def test_matched_lead_comparison_stops_at_the_first_failure(self):
        spec = prefetch.settings()
        initial = {i: prefetch.batch("067", i, True) for i in range(23, 28)}
        paired = {i: prefetch.batch("067-paired", i, on) for i, on in spec.items()}
        runs = {**initial, **paired}
        rows = [r for run in runs.values() for r in run]
        self.assertEqual((len(rows), sum(r["verified"] for r in rows)), (99, 98))
        self.assertTrue(all(r["focus_reads"]["snapshots"] == r["focus_reads"]["both"] == 1
                            for r in rows))
        self.assertEqual(paired[31][-1]["stage"], "key")
        self.assertEqual([i for i, run in runs.items() if not run[-1]["verified"]], [31])
        self.assertEqual(prefetch.observations(runs), dict(
            poll=(2264, 1387, 940, 52, 0), notify=(2264, 1385, 1385, 52, 52)))
        comparisons = prefetch.matched(paired, spec)
        self.assertEqual([len(comparisons[x]) for x in [False, True]], [16, 16])
        self.assertTrue(all(not a["reused"] and b["reused"] for a, b in comparisons[True]))
        self.assertEqual([sum(a[k] > b[k] for a, b in comparisons[True]) for k in named.TIMES],
                         [15, 11, 13])
        with self.assertRaises(ValueError):
            prefetch.matched(paired, {**spec, 28: True})
        with self.assertRaises(ValueError):
            prefetch.batch("067-paired", 29, False)
        with self.assertRaises(ValueError):
            prefetch.matched({**paired, 28: paired[28][1:]}, spec)

    def test_require_complete_and_ordered_evidence(self):
        for k, v in (("reused", True), ("before_length", audit.N), ("after_location", 1),
                     ("after_length", 12), ("verified", False), ("index", True), ("lead_ms", -1),
                     ("document_length", 20), ("prepare", True), ("final_to_key_ms", 5),
                     ("final_to_range_ms", float("nan")), ("final_to_switch_ms", 0)):
            with self.subTest(field=k), self.assertRaises(ValueError):
                named.verify([{**self.rows[0], k: v}, *self.rows[1:]])
        with self.assertRaises(ValueError):
            named.verify(self.rows[1:])
        with self.assertRaises(ValueError):
            named.verify(self.rows[:2] + self.rows[:1] + self.rows[3:])


if __name__ == "__main__":
    unittest.main()
