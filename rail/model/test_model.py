"""Checks for the offline evaluation helpers that need no downloaded data."""

import datetime as dt
import hashlib
import tempfile
import unittest
from pathlib import Path

import ingest
import pairs


class IngestTests(unittest.TestCase):
    def test_valid_file_checks_size_and_hash(self):
        with tempfile.TemporaryDirectory() as tmp:
            path = Path(tmp) / "data.parquet"
            path.write_bytes(b"rows")
            source = {"bytes": 4, "sha256": hashlib.sha256(b"rows").hexdigest()}
            self.assertTrue(ingest.valid_file(path, source))
            self.assertFalse(ingest.valid_file(path, {**source, "bytes": 5}))
            self.assertFalse(ingest.valid_file(path, {**source, "sha256": "0" * 64}))
            self.assertFalse(ingest.valid_file(Path(tmp) / "missing", source))


class PairsTests(unittest.TestCase):
    def test_holdout_is_one_manifest_file(self):
        self.assertEqual(pairs.holdout_source()["split"], "holdout")

    def test_cohort_dates_skip_edge_days_and_find_the_clock_change(self):
        first, after_last, changes = pairs.cohort_dates("2026-10")
        self.assertEqual(first, dt.date(2026, 10, 2))
        self.assertEqual(after_last, dt.date(2026, 10, 31))
        # Central European Summer Time ends on the last Sunday of October.
        self.assertEqual(changes, [dt.date(2026, 10, 25)])

    def test_rank_choices_counts_hits_and_gaps(self):
        policies = ["latest", "earliest"]
        outcomes = {p: [0, 0] for p in policies}
        # (gap, (policy sort key,), missed). The largest gap misses; the smallest key arrives.
        choices = [(10, (1,), False), (30, (2,), True)]
        pairs.rank_choices(choices, policies, outcomes)
        self.assertEqual(outcomes, {"latest": [0, 30], "earliest": [1, 10]})


if __name__ == "__main__":
    unittest.main()
