"""Check the saved cases and guard against scoring a stale or duplicate receipt."""
from copy import deepcopy
import unittest

from report import CASES, MODES, SAVED, source, validate, won


class Results(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        cls.saved = {k: list(source(SAVED[k], k)) for k in CASES}
        cls.runs = {k: validate(v, 192 if k == "original" else 64, k) for k, v in cls.saved.items()}

    def test_matching_seeds(self):
        base = self.runs["original"]
        for group in base.values():
            self.assertEqual(sum(won(row) for row in group), 189)
            self.assertEqual(sum(won(row) and bool(row["switches"]) for row in group), 139)
            for row, ref in zip(group, base["ready"]):
                for key in ("seed", "tabs", "switches", "links", "approval", "reason", "raw", "forced"):
                    self.assertEqual(row[key], ref[key])
                self.assertEqual(row["reason"], "none" if won(row) else "duplicate")

    def test_bounded_ready_path(self):
        base = self.runs["original"]["ready"]
        for kind in CASES[1:]:
            for mode, group in self.runs[kind].items():
                for row, original in zip(group, base):
                    self.assertEqual(row["seed"], original["seed"])
                    self.assertEqual(bool(row["requests"]), bool(original["switches"]))
                    self.assertGreaterEqual(row["raw"], 0)
                    if not row["requests"]:
                        self.assertEqual(row["reason"], original["reason"])
                        continue
                    if kind in ("replaced", "stuck"):
                        self.assertEqual(row["links"], 0)
                        self.assertTrue(row["forced"])
                    if mode != "ready":
                        continue
                    self.assertEqual(row["early"], 0)
                    if kind in ("later", "paint"):
                        self.assertEqual(row["switches"], original["switches"])
                        self.assertEqual(row["reason"], original["reason"])
                        self.assertEqual(row["pending"], 0)
                    else:
                        self.assertEqual(row["requests"], 1)
                        self.assertEqual(row["reason"], "changed-group" if kind == "replaced" else "signal-timeout")

    def test_mutated_trace(self):
        sample = self.saved["original"][:len(MODES)]
        for key, value in (("end", "nan"), ("end", "inf"), ("linkRequest", 0),
                           ("firstRequest", 1e10), ("forced", 1), ("seed", 1001),
                           ("raw", 0), ("links", 0), ("approval", 0), ("tabs", 1),
                           ("signals", 1), ("switches", 3), ("reads", 1), ("reason", "duplicate")):
            with self.subTest(key=key), self.assertRaises(ValueError):
                validate([dict(sample[0], **{key: value}), *sample[1:]], 1)
        for rows in (sample[::-1], sample[:2], sample + sample[:1]):
            with self.assertRaises(ValueError):
                validate(rows, 1)

    def test_injection_receipts(self):
        for key, value in (("kind", "stuck"), ("requests", 0), ("pending", 3),
                           ("applied", 99), ("early", -1), ("signals", 0)):
            rows = deepcopy(self.saved["paint"][:len(MODES)])
            rows[-1][key] = value
            with self.subTest(key=key), self.assertRaises(ValueError):
                validate(rows, 1, "paint")


if __name__ == "__main__":
    unittest.main()
