"""Validate admission order, cancelled reads and partial transport measurements without subprocesses."""
import csv
from pathlib import Path
import runpy
import unittest

ROOT = Path(__file__).resolve().parent
queue = runpy.run_path(str(ROOT / "queue_delay.py"))
verify = queue["verify"]


class QueueTest(unittest.TestCase):
    def setUp(self):
        with (ROOT / "queue-samples.csv").open(newline="") as file:
            self.rows = list(csv.DictReader(file))

    def test_repeat(self):
        verify(self.rows)
        with (ROOT / "queue-repeat.csv").open(newline="") as file:
            repeat = list(csv.DictReader(file))
        verify(repeat)
        self.assertNotEqual(self.rows, repeat)
        self.assertEqual(sum(int(row["completed"]) for row in repeat), 60)
        self.assertEqual(sum(int(row["cancelled"]) for row in repeat), 60)

    def test_reject_invalid_receipts(self):
        for rows in (self.rows[1:], self.rows+[self.rows[0]], list(reversed(self.rows))):
            with self.assertRaises(ValueError):
                verify(rows)
        for key, value in (("admit_to_submit_ns", "0"), ("submit_to_reply_ns", "0"),
                           ("admit_to_both_ns", "1"), ("completed", "0"), ("cancelled", "1"),
                           ("observation_ms", "145"), ("turn", "10"), ("raw", "ignored"),
                           ("submit_to_reply_ns", "inf"), ("submit_to_reply_ns", "-1")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                verify([self.rows[0], {**self.rows[1], key: value}, *self.rows[2:]])
        for i in (2, 3):
            with self.assertRaises(ValueError):
                verify([*self.rows[:i], {**self.rows[i], "cancelled": "0"}, *self.rows[i+1:]])


if __name__ == "__main__":
    unittest.main()
