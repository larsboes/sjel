import json
import tempfile
import unittest
from datetime import date
from pathlib import Path

from broker_returns import broker_returns
from ledger_store import LEDGER_CSV_COLUMNS

ISIN = "XX0000000001"
OWNER = {"account_id": "raw-account", "portfolio_id": "raw-portfolio"}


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

    def snapshot(self, day=2, balance=31, quantity=2, **changes):
        name = f"2030-01-{day:02d}T130000"
        folder = self.root / "2030" / "Statements" / "Scalable" / name
        broker = folder / "broker"
        broker.mkdir(parents=True)
        holding = {
            "name": "Example",
            "isin": ISIN,
            "quantity": quantity,
            "valuation": 70,
            "valuation_currency": "EUR",
        }
        (folder / "holdings.json").write_text(json.dumps({**OWNER, "items": [holding]}))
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
