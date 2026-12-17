"""Fail closed when a paired replay is partial, reordered or inconsistent."""
import csv
import unittest
from pathlib import Path

from report import decode


class ReplayChecks(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with Path(__file__).with_name("measurements.csv").open(newline="") as source:
            cls.rows = list(csv.DictReader(source))

    def test_outcomes(self):
        data = decode(self.rows)
        self.assertEqual({k: sum(r["correct"] for r in v) for k, v in data.items()},
                         {"full": 450, "ax": 360, "mixed": 420, "strict": 450, "scoped": 450})
        for k in ("full", "strict", "scoped"):
            self.assertEqual(sum(r["sent"] for r in data[k]), 120)

    def test_no_dropped_or_swapped_trials(self):
        for rows in [self.rows[1:], self.rows + self.rows[:1], self.rows[:2][::-1] + self.rows[2:]]:
            with self.assertRaises(ValueError):
                decode(rows)

    def test_failures_are_part_of_the_score(self):
        for index, changes in [
            (0, {"correct": "0"}), (0, {"receipt": "0"}), (0, {"control_send_ms": ""}),
            (0, {"trial": "01"}), (0, {"control_receive_ms": "0"}), (1, {"reads": "1"}),
            (2, {"label_passes": "0"}), (3, {"prefetch_ms": "1"}),
            (4, {"final_tree_ms": "NaN"}), (4, {"decision_ms": "-1"}),
            (20, {"control_send_ms": "0"}), (29, {"sent": "0", "receipt": "0", "correct": "1"}),
            (35, {"correct": "1"}), (36, {"expected_press": "1"})]:
            with self.subTest(index=index, changes=changes), self.assertRaises(ValueError):
                rows = self.rows.copy()
                rows[index] = {**rows[index], **changes}
                decode(rows)


if __name__ == "__main__":
    unittest.main()
