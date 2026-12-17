"""Offline regression tests for the paired TextEdit evidence and timing denominator."""
import contextlib
import io
import unittest
from collections import Counter

import desktop_report as audit
import named_editor_report as named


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
