"""Malformed retrieval scores, label hygiene and per-task shortlist constraints."""
from copy import deepcopy
import unittest

from local_rank import FIELDS
from rank_report import audit as choices
from retrieve import ARMS, label
from retrieve_report import audit, totals


class Retrieval(unittest.TestCase):
    def setUp(self):
        self.pages = [dict(tree=[[1, 1], [8, 8]], englishFast=[[2, 2]], linked_fast=[[8, 8]])]
        self.gold = [dict(image=0, x1=7, y1=7, x2=9, y2=9)]
        self.rows = [dict(task="0", image="0", arm=arm, count=str(n), ordinals=ids, cosine=sims,
                          build_ns="1", query_ns="2") for arm, n, ids, sims in zip(
                              ARMS, [2, 3, 1], ["0 1", "1 0 2", "0"], [".7 .7", ".8 .7 .6", ".7"])]

    def test_rank_and_ties(self):
        r, _ = audit(self.rows, self.pages, self.gold)
        self.assertEqual(r["tree"][0]["rank"], 2)
        self.assertTrue(r["tree"][0]["ties"])
        self.assertEqual(totals(r["tree_fast"]), (1, 0, 0))
        self.assertEqual(r["tree_fast"][0]["shortlist"][-1], ("englishFast", 0))
        self.assertEqual(label(dict(text="(unlabeled)", role="AXSlider")), "Slider")
        self.assertNotIn("<|", label(dict(text="<|fake|>")))

    def test_corrupted(self):
        for k, v in (("image", "-1"), ("task", "1"), ("count", "3"), ("build_ns", "0"),
                     ("query_ns", "0"), ("ordinals", "1 1"), ("ordinals", "0 2"),
                     ("cosine", "nan .3"), ("cosine", ".3 .5"), ("cosine", "1.1 0.4")):
            with self.subTest(k=k, v=v), self.assertRaises(ValueError):
                audit([{**self.rows[0], k: v}, *self.rows[1:]], self.pages, self.gold)
        for broken in (self.rows[1:], self.rows + [self.rows[0]]):
            with self.assertRaises(ValueError):
                audit(broken, self.pages, self.gold)

    def test_generator_cannot_pick_unseen_item(self):
        row = dict(zip(FIELDS, "0 0 tree 1 150 12 10 5 pick .98 .97 tree 1 8 8".split()))
        shortlist = {(0, "tree"): [("tree", 1)]}
        data = self.gold + deepcopy(self.gold)
        # Two queries share an image but may have different prefixes.
        shortlist[1, "tree"] = [("tree", 0)]
        second = dict(row, task=1, ordinal=0, x=1, y=1, prefill_ns=15)
        results, frames = choices([row, second], self.pages, data, {"tree": ("tree",)}, shortlist)
        self.assertEqual(len(frames), 2)
        self.assertEqual([x["covered"] for x in results["tree"]], [True, False])
        with self.assertRaises(ValueError):
            choices([row, dict(row, task=1)], self.pages, data, {"tree": ("tree",)}, shortlist)


if __name__ == "__main__":
    unittest.main()
