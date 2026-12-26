"""Synthetic checks for scalable-fetch. No network and no real `sc` call."""

import json
import stat
import tempfile
import unittest
from datetime import date, datetime
from decimal import Decimal as D
from pathlib import Path
from types import SimpleNamespace

import scalable_fetch as sf
from cash_checks import unmatched_transfers
from ledger_store import load_vault_ledger
from scalable import BROKER_ACCOUNT, OVERNIGHT_ACCOUNT, snapshot_rows
from test_integrity import TemporaryLedger, cli

NOW = datetime(2026, 3, 31, 12, 0, 0)


def txn(key, amount, kind="CASH_TRANSACTION", **extra):
    return {
        "id": key,
        "amount": amount,
        "type": kind,
        "status": "SETTLED",
        "currency": "EUR",
        "description": "PRIVATE",
        "is_cancellation": False,
        "last_event_datetime": "2026-03-02T00:00:00.000Z",
        **extra,
    }


TRADE = {"kind": "SECURITY_TRANSACTION", "security_transaction_type": "SINGLE"}
FIRST = [
    txn("d1", 1000, cash_transaction_type="DEPOSIT"),
    txn("d2", -100, cash_transaction_type="DEPOSIT", is_cancellation=True),
    # 23:30 UTC in winter is the next day in Berlin.
    txn(
        "b1",
        -100.006,
        side="BUY",
        last_event_datetime="2026-03-03T23:30:00.5Z",
        **TRADE,
    ),
    txn("s1", 50.005, side="SELL", **TRADE),
    txn("x1", -5, side="BUY", status="CANCELLED", **TRADE),
    txn("n1", 77, kind="NON_TRADE_SECURITY_TRANSACTION"),
]
LAST = [txn("t1", -400, cash_transaction_type="CASH_TRANSFER_OUT")]
SAVED = [
    txn("t1", 400, cash_transaction_type="CASH_TRANSFER_IN"),
    txn("i1", 1.5, cash_transaction_type="INTEREST", description=""),
]


def page(items, cursor=None):
    # sc 1.4.0 counts the page as total, not the history.
    return {"items": items, "count": len(items), "total": len(items), "cursor": cursor}


class FakeSc:
    def __init__(self, fail=None, outdated=False, coin=0, cash=450.0):
        self.calls = []
        self.cash = cash
        self.fail, self.outdated, self.coin = fail, outdated, coin

    def __call__(self, cmd, **_):
        args = cmd[1:-1]
        self.calls.append(args)
        name = ".".join(args[:2])
        if name == self.fail:
            out = {
                "ok": False,
                "error": {"code": "auth_required", "message": "PRIVATE"},
            }
            return SimpleNamespace(
                returncode=20, stdout=json.dumps(out), stderr="PRIVATE"
            )
        data = {
            "broker.holdings": {
                "portfolio_id": "P",
                "count": 1,
                "crypto_count": 1,
                "crypto_items": [
                    {"ticker": "BTC", "position": {"filled": self.coin, "pending": 0}}
                ],
                "items": [
                    {
                        "isin": "XX0000000001",
                        "name": "PRIVATE",
                        "kind": "security",
                        "quantity": 2,
                        "valuation": 1000.5,
                        "valuation_currency": "EUR",
                        "quote_is_outdated": self.outdated,
                    }
                ],
            },
            "broker.cash-breakdown": {"cash_balance": self.cash},
            "overnight": {"balance": 401.5},
            "overnight.transactions": page(SAVED),
            "broker.transactions": page(LAST)
            if "--cursor" in args
            else page(FIRST, "next"),
        }[name]
        out = {"ok": True, "command": name, "data": {"resolution": {}, "result": data}}
        return SimpleNamespace(returncode=0, stdout=json.dumps(out), stderr="")


class ScalableFetch(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.out = Path(temp.name) / "out"

    def test_saves_both_accounts_and_reports_totals_only(self):
        report = sf.fetch(self.out, NOW, FakeSc())
        root = Path(report["path"])
        files = [p for p in root.rglob("*") if p.is_file()]
        self.assertEqual(
            sorted(str(p.relative_to(root)) for p in files),
            [
                "broker/balance.json",
                "broker/transactions-001.json",
                "broker/transactions-002.json",
                "holdings.json",
                "overnight/balance.json",
                "overnight/transactions-001.json",
            ],
        )
        self.assertEqual({stat.S_IMODE(p.stat().st_mode) for p in files}, {0o600})
        self.assertEqual((report["positions"], report["market_value"]), (1, "1000.50"))
        broker = report["accounts"]["broker"]
        self.assertEqual((broker["balance"], broker["rows"]), ("450.00", 5))
        self.assertEqual(broker["skipped"], {"cancelled": 1, "no_cash": 1})
        self.assertEqual(report["accounts"]["overnight"]["balance"], "401.50")
        self.assertEqual(report["warnings"], [])
        self.assertNotIn("PRIVATE", json.dumps(report))

    def test_calls_read_commands_only(self):
        sc = FakeSc()
        sf.fetch(self.out, NOW, sc)
        self.assertEqual(
            {".".join(call[:2]) for call in sc.calls},
            {
                "broker.holdings",
                "broker.cash-breakdown",
                "broker.transactions",
                "overnight",
                "overnight.transactions",
            },
        )

    def test_history_that_misses_the_balance_is_reported(self):
        report = sf.fetch(self.out, NOW, FakeSc(cash=450.01))
        self.assertFalse(report["accounts"]["broker"]["matched"])
        self.assertIn("does not match", report["warnings"][0])

    def test_held_coin_blocks_the_holdings_total(self):
        report = sf.fetch(self.out, NOW, FakeSc(coin=1))
        self.assertTrue(report["warnings"][0].startswith("Holdings:"))

    def test_failure_leaves_no_snapshot_and_hides_the_message(self):
        with self.assertRaisesRegex(ValueError, "auth_required") as caught:
            sf.fetch(self.out, NOW, FakeSc(fail="broker.transactions"))
        self.assertNotIn("PRIVATE", str(caught.exception))
        self.assertFalse(self.out.exists())

    def test_failed_check_keeps_the_raw_snapshot(self):
        report = sf.fetch(self.out, NOW, FakeSc(outdated=True))
        self.assertTrue(report["warnings"][0].startswith("Holdings:"))
        self.assertTrue((Path(report["path"]) / "holdings.json").exists())

    def test_refuses_output_inside_the_repo(self):
        with self.assertRaisesRegex(ValueError, "inside the Sjel repo"):
            sf.fetch(sf.REPO_ROOT / "finance", NOW, FakeSc())


class SnapshotImport(TemporaryLedger):
    def setUp(self):
        super().setUp()
        self.snapshot = Path(sf.fetch(self.root / "out", NOW, FakeSc())["path"])

    def load(self, name, closing, *args):
        period = ("--period-start", "2026-03-01", "--period-end", "2026-03-31")
        balances = ("--opening-balance", "0", "--closing-balance", closing)
        return cli(
            "ledger-import",
            self.snapshot / name,
            "--ledger-dir",
            self.ledger,
            *period,
            *balances,
            *args,
        )

    def test_both_accounts_apply_once_and_name_each_other(self):
        for name, closing, count in (("broker", "450", 5), ("overnight", "401.5", 2)):
            rc, report = self.load(name, closing, "--apply")
            self.assertEqual(
                (rc, report["applied"], report["new_count"]), (0, True, count)
            )
            rc, report = self.load(name, closing, "--apply")
            self.assertEqual((rc, report["new_count"]), (0, 0))
        ledger = load_vault_ledger(self.ledger)
        moved = {r.account: r.category for r in ledger if abs(r.amount) == 400}
        self.assertEqual(
            moved,
            {BROKER_ACCOUNT: OVERNIGHT_ACCOUNT, OVERNIGHT_ACCOUNT: BROKER_ACCOUNT},
        )
        pair = [r for r in ledger if abs(r.amount) == 400]
        self.assertEqual(unmatched_transfers(pair, 5), [])
        self.assertIn(
            date(2026, 3, 4), [r.txn_date for r in ledger if r.amount == D("-100.01")]
        )

    def test_wrong_balance_blocks_the_write(self):
        rc, report = self.load("broker", "450.01", "--apply")
        self.assertEqual((rc, report["applied"]), (2, False))

    def test_refuses_missing_pages_and_unknown_rows(self):
        first = self.snapshot / "broker/transactions-001.json"
        good = first.read_text()
        for old, new in (
            ('"DEPOSIT"', '"MYSTERY"'),
            ('"SETTLED"', '"ODD"'),
            ('"d2"', '"d1"'),
            ('"amount": 1000', '"amount": -1000'),
            ('"cursor": "next"', '"cursor": null'),
        ):
            with self.subTest(new), self.assertRaises(ValueError):
                self.assertIn(old, good)
                first.write_text(good.replace(old, new, 1))
                snapshot_rows(self.snapshot / "broker")
        first.write_text(good)
        (self.snapshot / "broker/transactions-002.json").unlink()
        with self.assertRaisesRegex(ValueError, "Incomplete"):
            snapshot_rows(self.snapshot / "broker")


if __name__ == "__main__":
    unittest.main()
