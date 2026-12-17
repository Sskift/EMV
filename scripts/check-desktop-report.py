"""Offline regression tests for the paired TextEdit evidence and timing denominator."""
import contextlib
import io
import unittest
from collections import Counter

import desktop_report as audit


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


if __name__ == "__main__":
    unittest.main()
