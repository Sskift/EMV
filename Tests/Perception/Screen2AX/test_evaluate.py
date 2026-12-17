"""No downloads, windows or models needed to check the saved diagnostic."""
from collections import Counter
import csv
from pathlib import Path
import unittest

from evaluate import audit, pick, inside


class Paired(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        with Path(__file__).with_name("measurements.csv").open(newline="") as stream:
            cls.rows = list(csv.DictReader(stream))

    def test_outcomes(self):
        groups, frames = audit(self.rows)
        self.assertEqual(len(frames), 3 * 164)
        for mode, expected in (
            ("tree", (165, 107, 721)), ("mac", (160, 221, 612)),
            ("englishFast", (144, 254, 595)), ("tree_then_mac", (227, 262, 504)),
            ("tree_then_fast", (234, 275, 484)), ("agreement", (42, 7, 944)),
        ):
            counts = Counter(groups[mode])
            self.assertEqual(tuple(counts[k] for k in ("hit", "miss", "skip")), expected)

    def test_choices(self):
        for tree, mac, fast, agreement in [
            (None, None, None, None), ((4, 9), None, (5, 9), None),
            (None, (21, 9), (12, 3), None), ((3, 2), (9, 8), None, (3, 2)),
            ((3, 2), (9, 8.1), None, None),
        ]:
            choices = pick(dict(tree=tree, mac=mac, englishFast=fast))
            self.assertEqual(choices["tree_then_mac"], tree or mac)
            self.assertEqual(choices["fast_then_tree"], fast or tree)
            self.assertEqual(choices["agreement"], agreement)
        rect = dict(x1=1, x2=7, y1=2, y2=8)
        self.assertTrue(inside((7, 8), rect))
        self.assertFalse(inside((8, 8), rect))

    def test_bad_record(self):
        for key, val in [
            ("digest", "other"), ("image", "12"), ("source", "1"), ("x2", "-1"),
            ("tree_count", "161"), ("tree_error", "1"), ("tree_read_ns", "1"),
            ("englishFast_match_ns", "0"), ("decode_ns", "0"), ("mac_x", "not-a-number"),
            ("tree_covered", "-1"), ("tree_y", "NaN"), ("unknown", "0"),
        ]:
            with self.subTest(key=key), self.assertRaises(ValueError):
                audit([{**self.rows[0], key: val}] + self.rows[1:])
        with self.assertRaises(ValueError):
            audit(self.rows[:-1])


if __name__ == "__main__":
    unittest.main()
