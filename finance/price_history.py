"""Reconstruct Scalable balances locally from posted movements and completed EUR candles."""

import json
import re
from collections import Counter, defaultdict
from datetime import date, datetime, timedelta
from decimal import Decimal, DecimalException
from statistics import median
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
        if data["state"] == "waiting":
            # Nothing to check on the Mac: the last snapshot holds the newest prices so far.
            data |= {"day": data["last"], "state": "saved"}
        if data["state"] in ("login", "saved", "check", "unavailable") and data[
            "stage"
        ] in ("snapshot", "chart", "prices"):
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


def chart_prices(path, isin, span, through):
    """Read Scalable security quotes only. The portfolio valuation cannot supply prices."""
    data = payload(path.read_text(encoding="utf-8"), "broker.chart")
    if (
        data["isin"] != isin
        or data["currency"] != "EUR"
        or data["source"] != "CONSOLIDATED"
        or data["timeframe"] != span
        or data["point_count"] != len(data["data_points"])
    ):
        raise ValueError("Check security chart identity and coverage.")
    captured = datetime.fromtimestamp(path.stat().st_mtime, BERLIN).date()
    result = {}
    for row in data["data_points"]:
        stamp = datetime.fromisoformat(row["timestamp_utc"])
        price = Decimal(str(row["mid_price"]))
        if not stamp.tzinfo or not price.is_finite() or price <= 0:
            raise ValueError("Invalid security chart point.")
        day = stamp.astimezone(BERLIN).date()
        if day < min(through, captured) and (
            day not in result or stamp > result[day][0]
        ):
            result[day] = (stamp, price)
    return result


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
        # Prefer the last timestamped quote to an interval label on the same day.
        quotes = {}
        for span in ("max", "1y", "6m"):
            try:
                filename(isin, "max")
                suffix = "" if span == "max" else "-" + span
                path = archive(ledger) / "Security charts" / f"{isin}{suffix}.json"
                if not path.is_file():
                    continue
                for day, point in chart_prices(path, isin, span, through).items():
                    if day not in quotes or point[0] > quotes[day][0]:
                        quotes[day] = point
            except BAD_DATA:
                continue
        for day, (_, price) in quotes.items():
            marks[day][isin] = price
    return marks


def adjusted_units(history, marks):
    """Match pre-split units to already adjusted prices. Never fit a ratio to the portfolio."""
    swaps = defaultdict(list)
    for m in history.values():
        if m.side in ("SWAP_OUT", "SWAP_IN"):
            swaps[m.isin].append(m)
    result = {}
    for isin, legs in swaps.items():
        if len(legs) != 2 or {m.side for m in legs} != {"SWAP_IN", "SWAP_OUT"}:
            continue
        incoming, outgoing = sorted(legs, key=lambda m: m.side)
        day = outgoing.day
        if incoming.day != day or incoming.cancelled or outgoing.cancelled:
            continue
        earlier = [m for m in history.values() if m.isin == isin and m.day < day]
        if sum(m.change for m in earlier) != outgoing.units:
            continue
        factor = incoming.units / outgoing.units
        if Decimal("0.5") < factor < 2:
            continue
        # A recorded swap alone cannot establish which price basis the provider uses.
        # Require two earlier trade dates and agreement of nearby price ratios within 20%.
        dates = [d for d, quotes in marks.items() if isin in quotes and d < day]
        ratios = defaultdict(list)
        for m in earlier:
            if m.side not in ("BUY", "SELL") or m.cancelled or not dates:
                continue
            near = min(dates, key=lambda d: (abs((d - m.day).days), d))
            if abs((near - m.day).days) <= 15:
                ratios[m.day].append(
                    abs(m.amount) / (100 * m.units * marks[near][isin])
                )
        if len(ratios) >= 2 and all(
            abs(median(r) / factor - 1) <= Decimal("0.2") for r in ratios.values()
        ):
            result[isin] = (day, factor)
    return result


def possible_bases(ledger, history):
    """Diagnose closed positions with no split record, independently of portfolio values."""
    trades = defaultdict(list)
    for m in history.values():
        if m.change:
            trades[m.isin].append(m)
    result = {}
    for isin, moves in trades.items():
        if (
            sum(m.change for m in moves)
            or len({m.day for m in moves}) < 2
            or any(m.cancelled or m.side not in ("BUY", "SELL") for m in moves)
        ):
            continue
        try:
            path = archive(ledger) / filename(isin, "max")
            text = path.read_text(encoding="utf-8")
            prices(text, isin, "max")
            bars = payload(text, "broker.candlesticks")["candlesticks"]
            ranges = []
            for bar in bars:
                start = datetime.fromisoformat(bar["start_time_utc"])
                end = datetime.fromisoformat(bar["end_time_utc"]) - timedelta(
                    microseconds=1
                )
                low, high = Decimal(str(bar["low"])), Decimal(str(bar["high"]))
                if start.tzinfo and end.tzinfo and 0 < low <= high:
                    ranges.append(
                        (
                            start.astimezone(BERLIN).date(),
                            end.astimezone(BERLIN).date(),
                            low,
                            high,
                        )
                    )
            scores = Counter()
            for m in moves:
                price = abs(m.amount) / (100 * m.units)
                for factor in range(1, 21):
                    if any(
                        a <= m.day <= b and low <= price / factor <= high
                        for a, b, low, high in ranges
                    ):
                        scores[factor] += 1
            # A hypothesis must fit at least 90% of trades, uniquely. Never reprice the balance.
            matches = [
                factor
                for factor, count in scores.items()
                if count * 10 >= 9 * len(moves)
            ]
            if not scores[1] and len(matches) == 1:
                result[isin] = matches[0]
        except BAD_DATA:
            continue
    return result


def verified_actions(ledger, history, through):
    """Only use reviewed quotes for positions already closed before the ex-date."""
    path = archive(ledger) / "verified-actions.json"
    if not path.exists():
        return {}
    try:
        actions = json.loads(path.read_text(encoding="utf-8"), parse_float=Decimal)
        result = {}
        for isin, row in actions.items():
            filename(isin, "max")
            day = date.fromisoformat(row["ex_date"])
            factor = row["factor"]
            if (
                not isinstance(factor, int)
                or factor < 2
                or not row["source"].startswith("https://")
                or not row["prices"]
            ):
                raise ValueError
            if not all(isinstance(p, str) for p in row["prices"].values()):
                raise ValueError
            prices_by_day = {
                date.fromisoformat(d): Decimal(p) for d, p in row["prices"].items()
            }
            if any(
                d >= day or not p.is_finite() or p <= 0
                for d, p in prices_by_day.items()
            ):
                raise ValueError
            earlier = [
                m
                for m in history.values()
                if m.isin == isin and m.change and m.day < day
            ]
            if day > through or not earlier or sum(m.change for m in earlier):
                continue
            if any(m.cancelled or m.side not in ("BUY", "SELL") for m in earlier):
                continue
            result[isin] = (factor, prices_by_day)
        return result
    except BAD_DATA as exc:
        raise ValueError(
            "Check ex-dates, factors, sources and prices in verified-actions.json."
        ) from exc


def reconstruct(ledger, history, rows, through, excluded):
    """Value all units on the same day. Never fill gaps from another day or from a trade."""
    marks = closes(ledger, history, through)
    adjustments = adjusted_units(history, marks)
    possible = possible_bases(ledger, history)
    verified = verified_actions(ledger, history, through)
    applied = set()
    changes = defaultdict(Counter)
    cash = Counter()
    transfer_days = set()
    deliveries = defaultdict(Counter)
    for m in history.values():
        if m.change:
            changes[m.day][m.isin] += m.change
        if m.kind == "NON_TRADE_SECURITY_TRANSACTION":
            transfer_days.add(m.day)
            # Do not show a temporary loss between a departure and a matching arrival.
            key = (m.isin, m.units) if m.side.startswith("TRANSFER_") else "swap"
            deliveries[key][m.day] += 1 if m.change > 0 else -1
    # A same-day swap can arrive in either order. Match same-day legs before crossing dates.
    for legs in deliveries.values():
        pending = []
        for booked, count in sorted(legs.items()):
            if count < 0:
                pending.extend([booked] * -count)
            for _ in range(min(count, len(pending))):
                start = pending.pop(0)
                transfer_days.update(
                    start + timedelta(days=n) for n in range((booked - start).days)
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
            for isin, (split, factor) in adjustments.items():
                if day < split and isin in active:
                    active[isin] *= factor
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
                    corrections = []
                    for key in sorted(
                        (active.keys() & verified.keys()) - adjustments.keys()
                    ):
                        factor, reviewed = verified[key]
                        if reviewed.get(day) != quotes[key]:
                            continue
                        held = active[key] * quotes[key]
                        extra = int(
                            (quantize_money(held * factor) - quantize_money(held)) * 100
                        )
                        values[-1]["securities"] += extra
                        corrections.append({"factor": factor, "extra": extra})
                        applied.add(key)
                    if corrections:
                        values[-1]["verified_adjustments"] = corrections
                    suspects = (
                        (active.keys() & possible.keys())
                        - verified.keys()
                        - adjustments.keys()
                    )
                    if len(suspects) == 1:
                        key = next(iter(suspects))
                        factor = possible[key]
                        held = active[key] * quotes[key]
                        extra = quantize_money(held * factor) - quantize_money(held)
                        values[-1]["possible_basis"] = {
                            "factor": factor,
                            "extra": int(extra * 100),
                        }
        day += timedelta(days=1)
    covered = {v["day"][:7] for v in values}
    covered.update(d.strftime("%Y-%m") for d in excluded)
    return {
        "values": values,
        "split_adjustments": len(adjustments) + len(applied),
        "missing_months": sorted(months - covered),
        "instruments": len(instruments(history)),
        "priced": len({k for prices_on_day in marks.values() for k in prices_on_day}),
    }
