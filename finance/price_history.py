"""Reconstruct Scalable balances locally from posted movements and completed EUR candles."""

import json
import re
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal, DecimalException
from typing import NamedTuple

from finance_io import quantize_money
from guide import cache_dir
from ledger_store import _is_default
from scalable import BERLIN, payload

SPANS = ("max", "one_year", "six_months")
BAD_DATA = (OSError, ValueError, KeyError, TypeError, AttributeError, DecimalException)


class Movement(NamedTuple):
    day: date
    kind: str
    side: str | None
    cash_type: str | None
    isin: str | None
    units: Decimal
    amount: int
    cancelled: bool

    @property
    def change(self):
        if self.kind == "CASH_TRANSACTION":
            return Decimal(0)
        incoming = self.side in ("BUY", "TRANSFER_IN", "SWAP_IN")
        return self.units if incoming != self.cancelled else -self.units


def instruments(history):
    return sorted({m.isin for m in history.values() if m.change and m.isin})


def prices(text, isin, span):
    data = payload(text, "broker.candlesticks")
    if (
        data["isin"] != isin
        or data["currency"] != "EUR"
        or data["timeframe"] != span
        or data["source"] != "consolidated"
    ):
        raise ValueError("Check price identity, currency, interval and venue.")
    result = {}
    for row in data["candlesticks"]:
        end = datetime.fromisoformat(row["end_time_utc"])
        close = Decimal(str(row["close"]))
        if end.tzinfo is None or not close.is_finite() or close <= 0:
            raise ValueError("Invalid close.")
        # A period ending at local midnight belongs to the day just completed.
        day = (end - timedelta(microseconds=1)).astimezone(BERLIN).date()
        if day in result and result[day] != close:
            raise ValueError("Conflicting closing prices.")
        result[day] = close
    return result


def filename(isin, span):
    if not re.fullmatch(r"[A-Z]{2}[A-Z0-9]{9}[0-9]", isin) or span not in SPANS:
        raise ValueError("Invalid security or interval.")
    return f"candles-{isin}-{span}.json"


def archive(ledger):
    return ledger / "Broker history"


def daily_status(ledger):
    try:
        data = json.loads((archive(ledger) / "daily.json").read_text())
        if data["state"] in ("login", "saved", "check", "unavailable") and data[
            "stage"
        ] in ("snapshot", "prices"):
            return {
                "day": date.fromisoformat(data["day"]).isoformat(),
                "state": data["state"],
                "stage": data["stage"],
            }
    except BAD_DATA:
        pass
    return None


def archives(folder):
    return [folder, *sorted(folder.glob("????-??-??"))]


def closes(ledger, history, through):
    # The guide can chart an underlying instead of the held security. Match exact IDs only.
    folders = archives(archive(ledger))
    if _is_default(ledger):
        folders.insert(0, cache_dir())
    marks = defaultdict(dict)
    for isin in instruments(history):
        for span in SPANS:
            sources = []
            for folder in folders:
                try:
                    path = folder / filename(isin, span)
                    if path.is_file():
                        sources.append((path.stat().st_mtime, path))
                except BAD_DATA:
                    continue
            for stamp, path in sorted(sources):
                try:
                    captured = datetime.fromtimestamp(stamp, BERLIN).date()
                    series = prices(path.read_text(encoding="utf-8"), isin, span)
                    for day, close in series.items():
                        if day < min(captured, through):
                            marks[day][isin] = close
                except BAD_DATA:
                    continue
    return marks


def reconstruct(ledger, history, rows, through, excluded):
    """Value all units on the same day. Never fill gaps from another day or from a trade."""
    marks = closes(ledger, history, through)
    changes = defaultdict(Counter)
    cash = Counter()
    transfer_days = set()
    outgoing = {}
    for m in sorted(history.values(), key=lambda item: item.day):
        if m.change:
            changes[m.day][m.isin] += m.change
        if m.kind == "NON_TRADE_SECURITY_TRANSACTION":
            transfer_days.add(m.day)
            # Do not show a temporary loss between a departure and a matching arrival.
            key = (m.isin, m.units) if m.side.startswith("TRANSFER_") else "swap"
            if m.change < 0:
                outgoing.setdefault(key, m.day)
            elif key in outgoing:
                start = outgoing.pop(key)
                transfer_days.update(
                    start + timedelta(days=n) for n in range((m.day - start).days)
                )
    for day, _, amount, _ in rows:
        cash[day] += amount
    units = Counter()
    balance = 0
    values = []
    months = set()
    first = min((*cash, *changes), default=through)
    # Include missing months even if there are no prices at all for the positions.
    day = first
    while day < through:
        units.update(changes.get(day, {}))
        balance += cash[day]
        if day not in excluded:
            months.add(day.strftime("%Y-%m"))
            active = {k: v for k, v in units.items() if v}
            quotes = marks.get(day, {})
            if day in marks or not active:
                if (
                    day not in transfer_days
                    and all(q > 0 for q in active.values())
                    and active.keys() <= quotes.keys()
                    and (active or day in cash or day in changes)
                ):
                    value = sum(
                        (quantize_money(q * quotes[k]) for k, q in active.items()),
                        Decimal(0),
                    )
                    values.append(
                        {
                            "day": day.isoformat(),
                            "securities": int(value * 100),
                            "cash": balance,
                        }
                    )
        day += timedelta(days=1)
    covered = {v["day"][:7] for v in values}
    covered.update(d.strftime("%Y-%m") for d in excluded)
    return {
        "values": values,
        "missing_months": sorted(months - covered),
        "instruments": len(instruments(history)),
        "priced": len({k for prices_on_day in marks.values() for k in prices_on_day}),
    }
