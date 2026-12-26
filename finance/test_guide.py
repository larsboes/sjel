"""Synthetic checks for `finance guide`. A fake `sc` answers with invented prices."""

import json
import os
import subprocess
import tempfile
import unittest
from datetime import UTC, date, datetime, timedelta
from pathlib import Path

from guide import CACHE_MINUTES, Market, guide

TODAY = date(2026, 12, 22)
NOW = datetime(2026, 12, 22, 15, tzinfo=UTC)
SHARE, TURBO = "XX0000000001", "XX0000000002"
ACCOUNTS = f"""
[[accounts]]
id = "giro"
name = "Giro"
kind = "cash"
value_eur = 5000
as_of = 2026-12-22
[[accounts]]
id = "saved"
name = "Saved"
kind = "savings"
value_eur = 7000
as_of = 2026-12-22
[[accounts]]
id = "card"
name = "Card"
kind = "debt"
value_eur = -900
as_of = 2026-12-22
[[accounts]]
id = "depot"
name = "Depot"
kind = "securities"
as_of = 2026-12-22
positions = [
  {{ name = "Acme", isin = "{SHARE}", value_eur = 1000, gain_eur = 500 }},
  {{ name = "Acme Turbo", isin = "{TURBO}", value_eur = 500, gain_eur = 400 }},
  {{ name = "Beta", isin = "XX0000000003", value_eur = 8500, gain_eur = 0 }},
]
[companies]
Acme = ["{SHARE}", "{TURBO}"]
[[derivatives]]
isin = "{TURBO}"
underlying_price_eur = 100
strike_eur = 50
knock_out_eur = 50
as_of = 2026-12-22
"""
RULES = f"""
limit_pct = 15
[reserve]
eur = 10000
account = "saved"
[keep]
eur = 1000
account = "giro"
[[pending]]
name = "Shoes"
eur = 200
[[positions]]
name = "Acme"
company = "Acme"
isin = "{SHARE}"
[[positions.steps]]
when = "above"
price_eur = 95
quantity = 2
state = "decided"
[[positions.steps]]
when = "below"
price_eur = 90
state = "proposed"
[[positions]]
name = "Acme Turbo"
company = "Acme"
isin = "{TURBO}"
chart_isin = "{SHARE}"
[[positions.steps]]
when = "above"
price_eur = 150
quantity = 10
state = "proposed"
"""


def envelope(command, data):
    return json.dumps({"ok": True, "command": command, "data": data})


class FakeSc:
    def __init__(self):
        self.fail, self.calls, self.close = False, 0, 100

    def __call__(self, command, **_):
        self.calls += 1
        if self.fail:
            return subprocess.CompletedProcess(
                command, 1, '{"error":{"code":"offline"}}', ""
            )
        isin = command[command.index("--isin") + 1]
        if "candlesticks" in command:
            first = date(2026, 12, 21) - timedelta(weeks=29)
            rows = [
                {
                    "start_time_utc": f"{first + timedelta(weeks=n)}T06:00:00.000Z",
                    "end_time_utc": f"{first + timedelta(weeks=n, days=6)}T22:00:00.000Z",
                    "open": "1", "low": "80", "high": "200",
                    "close": "88" if n == 28 else str(self.close),
                }
                for n in range(30)
            ]  # fmt: skip
            answer = envelope("broker.candlesticks", {"result": {"candlesticks": rows}})
        else:
            quote = {"mid_price": "100" if isin == SHARE else "5", "currency": "EUR", "timestamp_utc": "2026-12-22T14:00:00Z"}  # fmt: skip
            answer = envelope(
                "quotes", {"items": [{"isin": isin, "status": "ok", "quote": quote}]}
            )
        return subprocess.CompletedProcess(command, 0, answer, "")


class GuideTests(unittest.TestCase):
    def setUp(self):
        folder = tempfile.TemporaryDirectory()
        self.addCleanup(folder.cleanup)
        self.root = Path(folder.name)
        self.ledger = self.root / "Finance/Ledger"
        self.ledger.mkdir(parents=True)
        (self.ledger / "accounts.toml").write_text(ACCOUNTS)
        self.rules = self.ledger / "guide.toml"
        self.rules.write_text(RULES)
        snapshot = self.root / "Finance/2026/Statements/Scalable/2026-12-22T120000"
        (snapshot / "broker").mkdir(parents=True)
        held = [
            {"isin": SHARE, "quantity": 10, "fifo_price": 50},
            {"isin": TURBO, "quantity": 100, "fifo_price": 1},
        ]
        (snapshot / "holdings.json").write_text(
            envelope("broker.holdings", {"items": held})
        )
        trade = {"type": "SECURITY_TRANSACTION", "status": "SETTLED", "side": "BUY", "isin": SHARE, "quantity": 10, "amount": -500, "last_event_datetime": "2026-08-01T10:00:00Z"}  # fmt: skip
        page = [trade, trade | {"status": "CANCELLED"}]
        (snapshot / "broker/transactions-001.json").write_text(envelope("broker.transactions", {"items": page}))  # fmt: skip
        self.sc = FakeSc()

    def report(self, now=NOW):
        market = Market(self.root / "cache", now, self.sc)
        return guide(
            self.rules, self.ledger / "accounts.toml", self.ledger, TODAY, market
        )

    def test_free_money_keeps_the_reserve_and_the_larger_of_bills_and_keep(self):
        money = self.report()["money"]
        self.assertEqual(
            (money["bills_eur"], money["bills_exceed_keep"]), ("1100.00", True)
        )
        self.assertEqual(money["free_eur"], "900.00")
        self.assertEqual(money["reserve"]["missing_eur"], "3000.00")

    def test_a_share_has_its_trades_steps_and_limit(self):
        share = self.report()["positions"][0]
        self.assertEqual((share["value_eur"], share["gain_eur"]), ("1000.00", "500.00"))
        self.assertEqual(share["trades"], [{"date": "2026-08-01", "side": "buy", "quantity": "10", "price_eur": "50.00"}])  # fmt: skip
        # Exposure 1000 + 500 * leverage 2 of 10000, and two shares of 100 less.
        self.assertEqual(
            (share["exposure_pct"], share["over_limit_eur"]), ("20.0", "500.00")
        )
        self.assertEqual(share["after_steps_pct"], "18.0")
        above, below = share["steps"]
        self.assertEqual((above["reached"], above["proceeds_eur"], above["gain_eur"]), (True, "190.00", "90.00"))  # fmt: skip
        # The price is 100, but the last finished week closed at 88.
        self.assertEqual((below["reached"], below["proceeds_eur"]), (True, None))

    def test_a_certificate_follows_its_share(self):
        turbo = self.report()["positions"][1]
        step = turbo["steps"][0]
        self.assertTrue(turbo["certificate"])
        # Twice the distance to the strike doubles the certificate.
        self.assertEqual((step["unit_eur"], step["proceeds_eur"], step["gain_eur"]), ("10.00", "100.00", "90.00"))  # fmt: skip
        self.assertEqual((step["reached"], step["away_pct"]), (False, "+50.0"))
        self.assertEqual(turbo["chart"]["knock_out_eur"], "50.00")

    def test_prices_are_cached_and_survive_a_failure(self):
        self.report()
        calls = self.sc.calls
        self.report()
        self.assertEqual(self.sc.calls, calls)
        self.sc.fail = True
        late = self.report(NOW + timedelta(minutes=CACHE_MINUTES + 120))
        self.assertEqual(late["positions"][0]["value_eur"], "1000.00")
        self.assertIn("Prices are 2 hours old", late["gaps"][0]["text"])
        self.assertEqual(
            os.stat(next((self.root / "cache").iterdir())).st_mode & 0o77, 0
        )

    def test_without_prices_the_rules_still_show(self):
        self.sc.fail = True
        report = self.report()
        self.assertEqual(report["money"]["free_eur"], "900.00")
        self.assertIsNone(report["positions"][0]["value_eur"])
        self.assertIn("No prices", report["gaps"][0]["text"])

    def test_bad_rules_and_a_missing_file(self):
        for old, new, message in (
            ('when = "below"', 'when = "near"', "above or below"),
            ('company = "Acme"\nisin = "XX0000000002"', 'company = "Nope"\nisin = "XX0000000002"', "unknown company"),
            ('account = "saved"', 'account = "nope"', "unknown account"),
            ("limit_pct = 15", "limit_pct = 150", "limit_pct"),
        ):  # fmt: skip
            self.rules.write_text(RULES.replace(old, new))
            with self.subTest(message), self.assertRaisesRegex(ValueError, message):
                self.report()
        self.rules.unlink()
        self.assertEqual(self.report()["positions"], [])


if __name__ == "__main__":
    unittest.main()
