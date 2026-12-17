"""Exercise model-only lead-time replay on synthetic boundaries and saved choices."""
from itertools import combinations
import unittest

from lead import ALL, COUNTS, DEADLINES, LEADS, MS, load, replay, required_leads
from lead import sensitivity, totals, wait_ns
from rank_report import outcomes


def sample(i, image, setup, decision, result="hit"):
    return dict(task=i, image=image, setup=setup, decision=decision, first=1,
                outcome=result, covered=result == "hit")


class Boundaries(unittest.TestCase):
    def test_deadline_and_final_query(self):
        # Same window, three independent queries. One extra ns changes the verdict.
        group = [sample(0, 7, 350 * MS, 50 * MS),
                 sample(1, 7, 350 * MS, 50 * MS + 1),
                 sample(2, 7, 350 * MS, 100 * MS + 1),
                 sample(3, 8, 300 * MS, 40 * MS, "wrong"),
                 sample(4, 8, 300 * MS, 20 * MS, "skip")]
        self.assertEqual(wait_ns(group[0], 0), 400 * MS)
        self.assertEqual(wait_ns(group[0], 300), 100 * MS)
        self.assertEqual(wait_ns(group[0], 1500), 50 * MS)
        self.assertEqual(wait_ns(group[2], None), 100 * MS + 1)
        self.assertEqual(required_leads(group, 100), [300 * MS, 300 * MS + 1])
        self.assertEqual(totals(replay(group, 300, 100)),
                         dict(covered=1, hit=1, wrong=1, skip=1, late=2))
        self.assertEqual(totals(replay(group, None, 100))["late"], 1)
        with self.assertRaises(ValueError):
            replay(group[::-1], 0, 100)
        with self.assertRaises(ValueError):
            wait_ns(group[0], -1)

    def test_whole_windows(self):
        # Six queries but only three opportunities to reuse a window.
        group = [sample(i, image, (500 if image else 20) * MS, 20 * MS)
                 for i, image in enumerate((0, 1, 1, 1, 2, 2))]
        cold, valid = (replay(group, lead, 100) for lead in (0, 600))
        for k in range(4):
            subsets = [totals({i: valid[i] if i in keep else cold[i] for i in cold})
                       for keep in combinations(cold, k)]
            mean, low, high = sensitivity(cold, valid, k)
            for field in COUNTS:
                self.assertAlmostEqual(mean[field], sum(s[field] for s in subsets) / len(subsets))
            self.assertEqual(low, min(s["hit"] for s in subsets))
            self.assertEqual(high, max(s["hit"] for s in subsets))
        with self.assertRaises(ValueError):
            sensitivity(cold, valid, 4)
        with self.assertRaises(ValueError):
            sensitivity(cold, {0: valid[0]}, 1)


class Saved(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.groups, cls.frames = load()

    def test_all_arms(self):
        self.assertEqual(set(self.groups), set(ALL))
        self.assertEqual(len(self.frames), 8 * 164)
        for arm, group in self.groups.items():
            self.assertEqual([r["task"] for r in group], list(range(993)))
            for deadline in DEADLINES:
                leads = required_leads(group, deadline)
                previous = None
                for lead in LEADS:
                    result = replay(group, lead, deadline)
                    self.assertEqual(set(result), set(range(164)))
                    c = totals(result)
                    self.assertEqual(c["hit"] + c["wrong"] + c["skip"] + c["late"], 993)
                    self.assertEqual(c["hit"], sum(lead is None or x <= lead * MS for x in leads))
                    self.assertLessEqual(c["hit"], c["covered"])
                    if previous is not None:
                        for key in ("covered", "hit", "wrong", "skip"):
                            self.assertGreaterEqual(c[key], previous[key], (arm, deadline, lead))
                        self.assertLessEqual(c["late"], previous["late"])
                    previous = c
                if deadline == 500:
                    self.assertEqual((c["hit"], c["wrong"], c["skip"]), outcomes(group))
                    self.assertEqual(c["late"], 0)

    def test_observed_cases(self):
        for arm, d, counts in (
                ("tree_fast", 100, (0, 66, 186, 276, 321, 344)),
                ("tree_fast", 500, (106, 223, 277, 318, 334, 345)),
                ("linked_fast", 100, (0, 48, 134, 237, 278, 345)),
                ("linked_fast", 500, (78, 166, 238, 269, 309, 347))):
            self.assertEqual(tuple(totals(replay(self.groups[arm], lead, d))["hit"]
                                   for lead in LEADS), counts)
        cold, valid = (replay(self.groups["tree_fast"], lead, 500) for lead in (0, 1000))
        self.assertEqual(totals(valid), dict(covered=506, hit=318, wrong=387, skip=160, late=128))
        self.assertEqual(sum(c["hit"] > 0 for c in valid.values()), 113)
        mean, low, high = sensitivity(cold, valid, 82)
        self.assertEqual((mean["hit"], low, high), (212, 106, 318))


if __name__ == "__main__":
    unittest.main()
