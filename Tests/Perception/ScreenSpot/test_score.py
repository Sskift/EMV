"""Offline tests. No benchmark images are needed to check the recorded predictions."""
import csv
from collections import Counter
from pathlib import Path
import unittest

from score import check, inside


class Recorded(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with Path(__file__).with_name("measurements.csv").open(newline="") as stream:
            cls.rows = list(csv.DictReader(stream))

    def test_mac_outcomes(self):
        group = check(self.rows)
        for mode, expected in (("mac", (61, 29, 57)), ("englishFast", (62, 22, 63))):
            scores = Counter(r["ranked"] for r in group
                             if r["platform"] == "macos" and r["mode"] == mode)
            self.assertEqual(tuple(scores[k] for k in ("hit", "miss", "skip")), expected)

    def test_box_edges(self):
        box = dict(x=3, y=9, w=5, h=7)
        self.assertTrue(inside((3, 9), box))
        self.assertTrue(inside((8, 16), box))
        self.assertFalse(inside((8.1, 16), box))
        self.assertFalse(inside((8, 16.1), box))

    def test_invalid_records(self):
        for column, value in [
            ("task", "42"), ("kind", "unknown"), ("image", "-1"), ("mode", "englishFast"),
            ("match_ns", "-1"), ("decode_ns", "0"), ("vision_ns", "0"), ("failed", "5"),
            ("ranked_y", "nan"), ("strict_y", "90000"), ("words_x", "-1"), ("covered", "4"),
        ]:
            with self.subTest(column=column), self.assertRaises(ValueError):
                check([{**self.rows[0], column: value}] + self.rows[1:])
        with self.assertRaises(ValueError):
            check(self.rows[2:])
        with self.assertRaises(ValueError):
            check([{**r, "platform": "altered"} for r in self.rows])


if __name__ == "__main__":
    unittest.main()
