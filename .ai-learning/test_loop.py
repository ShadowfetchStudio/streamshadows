"""Regression checks for the project learning loop. No network or app data."""
import json
import unittest
import tempfile
from pathlib import Path

from loop import HERE, append_round, draft, compare, plan, validate


class LearningTests(unittest.TestCase):
    def setUp(self):
        self.rows = [json.loads(line) for line in (HERE / "experiments.jsonl").read_text().splitlines()]
        self.row = self.rows[-1] | dict(status="blocked", value=10, direction="lower")

    def test_draft_does_not_carry_forward_claims(self):
        rows = draft(validate(self.rows), "abc1234")
        self.assertTrue(all(r["status"] == "pending" and r["value"] is None and not r["lesson"] for r in rows))

    def test_import_preserves_history_and_rejects_stale_or_partial_data(self):
        with tempfile.TemporaryDirectory() as directory:
            log = Path(directory) / "observations.jsonl"
            first = (HERE / "experiments.jsonl").read_text()
            log.write_text(first)
            new = [r | dict(lesson="new test", evidence=self.row["evidence"])
                   for r in draft(validate(self.rows), "abc1234")]
            with self.assertRaises(ValueError):
                append_round(log, first, new[:-1])
            self.assertEqual(log.read_text(), first)
            append_round(log, first, new)
            self.assertTrue(log.read_text().startswith(first))
            with self.assertRaises(ValueError):
                append_round(log, first, new)

    def test_all_passes(self):
        self.assertGreaterEqual(len(validate(self.rows)), 5)

    def test_invalid_values(self):
        for value in (float("nan"), float("inf"), -1, True, None):
            with self.subTest(value=value), self.assertRaises(ValueError):
                validate(self.rows[:-1] + [self.row | dict(status="passed", value=value)])

    def test_missing_or_external_evidence(self):
        for evidence in ("missing.md", "../README.md"):
            with self.assertRaises(ValueError):
                validate(self.rows[:-1] + [self.row | dict(evidence=evidence)])

    def test_repeated_case(self):
        with self.assertRaises(ValueError):
            validate(self.rows + [self.rows[-1]])

    def test_no_comparison_across_conditions(self):
        for key in ("unit", "metric", "fixture", "direction"):
            self.assertIsNone(compare([self.row, self.row | {key: "different"}]))
        self.assertIsNone(compare([self.row, self.row | dict(value=None)]))

    def test_blocker_survives_new_fixture(self):
        other = self.row | dict(round=self.row["round"] + 1, fixture="unrelated", status="passed", value=0)
        self.assertEqual(plan({"case": [self.row, other]})[0][0], 0)

    def test_multiple_fixtures_need_independent_repairs(self):
        other = self.row | dict(round=10, fixture="second fixture")
        fixed = other | dict(round=11, status="passed", value=0)
        series = [self.row, other, fixed]
        self.assertEqual(plan({"case": series})[0][0], 0)
        series.append(self.row | dict(round=12, status="passed", value=0))
        self.assertEqual(plan({"case": series})[0][0], 4)

    def test_unmeasured_blocker_needs_a_measured_pass(self):
        unknown = self.row | dict(value=None)
        pending = unknown | dict(round=10, status="pending")
        self.assertEqual(plan({"case": [unknown, pending]})[0][0], 0)
        fixed = pending | dict(round=11, status="passed", value=0)
        self.assertEqual(plan({"case": [unknown, pending, fixed]})[0][0], 4)

    def test_matched_repair_and_recurrence(self):
        fixed = self.row | dict(round=self.row["round"] + 1, status="passed", value=0)
        self.assertEqual(plan({"case": [self.row, fixed]})[0][0], 4)
        for direction, value in (("higher", 9), ("lower", 11)):
            before = fixed | dict(direction=direction, value=10)
            after = before | dict(round=before["round"] + 1, value=value)
            self.assertEqual(plan({"case": [before, after]})[0][0], 1)


if __name__ == "__main__":
    unittest.main()
