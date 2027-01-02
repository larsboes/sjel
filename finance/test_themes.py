"""Synthetic checks for `finance themes`. Every price is invented, and no test asks the price service."""

import os
import tempfile
import unittest
from datetime import date, timedelta
from pathlib import Path

from themes import REFRESH_DAYS, Prices, Series, basket, crashes, definitions, themes

START = date(2000, 1, 3)
TODAY = date(2013, 1, 15)
WEEKS = (TODAY - START).days // 7
CONFIG = {
    "world": {"name": "World", "tickers": ["W"]},
    "themes": [
        {"key": "same", "name": "Same", "stand_in": "x", "tickers": ["W"], "sector": "shipping"},
        {"key": "calm", "name": "Calm", "stand_in": "x", "tickers": ["CALM"]},
        {"key": "young", "name": "Young", "stand_in": "x", "tickers": ["YOUNG"]},
    ],
}  # fmt: skip


def weekly(price, first=0, last=WEEKS):
    return {
        (START + timedelta(weeks=n)).isoformat(): price(n)
        for n in range(first, last + 1)
    }


def world(n):
    """A climb with one fall by half, from week 400 to week 420."""
    if 400 < n <= 420:
        return 200 * (1 - 0.025 * (n - 400))
    return 100 + n / 4 if n <= 400 else 100 + (n - 420)


ANSWERS = {
    "W": {"currency": "EUR", "closes": weekly(world)},
    "CALM": {"currency": "EUR", "closes": weekly(lambda n: 100 + n % 2)},
    "YOUNG": {"currency": "USD", "closes": weekly(lambda n: 50 + n, first=500)},
    "EURUSD=X": {"currency": "USD", "closes": weekly(lambda n: 2)},
}


class Themes(unittest.TestCase):
    def setUp(self):
        tmp = tempfile.TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.folder = Path(tmp.name) / "themes"
        self.asked = []

    def prices(self, answers=ANSWERS):
        def fetch(ticker):
            self.asked.append(ticker)
            if ticker not in answers:
                raise OSError
            return answers[ticker]

        return Prices(self.folder, fetch)

    def report(self):
        prices = self.prices()
        self.assertEqual(prices.refresh(["W", "CALM", "YOUNG"]), [])
        return themes(prices, TODAY, CONFIG)

    def test_measures_each_theme_from_the_high_to_the_low_of_the_world(self):
        report = self.report()
        self.assertEqual(
            report["crashes"],
            [{"name": "2007–08", "from": "2007-09-03", "to": "2008-01-21"}],
        )
        self.assertEqual(report["base"]["crashes"], ["-50.0"])
        same, calm, young = report["themes"]
        self.assertEqual((same["crashes"], same["correlation"]), (["-50.0"], "1.00"))
        self.assertEqual(same["sector"], "shipping")
        self.assertEqual(calm["crashes"], ["0.0"])
        self.assertEqual([m["crashes"] for m in calm["mixes"]], [["-47.5"], ["-45.0"], ["-40.0"]])  # fmt: skip
        self.assertEqual(
            {k: same["mixes"][2][k] for k in ("year_pct", "swing_pct", "worst_pct")},
            {k: report["base"][k] for k in ("year_pct", "swing_pct", "worst_pct")},
            "the world beside itself changes nothing",
        )
        self.assertEqual(young["crashes"], [None], "it did not exist yet")
        self.assertIsNone(young["year_pct"])
        self.assertIsNone(young["mixes"][0]["worst_pct"])

    def test_the_report_reads_only_the_cache(self):
        empty = themes(self.prices(), TODAY, CONFIG)
        self.assertEqual((empty["base"], empty["themes"]), (None, []))
        self.assertIn("--refresh", empty["gaps"][0])
        self.assertEqual(self.asked, [])

    def test_reads_again_only_what_is_old_and_keeps_the_last_file(self):
        prices = self.prices()
        prices.refresh(["W", "YOUNG"])
        self.assertEqual(self.asked, ["W", "YOUNG", "EURUSD=X"])
        prices.refresh(["W", "YOUNG"])
        self.assertEqual(len(self.asked), 3)
        file = self.folder / "W.json"
        before = file.read_text()
        old = file.stat().st_mtime - (REFRESH_DAYS + 1) * 86400
        os.utime(file, (old, old))
        self.assertEqual(self.prices({}).refresh(["W"]), ["W"])
        short = {"W": {"currency": "EUR", "closes": weekly(world, first=600)}}
        self.assertEqual(self.prices(short).refresh(["W"]), ["W"])
        self.assertEqual(file.read_text(), before, "a short answer replaces nothing")

    def test_prices_are_in_euros(self):
        prices = self.prices()
        prices.refresh(["YOUNG"])
        self.assertEqual(next(iter(prices.euro("YOUNG").values())), 275)
        (self.folder / "EURUSD=X.json").unlink()
        self.assertIsNone(prices.euro("YOUNG"), "no dollars in a euro report")

    def test_a_fund_that_stopped_is_a_gap(self):
        answers = ANSWERS | {"CALM": {"currency": "EUR", "closes": weekly(lambda n: 1, last=600)}}  # fmt: skip
        prices = self.prices(answers)
        prices.refresh(["W", "CALM", "YOUNG"])
        report = themes(prices, TODAY, CONFIG)
        self.assertEqual([row["key"] for row in report["themes"]], ["same", "young"])
        self.assertIn("Calm: the prices end on", report["gaps"][0])

    def test_a_basket_takes_equal_parts(self):
        days = [START + timedelta(days=n) for n in range(3)]
        up = dict(zip(days, (1, 2, 2), strict=True))
        flat = dict(zip(days, (5, 5, 5), strict=True))
        self.assertEqual(basket([up, flat]).values, [1, 1.5, 1.5])

    def test_a_crash_that_still_runs_counts(self):
        days = [START + timedelta(days=n) for n in range(4)]
        running = Series(dict(zip(days, (100, 110, 80, 85), strict=True)))
        self.assertEqual(crashes(running), [(days[1], days[2])])

    def test_the_real_definitions_are_complete(self):
        for row in definitions()["themes"]:
            self.assertLessEqual({"key", "name", "stand_in", "tickers"}, set(row))


if __name__ == "__main__":
    unittest.main()
