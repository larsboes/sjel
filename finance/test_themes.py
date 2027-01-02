"""Synthetic checks for `finance themes`. Every price is invented, and no test asks the price service."""

import http.client
import io
import json
import os
import tempfile
import time
import unittest
from datetime import date, timedelta
from pathlib import Path
from unittest import mock

from themes import (
    REFRESH_DAYS,
    Prices,
    Series,
    _fetch,
    basket,
    crashes,
    definitions,
    themes,
)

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
        self.assertEqual(same["returns"], report["base"]["returns"])
        self.assertEqual(report["first_month"], "2000-02")
        self.assertEqual(len(calm["returns"]), (2012 - 2000) * 12 + 11)
        self.assertEqual(young["crashes"], [None], "it did not exist yet")
        self.assertIsNone(young["year_pct"])
        self.assertEqual(young["returns"][0], None, "no price is not a calm month")
        self.assertEqual(len(young["returns"]), len(same["returns"]))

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
        later = time.time() + 2 * 86400
        self.assertEqual(self.prices(short).refresh(["W"], later), ["W"])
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
        self.assertIn("Calm: the prices of CALM end on", report["gaps"][0])

    def test_one_part_without_a_history_is_a_gap_and_not_a_smaller_basket(self):
        config = CONFIG | {"themes": [{"key": "two", "name": "Two", "stand_in": "x", "tickers": ["CALM", "ONE"]}]}  # fmt: skip
        one = {"currency": "EUR", "closes": {TODAY.isoformat(): 5}}
        prices = self.prices(ANSWERS | {"ONE": one})
        prices.refresh(["W", "CALM", "ONE"])
        report = themes(prices, TODAY, config)
        self.assertEqual(report["themes"], [])
        self.assertEqual(report["gaps"], ["Two: too few prices of ONE."])

    def test_a_short_answer_for_the_world_is_a_gap_and_no_crash(self):
        prices = self.prices({"W": {"currency": "EUR", "closes": {"2013-01-14": 1}}})
        prices.refresh(["W"])
        report = themes(prices, TODAY, CONFIG)
        self.assertIsNone(report["base"])
        self.assertIn("too few prices of W", report["gaps"][0])

    def test_a_month_that_was_read_before_its_end_does_not_count(self):
        prices = self.prices()
        prices.refresh(["W", "CALM", "YOUNG"])
        file = self.folder / "CALM.json"
        data = json.loads(file.read_text())
        file.write_text(json.dumps(data | {"read": "2012-12-04"}))
        report = themes(prices, TODAY, CONFIG)
        # November 2012 is the last one, for the world too.
        self.assertEqual(len(report["base"]["returns"]), 12 * 12 + 10)
        self.assertIsNotNone(report["themes"][1]["returns"][-1])

    def test_a_ticker_that_fails_is_asked_once_a_day(self):
        prices = self.prices({})
        now = time.time()
        for hours in (0, 1, 2, 25):
            self.assertEqual(prices.refresh(["GONE"], now + hours * 3600), ["GONE"])
        self.assertEqual(self.asked, ["GONE", "GONE"])

    def test_a_broken_answer_does_not_stop_the_other_tickers(self):
        def fetch(ticker):
            if ticker == "BROKEN":
                raise http.client.IncompleteRead(b"")
            return ANSWERS[ticker]

        self.assertEqual(
            Prices(self.folder, fetch).refresh(["BROKEN", "W"]), ["BROKEN"]
        )

    def test_the_day_of_a_price_is_the_day_of_its_exchange(self):
        # Midnight in London on Monday 6 July 2026 is still Sunday in UTC.
        answer = {"chart": {"result": [{"meta": {"currency": "USD", "exchangeTimezoneName": "Europe/London"}, "timestamp": [1783292400], "indicators": {"adjclose": [{"adjclose": [1.1]}]}}]}}  # fmt: skip
        with mock.patch("urllib.request.urlopen", return_value=io.BytesIO(json.dumps(answer).encode())):  # fmt: skip
            self.assertEqual(_fetch("EURUSD=X")["closes"], {"2026-07-06": 1.1})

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
