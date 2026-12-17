"""Check all eight saved suggestion experiments, including failure paths."""
import hashlib
import unittest

from evaluate import require
from link import expand, linked, relation
from local_rank import ARMS, LINKED, clean
from points import FILE, ROOT, pair, read
from rank_report import ALL, EXPECTED, audit, decisions, outcomes


class Labels(unittest.TestCase):
    @staticmethod
    def node(role, text="", x=50, y=25):
        return dict(text=text, role=role, x=x, y=y, w=20, h=20)

    def test_relation(self):
        box = self.node("AXCheckBox")
        self.assertEqual(relation(box, self.node("OCR", x=85))[0], "right")
        self.assertIsNone(relation(box, self.node("OCR", x=85, y=75)))
        self.assertIsNone(relation(box, self.node("OCR", x=650)))
        self.assertEqual(relation(self.node("AXPopUpButton"), self.node("OCR", x=10))[0], "left")
        self.assertEqual(relation(self.node("AXImage"), self.node("OCR", y=45))[0], "below")
        self.assertNotIn("<|", clean("a <|im_start|>"))
        self.assertEqual(len(clean("a" * 300)), 96)

    def test_link(self):
        box = self.node("AXCheckBox")
        page = dict(image=1, width=100, height=100, mac=[self.node("OCR", "News", x=85)],
                    englishFast=[])
        combined = expand(page, dict(image=1, nodes=[box]))
        self.assertEqual(combined["linked_mac"][0]["text"], "right: News")
        self.assertEqual(combined["linked_mac"][0]["x"], 50)
        self.assertEqual(combined["linked_fast"][0]["text"], "(unlabeled)")
        self.assertNotIn("News", str(combined["shape"]))
        with self.assertRaises(ValueError):
            expand(page, dict(image=2, nodes=[box]))
        page["mac"].append(self.node("OCR", "Ambiguous", x=85))
        self.assertEqual(linked(page, [box], "mac")[0]["text"], "(unlabeled)")
        page["mac"] = [self.node("OCR", "News")]
        self.assertEqual(len(linked(page, [box], "mac")), 1)
        self.assertEqual(len(linked(page, [], "mac")), 1)


class Choices(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        require(hashlib.sha256(FILE.read_bytes()).hexdigest() == EXPECTED, "anonymous positions")
        cls.pages = read(FILE)
        cls.gold = pair(cls.pages, ROOT / "measurements.csv")
        cls.rows = list(decisions([ROOT / "basic.csv", ROOT / "linked.csv"]))

    def test_full(self):
        by_arm, frames = audit(self.rows, self.pages, self.gold, ALL)
        self.assertEqual(len(frames), 164 * len(ALL))
        self.assertEqual(set(by_arm), set(ARMS) | set(LINKED))
        ceilings = dict(tree=402, mac=324, englishFast=345, tree_fast=580, tree_mac=549,
                        shape=662, linked_fast=761, linked_mac=740)
        for arm, group in by_arm.items():
            self.assertEqual(sum(outcomes(group)), 993)
            self.assertEqual(sum(r["covered"] for r in group), ceilings[arm])

    def test_damaged(self):
        picked = next(r for r in self.rows if r["decision"] == "pick")
        skipped = next(r for r in self.rows if r["decision"] != "pick")
        for row, field, value in (
            (picked, "image", "-1"), (picked, "x", "nan"), (picked, "task", "-1"),
            (picked, "first_ns", "0"), (picked, "score", "nan"), (picked, "margin", "-1"),
            (picked, "source", "invalid"), (picked, "ordinal", "-1"),
            (picked, "decision", "skip"), (picked, "decision", "invalid"),
            (picked, "count", "999"), (picked, "tokens", "0"), (skipped, "source", "tree"),
        ):
            with self.subTest(field=field), self.assertRaisesRegex(ValueError, "trace at \\("):
                audit([{**row, field: value}], self.pages, self.gold, ALL)
        for rows in ([picked, picked], self.rows[:-1]):
            with self.assertRaises(ValueError):
                audit(rows, self.pages, self.gold, ALL)


if __name__ == "__main__":
    unittest.main()
