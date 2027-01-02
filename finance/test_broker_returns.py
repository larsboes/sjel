import json
import os
import shutil
import tempfile
import unittest
from datetime import date, datetime
from pathlib import Path

from types import SimpleNamespace
from unittest.mock import patch

from broker_daily import daily
from broker_returns import broker_returns, compare_history
from price_history import archive, filename, prices
from scalable import BERLIN
from ledger_store import LEDGER_CSV_COLUMNS

ISIN = "XX0000000001"
OWNER = {"account_id": "raw-account", "portfolio_id": "raw-portfolio"}


def portfolio(*days, owner=OWNER):
    chart = {
        "timeframe": "max",
        "target": "portfolio",
        "point_count": len(days),
        "data_points": [
            {"timestamp_utc": f"2030-01-{day:02d}T20:00:00Z", "valuation": "99.99"}
            for day in days
        ],
    }
    return json.dumps(
        {"command": "broker.chart", "ok": True, "data": {**owner, "result": chart}}
    )


def cash(kind, amount, **values):
    return {
        "type": "CASH_TRANSACTION",
        "cash_transaction_type": kind,
        "amount": amount,
        **values,
    }


def delivery(side, custodian):
    return {
        "type": "NON_TRADE_SECURITY_TRANSACTION",
        "non_trade_security_transaction_type": side,
        "custodian": custodian,
        "isin": ISIN,
        "quantity": 2,
        "amount": 123,
    }


class BrokerReturns(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.root = Path(temp.name)
        self.ledger = self.root / "Ledger"
        self.ledger.mkdir()
        self.config = self.root / "accounts.toml"
        self.config.write_text(
            '[[accounts]]\nid="fund"\nname="Example"\nkind="securities"\nscalable="latest"\n'
        )
        self.items = [
            cash("DEPOSIT", 100),
            {
                "type": "SECURITY_TRANSACTION",
                "side": "BUY",
                "security_transaction_type": "ORDER",
                "quantity": 2,
                "isin": ISIN,
                "amount": -60,
            },
            cash("WITHDRAWAL", -10),
            cash("DISTRIBUTION", 2),
            cash("FEE", -1),
        ]

    def snapshot(self, day=2, balance=31, quantity=2, outdated=(False,), **changes):
        name = f"2030-01-{day:02d}T130000"
        folder = self.root / "2030" / "Statements" / "Scalable" / name
        broker = folder / "broker"
        broker.mkdir(parents=True)
        held = [
            {
                "name": "Example",
                "isin": ISIN if n == 0 else f"XX000000000{n + 1}",
                "quantity": quantity,
                "valuation": 70,
                "valuation_currency": "EUR",
                "quote_is_outdated": old,
            }
            for n, old in enumerate(outdated)
        ]
        (folder / "holdings.json").write_text(json.dumps({**OWNER, "items": held}))
        (broker / "balance.json").write_text(
            json.dumps({**OWNER, "cash_balance": balance})
        )
        items = [
            {
                "id": f"raw-id-{i}",
                "description": "private label",
                "currency": "EUR",
                "status": "SETTLED",
                "is_cancellation": False,
                "last_event_datetime": "2030-01-02T00:00:00Z",
                **item,
            }
            for i, item in enumerate(self.items)
        ]
        page = {
            **OWNER,
            "count": len(items),
            "items": items,
            "cursor": None,
            "crypto": {"count": 0, "items": [], "cursor": None},
            **changes,
        }
        (broker / "transactions-001.json").write_text(json.dumps(page))

    def report(self):
        return broker_returns(self.config, self.ledger, date(2030, 1, 10))

    def price(self, day=3, currency="EUR", isin=ISIN, close=35):
        timestamp = f"2030-01-{day:02d}T18:00:00Z"
        series = {
            "isin": isin,
            "timeframe": "max",
            "source": "consolidated",
            "currency": currency,
            "candlesticks": [{"end_time_utc": timestamp, "close": close}],
        }
        folder = archive(self.ledger)
        folder.mkdir(exist_ok=True)
        path = folder / filename(isin, "max")
        path.write_text(json.dumps(series))
        saved = datetime(2030, 1, 10, tzinfo=BERLIN).timestamp()
        os.utime(path, (saved, saved))

    def test_estimates_only_use_matching_closes_and_preserve_broker_dates(self):
        self.snapshot(5)
        self.price()
        estimate = self.report()["estimates"]
        self.assertEqual(
            estimate["values"],
            [{"day": "2030-01-03", "securities": 7000, "cash": 3100}],
        )
        for kwargs in ({"currency": "USD"}, {"day": 5}, {"close": 0}):
            self.price(**kwargs)
            self.assertEqual(self.report()["estimates"]["values"], [])

    def test_empty_days_and_an_unpriced_position_do_not_create_portfolio_values(self):
        self.items.append(delivery("TRANSFER_IN", "B") | {"isin": "XX0000000002"})
        self.items.append(
            delivery("TRANSFER_OUT", "B")
            | {"isin": "XX0000000002", "last_event_datetime": "2030-01-04T00:00:00Z"}
        )
        self.snapshot(6)
        self.price()
        self.assertEqual(self.report()["estimates"]["values"], [])
        self.price(isin="XX0000000002", close=5)
        self.assertEqual(self.report()["estimates"]["values"][0]["securities"], 8000)

    def test_daily_capture_skips_an_existing_day_and_caches_price_queries(self):
        self.snapshot(5)
        now = datetime(2030, 1, 5, 14, tzinfo=BERLIN)
        calls = []

        def runner(args, **kwargs):
            calls.append(args)
            if args[1:3] == ["broker", "chart"]:
                self.assertEqual(args[3:], ["--timeframe", "max", "--json"])
                return SimpleNamespace(returncode=0, stdout=portfolio(3, 5))
            self.assertEqual(args[1:3], ["broker", "candlesticks"])
            return SimpleNamespace(
                returncode=0,
                stdout=json.dumps(
                    {
                        "isin": ISIN,
                        "timeframe": args[args.index("--timeframe") + 1],
                        "source": "consolidated",
                        "currency": "EUR",
                        "candlesticks": [
                            {"close": "35", "end_time_utc": "2030-01-03T19:00:00Z"}
                        ],
                    }
                ),
            )

        with patch("broker_daily.fetch") as fetch:
            self.assertEqual(daily(self.ledger, now, runner)["state"], "saved")
            self.assertEqual(daily(self.ledger, now, runner)["state"], "saved")
            fetch.assert_not_called()
        self.assertEqual(
            [args[2] for args in calls],
            ["chart", "candlesticks", "candlesticks", "candlesticks"],
        )
        self.assertEqual(
            self.report()["portfolio"],
            [
                {"day": "2030-01-03", "broker": 9999},
                {"day": "2030-01-05", "broker": 9999},
            ],
        )

    def test_funding_review_follows_the_latest_matching_chart_without_posting_cash(
        self,
    ):
        self.snapshot(6)
        folder = archive(self.ledger) / "Portfolio" / "2030-01-05T140000"
        folder.mkdir(parents=True)
        chart = json.loads(portfolio(3, 4, 5))
        for point, gain in zip(
            chart["data"]["result"]["data_points"], ("10.49", "10.59", "10.29")
        ):
            point["absolute_return"] = gain
        (folder / "max.json").write_text(json.dumps(chart))
        review = folder / "Funding with statements.csv"
        review.write_text(
            "day,change_in_funding_gap_eur,distribution_tax_eur,sale_tax_eur,refunds_eur,"
            "reconstructed_interest_deduction_eur,unexplained_after_estimates_eur,finding\n"
            "2030-01-03,0.50,0.40,0.30,0.20,0,0,private reference\n"
            "2030-01-04,0.10,0,0,0,0.10,0,private reference\n"
            "2030-01-05,-0.30,0,0,0,0,-0.30,private reference\n"
        )
        report = self.report()
        self.assertNotIn("private reference", json.dumps(report))
        self.assertNotIn("implied", report["portfolio"][0])
        self.assertEqual(report["points"][-1]["gain"], 1100)
        result = report["reconciliation"]
        self.assertEqual((result["posted"], result["implied"]), (9000, 8970))
        matched, estimate, unknown = result["changes"]
        self.assertEqual((matched["taxes"], matched["refunds"]), (70, 20))
        self.assertEqual(estimate["interest"], 10)
        self.assertEqual(unknown["remaining"], -30)
        later = folder.with_name("2030-01-06T140000")
        later.mkdir()
        chart["data"]["result"]["data_points"][-1]["absolute_return"] = "10.39"
        (later / "max.json").write_text(json.dumps(chart))
        changed = self.report()["reconciliation"]["changes"]
        self.assertFalse(changed[-1]["reviewed"])
        self.assertEqual(changed[-1]["remaining"], -20)
        self.assertTrue(changed[0]["reviewed"])
        chart["data"]["account_id"] = "another"
        (folder / "max.json").write_text(json.dumps(chart))
        self.assertIsNone(self.report()["reconciliation"]["reviewed"])

    def test_select_latest_valid_history_for_snapshot_account(self):
        self.snapshot(3)
        self.snapshot(5)
        self.price()
        for day, text in enumerate(
            (
                portfolio(3, 5),
                portfolio(4, 4),
                portfolio(6, 3),
                portfolio(7, owner={**OWNER, "portfolio_id": "other"}),
                "{}",
                portfolio(11),
            ),
            start=5,
        ):
            folder = archive(self.ledger) / "Portfolio" / f"2030-01-{day:02d}T140000"
            folder.mkdir(parents=True)
            (folder / "max.json").write_text(text)
        report = self.report()
        self.assertEqual([p["broker"] for p in report["portfolio"]], [9999, 9999])
        self.assertEqual(report["estimates"]["values"][0]["day"], "2030-01-03")

    def test_moving_a_position_between_custodians_leaves_a_gap(self):
        self.items.extend(
            [
                delivery("TRANSFER_OUT", "A")
                | {"last_event_datetime": "2030-01-03T00:00:00Z"},
                delivery("TRANSFER_IN", "B")
                | {"last_event_datetime": "2030-01-05T00:00:00Z"},
            ]
        )
        self.snapshot(7)
        self.price(day=4)
        self.assertEqual(self.report()["estimates"]["values"], [])

    def test_partial_refresh_retains_the_previous_chart(self):
        self.snapshot(6)
        folder = archive(self.ledger) / "Portfolio" / "2030-01-05T140000"
        folder.mkdir(parents=True)
        (folder / "max.json").write_text(portfolio(3, 4, 5))

        def runner(args, **kwargs):
            return SimpleNamespace(returncode=0, stdout=portfolio(3, 5, 6))

        status = daily(self.ledger, datetime(2030, 1, 6, 14, tzinfo=BERLIN), runner)
        self.assertEqual((status["stage"], status["state"]), ("chart", "check"))
        self.assertEqual(self.report()["portfolio"][1]["day"], "2030-01-04")

    def test_closed_position_needs_a_verified_action_and_matching_quote(self):
        buy = self.items[1] | {"isin": "XX0000000002"}
        self.items.extend(
            [
                buy,
                buy
                | {
                    "amount": 60,
                    "side": "SELL",
                    "last_event_datetime": "2030-01-04T12:00:00Z",
                },
            ]
        )
        self.snapshot(5)
        self.price(isin="XX0000000002", close=10)
        self.price(close=35)
        path = archive(self.ledger) / filename("XX0000000002", "max")
        series = json.loads(path.read_text())
        series["candlesticks"][0].update(
            start_time_utc="2030-01-02T08:00:00Z", low=9, high=11
        )
        series["candlesticks"].append(
            {
                **series["candlesticks"][0],
                "start_time_utc": "2030-01-04T08:00:00Z",
                "end_time_utc": "2030-01-04T19:00:00Z",
            }
        )
        path.write_text(json.dumps(series))
        saved = datetime(2030, 1, 10, tzinfo=BERLIN).timestamp()
        os.utime(path, (saved, saved))
        point = self.report()["estimates"]["values"][0]
        self.assertEqual(point["securities"], 9000)
        self.assertEqual(point["possible_basis"], {"factor": 3, "extra": 4000})
        evidence = archive(self.ledger) / "verified-actions.json"
        action = {
            "factor": 3,
            "ex_date": "2030-01-05",
            "source": "https://example.org/action",
            "prices": {"2030-01-03": "10.00"},
        }
        evidence.write_text(json.dumps({"XX0000000002": action}))
        report = self.report()
        revised = report["estimates"]["values"][0]
        self.assertEqual(revised["securities"], 13000)
        self.assertEqual(revised["cash"], point["cash"])
        self.assertEqual(revised["verified_adjustments"], [point["possible_basis"]])
        self.assertNotIn("possible_basis", revised)
        self.assertNotIn("XX0000000002", json.dumps(report))
        self.assertNotIn("example.org", json.dumps(report))
        chart = self.root / "max.json"
        chart.write_text(portfolio(3))
        self.assertEqual(compare_history(report, chart)["days"][0]["difference"], 101)
        for change in ({"prices": {"2030-01-03": "30"}}, {"ex_date": "2030-01-04"}):
            evidence.write_text(json.dumps({"XX0000000002": action | change}))
            self.assertEqual(
                self.report()["estimates"]["values"][0]["securities"], 9000
            )

    def test_same_day_swaps_do_not_hide_the_dates_between_them(self):
        for day in (3, 6):
            for side in ("SWAP_IN", "SWAP_OUT"):
                self.items.append(
                    delivery(side, "A")
                    | {"last_event_datetime": f"2030-01-{day:02d}T00:00:00Z"}
                )
        self.snapshot(7)
        self.price(day=4)
        self.assertEqual(self.report()["estimates"]["values"][0]["day"], "2030-01-04")

    def test_split_requires_both_evidence_from_trades_and_a_recorded_swap(self):
        buy = self.items[1]
        buy.update(quantity=1, amount=-30)
        self.items.append(buy | {"last_event_datetime": "2030-01-03T00:00:00Z"})
        for side, quantity in (("SWAP_IN", 6), ("SWAP_OUT", 2)):
            self.items.append(
                delivery(side, "A")
                | {"quantity": quantity, "last_event_datetime": "2030-01-05T00:00:00Z"}
            )
        self.snapshot(7, quantity=6)
        archive(self.ledger).mkdir(exist_ok=True)
        (archive(self.ledger) / "verified-actions.json").write_text(
            json.dumps(
                {
                    ISIN: {
                        "factor": 3,
                        "ex_date": "2030-01-05",
                        "source": "https://example.org/action",
                        "prices": {"2030-01-04": "10"},
                    }
                }
            )
        )
        for close, adjustments in ((10, 1), (30, 0)):
            self.price(day=4, close=close)
            estimates = self.report()["estimates"]
            self.assertEqual(estimates["split_adjustments"], adjustments)
            self.assertEqual(estimates["values"][0]["securities"], 6000)

    def test_compare_matches_portfolio_and_keeps_unpriced_days_empty(self):
        self.snapshot(5)
        self.price()
        chart = self.root / "max.json"
        chart.write_text(portfolio(3, 5))
        result = compare_history(self.report(), chart)
        self.assertEqual([p["difference"] for p in result["days"]], [101, None])
        chart.write_text(portfolio(3, 5, owner={**OWNER, "portfolio_id": "elsewhere"}))
        with self.assertRaises(ValueError):
            compare_history(self.report(), chart)

    def test_midnight_boundary_uses_the_completed_day(self):
        text = json.dumps(
            {
                "isin": ISIN,
                "timeframe": "one_year",
                "source": "consolidated",
                "currency": "EUR",
                "candlesticks": [
                    {"close": "12", "end_time_utc": "2030-06-02T22:00:00Z"}
                ],
            }
        )
        self.assertEqual(list(prices(text, ISIN, "one_year")), [date(2030, 6, 2)])

    def test_daily_capture_publishes_only_a_reconciled_export(self):
        self.snapshot(2)

        def pending(folder, now, runner):
            day = now.day
            self.snapshot(day, balance=31 if day == 3 else 30)
            source = (
                self.root / "2030/Statements/Scalable" / f"2030-01-{day:02d}T130000"
            )
            folder.mkdir(parents=True, exist_ok=True)
            return {"path": str(source.rename(folder / source.name))}

        with (
            patch("broker_daily.fetch", side_effect=pending),
            patch("broker_daily.refresh_portfolio"),
            patch("broker_daily.fill"),
        ):
            self.assertEqual(
                daily(self.ledger, datetime(2030, 1, 3, tzinfo=BERLIN))["state"],
                "saved",
            )
            self.assertTrue(
                (self.root / "Statements/Scalable/2030-01-03T130000").is_dir()
            )
            self.assertEqual(
                daily(self.ledger, datetime(2030, 1, 4, tzinfo=BERLIN))["state"],
                "check",
            )
        self.assertEqual(
            [p["day"] for p in self.report()["points"]], ["2030-01-02", "2030-01-03"]
        )

    def capture_with(self, now, **snapshot):
        """Run the daily job on one export. Returns its state and how often it asked the broker."""

        def pending(folder, now, runner):
            self.snapshot(now.day, **snapshot)
            name = f"2030-01-{now.day:02d}T130000"
            source = self.root / "2030/Statements/Scalable" / name
            folder.mkdir(parents=True, exist_ok=True)
            target = source.rename(folder / source.name)
            os.utime(target, (now.timestamp(), now.timestamp()))
            return {"path": str(target)}

        with (
            patch("broker_daily.fetch", side_effect=pending) as fetch,
            patch("broker_daily.refresh_portfolio"),
            patch("broker_daily.fill"),
        ):
            return daily(self.ledger, now)["state"], fetch.call_count

    def test_closed_exchanges_wait_without_saving_old_prices_as_today(self):
        self.snapshot(2)
        night = datetime(2030, 1, 3, 1, tzinfo=BERLIN)
        self.assertEqual(self.capture_with(night, outdated=(True,)), ("waiting", 1))
        # The next hourly run reads the same export again.
        later = night.replace(hour=2)
        self.assertEqual(self.capture_with(later), ("waiting", 0))
        report = self.report()
        self.assertEqual([p["day"] for p in report["points"]], ["2030-01-02"])
        self.assertEqual(
            report["daily"],
            {"day": "2030-01-02", "state": "saved", "stage": "snapshot"},
        )
        shutil.rmtree(archive(self.ledger) / "Rejected")
        noon = night.replace(hour=12)
        self.assertEqual(self.capture_with(noon), ("saved", 1))

    def test_old_quotes_still_need_a_check_when_the_market_is_open_or_data_is_wrong(
        self,
    ):
        self.snapshot(2)
        # The second security was bought as well, so only its quote is at fault.
        self.items += [self.items[1] | {"isin": "XX0000000002"}, cash("DEPOSIT", 60)]
        for day, wrong in (
            (3, {"outdated": (True, False)}),
            (4, {"outdated": (True, True), "balance": 30}),
            (5, {"outdated": (True, True), "quantity": 3}),
            (10, {"outdated": (True, True)}),
        ):
            now = datetime(2030, 1, day, 14, tzinfo=BERLIN)
            self.assertEqual(self.capture_with(now, **wrong), ("check", 1), wrong)
        now = datetime(2030, 1, 9, 14, tzinfo=BERLIN)
        self.assertEqual(self.capture_with(now, outdated=(True, True))[0], "waiting")
        self.assertEqual([p["day"] for p in self.report()["points"]], ["2030-01-02"])

    def test_expired_session_keeps_previous_valuation_and_reports_login(self):
        self.snapshot(3)
        now = datetime(2030, 1, 4, 17, tzinfo=BERLIN)

        def runner(*args, **kwargs):
            return SimpleNamespace(
                returncode=20, stdout='{"error":{"code":"no_session"}}'
            )

        self.assertEqual(daily(self.ledger, now, runner)["state"], "login")
        report = self.report()
        self.assertEqual(report["daily"]["state"], "login")
        self.assertEqual(report["points"][-1]["day"], "2030-01-03")

    def test_internal_trades_and_reversals_never_become_withdrawals(self):
        self.items.extend(
            [
                cash("DEPOSIT", 5),
                cash("DEPOSIT", -5, is_cancellation=True),
                cash("CASH_TRANSFER_OUT", -4),
            ]
        )
        self.snapshot(balance=27)
        report = self.report()
        self.assertTrue(report["ready"])
        point = report["points"][0]
        self.assertEqual((point["deposits"], point["withdrawals"]), (10000, 1000))
        self.assertEqual((point["moved_out"], point["trades"]), (400, -6000))
        self.assertEqual(
            (point["dividends"], point["fees"], point["gain"]), (200, -100, 1100)
        )
        for private in ("raw-", "private label", ISIN):
            self.assertNotIn(private, json.dumps(report))

    def test_ledger_activity_is_separate_and_never_duplicated(self):
        (self.ledger / "2030.csv").write_text(
            ",".join(LEDGER_CSV_COLUMNS) + "\n"
            "2030-01-01,X,assets:broker:scalable:cash,100,EUR,assets:bank:example,a\n"
            "2030-01-01,X,assets:broker:trade-republic:cash,-5,EUR,expenses:food,b\n"
        )
        fallback = self.report()["books"][0]
        self.assertEqual(fallback["source"], "Scalable ledger")
        self.assertEqual(fallback["months"][0]["deposits"], 10000)
        self.snapshot()
        a, b = self.report()["books"]
        self.assertEqual(a["months"][0]["deposits"], 10000)
        self.assertEqual(b["months"][0]["other"], -500)
        self.assertEqual(b["months"][0]["withdrawals"], 0)

    def test_later_ledger_bookings_do_not_change_the_latest_valuation(self):
        self.snapshot()
        self.snapshot(3, balance=0)
        (self.ledger / "2030.csv").write_text(
            ",".join(LEDGER_CSV_COLUMNS) + "\n"
            "2030-01-02,X,assets:broker:scalable:cash,100,EUR,transfers:bank,a\n"
            "2030-01-03,X,assets:broker:scalable:cash,10,EUR,transfers:bank,b\n"
        )
        report = self.report()
        self.assertEqual(report["points"][0]["gain"], 1100)
        self.assertEqual(report["books"][1]["months"][0]["deposits"], 1000)

    def test_migrations_break_the_interval_and_unmatched_deliveries_hide_gain(self):
        self.snapshot()
        self.items.extend([delivery("TRANSFER_OUT", "A"), delivery("TRANSFER_IN", "B")])
        self.snapshot(3)
        self.items.append(delivery("TRANSFER_IN", "B"))
        self.snapshot(4, quantity=4)
        _, paired, unmatched = self.report()["points"]
        self.assertEqual((paired["pairs"], paired["gain"]), (1, 1100))
        self.assertFalse(paired["continuous"])
        self.assertIsNone(unmatched["gain"])

    def test_corrections_and_invalid_exports(self):
        self.snapshot()
        self.snapshot(3)
        self.items[0]["amount"] = 101
        self.snapshot(4, balance=32)
        self.snapshot(5, balance=32, total=9)
        self.snapshot(6, balance=32, quantity=3)
        self.snapshot(7, balance=0)
        report = self.report()
        self.assertFalse(report["ready"])
        self.assertEqual(
            report["rejected_days"], ["2030-01-05", "2030-01-06", "2030-01-07"]
        )
        self.assertEqual(
            [p["continuous"] for p in report["points"]], [False, True, False]
        )
