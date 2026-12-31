"""The owner's investment rules beside live prices: reserve, company limit and planned price steps.

guide.toml holds the rules. It never places an order. Prices come from the read commands of `sc`.
"""

import json
import os
import shutil
import subprocess
import sys
import tomllib
from concurrent.futures import ThreadPoolExecutor
from datetime import UTC, date, datetime, timedelta
from decimal import Decimal
from pathlib import Path

import accounts_file
from accounts_file import tables, text, text_list
from networth import _money, _share, latest_snapshot, net_worth
from overview import Paint, table, use_color
from risk import _load_derivatives, risk
from sale_plan import _fields, _number
from scalable import payload
from scalable_fetch import run_sc

ZERO = Decimal(0)
CACHE_MINUTES = 15
STALE_DAYS = 4  # a weekend and one holiday
AVERAGE_WEEKS = 20
AVERAGES = (10, 20, 40)
STEP_STATES = ("proposed", "decided", "done")
PERCENTS = ("limit_pct", "band_pp")
SETTLED = {"SETTLED", "FILLED"}
BREW = "/opt/homebrew/bin"


def cache_dir():
    return Path.home() / "Library/Caches/Sjel/finance"


class Market:
    """Read prices from `sc` and keep the last answer, so the page also opens offline."""

    def __init__(self, folder, now, runner=subprocess.run):
        self.folder, self.now, self.runner = folder, now, runner
        self.gaps = set()

    def candles_read_on(self, isin):
        """The day on which the weekly prices were read. Later weeks are not in them."""
        path = self.folder / f"candles-{isin}-one_year.json"
        if not path.is_file():
            return self.now.date()
        return datetime.fromtimestamp(path.stat().st_mtime, UTC).date()

    def _read(self, name, command, *args):
        path = self.folder / f"{name}.json"
        age = None
        if path.is_file():
            age = self.now.timestamp() - path.stat().st_mtime
        if age is None or age > CACHE_MINUTES * 60:
            try:
                answer = run_sc(*args, runner=self.runner)
                data = payload(answer, command)
                self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
                part = path.with_suffix(".part")
                part.write_text(answer, encoding="utf-8")
                part.chmod(0o600)
                part.replace(path)
                os.utime(path, (self.now.timestamp(),) * 2)
                return data
            except (ValueError, OSError) as exc:
                reason = "sc is not installed." if isinstance(exc, FileNotFoundError) else str(exc)  # fmt: skip
                if age is None:
                    self.gaps.add(f"No prices. {reason}")
                    return None
                self.gaps.add(f"Prices are {int(age // 3600)} hours old. {reason}")
        return payload(path.read_text(encoding="utf-8"), command)

    def candles(self, isin, timeframe):
        data = self._read(
            f"candles-{isin}-{timeframe}", "broker.candlesticks",
            "broker", "candlesticks", "--isin", isin, "--timeframe", timeframe,
        )  # fmt: skip
        return [
            {
                "start": row["start_time_utc"][:10],
                "end": row["end_time_utc"][:10],
                **{key: Decimal(str(row[key])) for key in ("low", "high", "close")},
            }
            for row in (data or {}).get("candlesticks", [])
        ]

    def quote(self, isin):
        """Return the EUR mid price and its time, or None."""
        data = self._read(f"quote-{isin}", "quotes", "quotes", "--isin", isin)
        for row in (data or {}).get("items", []):
            quote = row.get("quote") or {}
            if row.get("isin") == isin and row.get("status") == "ok":
                if quote.get("currency") != "EUR":
                    self.gaps.add(f"{isin}: the quote is not in EUR.")
                    return None
                return Decimal(str(quote["mid_price"])), quote["timestamp_utc"]
        return None


def percent_rule(config, name):
    """The largest share of a company, or the largest distance of a class from its target."""
    if name not in config:
        return None
    value = _number(config[name], name)
    if value > 100:
        raise ValueError(f"{name} must not exceed 100.")
    return value


def _load_steps(entries, label):
    steps = []
    for number, entry in enumerate(tables(entries, f"{label}: steps"), 1):
        where = f"{label}, step {number}"
        required = {"when", "price_eur", "state"}
        _fields(entry, required | {"quantity", "note"}, required, where)
        if entry["when"] not in ("above", "below"):
            raise ValueError(f"{where}: when must be above or below.")
        if entry["state"] not in STEP_STATES:
            raise ValueError(f"{where}: state must be one of {', '.join(STEP_STATES)}.")
        steps.append(
            {
                "when": entry["when"],
                "price": _number(entry["price_eur"], f"{where}: price_eur"),
                "quantity": _number(entry["quantity"], f"{where}: quantity")
                if "quantity" in entry
                else None,
                "state": entry["state"],
                "note": text(entry["note"], f"{where}: note")
                if "note" in entry
                else None,
            }
        )
    return steps


def _load_positions(entries):
    found, used = [], set()
    required = {"name", "company", "isin"}
    for number, entry in enumerate(tables(entries, "positions"), 1):
        label = f"Position {number}"
        _fields(entry, required | {"chart_isin", "chart_name", "earlier_isins", "steps"}, required, label)  # fmt: skip
        label = text(entry["name"], f"{label}: name")
        isin = text(entry["isin"], f"{label}: isin").upper()
        if isin in used:
            raise ValueError(f"{label}: duplicate ISIN.")
        used.add(isin)
        earlier = text_list(entry.get("earlier_isins", []), f"{label}: earlier_isins")
        found.append(
            {
                "name": label,
                "company": text(entry["company"], f"{label}: company"),
                "isin": isin,
                "chart_isin": text(entry.get("chart_isin", isin), f"{label}: chart_isin").upper(),
                "chart_name": text(entry.get("chart_name", label), f"{label}: chart_name"),
                "earlier": {name.upper() for name in earlier},
                "steps": _load_steps(entry.get("steps", []), label),
            }
        )  # fmt: skip
    return found


def _money_rules(config, worth):
    """Compare the liquid money with the reserve and the money kept for card bills."""
    reserve, keep = config.get("reserve"), config.get("keep")
    known = {row["id"]: row for row in worth["accounts"]}

    def rule(entry, label):
        _fields(entry, {"eur", "account"}, {"eur", "account"}, label)
        account = text(entry["account"], f"{label}: account")
        if account not in known:
            raise ValueError(f"{label}: unknown account id {account}.")
        target = _number(entry["eur"], f"{label}: eur")
        have = known[account]["value_eur"]
        return target, {
            "account": known[account]["name"],
            "stale": known[account]["stale"],
            "target_eur": _money(target),
            "have_eur": have,
            "missing_eur": None
            if have is None
            else _money(max(target - Decimal(have), ZERO)),
        }

    pending = ZERO
    for number, entry in enumerate(tables(config.get("pending", []), "pending"), 1):
        label = f"Pending {number}"
        _fields(entry, {"name", "eur"}, {"name", "eur"}, label)
        text(entry["name"], f"{label}: name")
        pending += _number(entry["eur"], f"{label}: eur")
    values = [
        (row["kind"], Decimal(row["value_eur"]))
        for row in worth["accounts"]
        if row["value_eur"] is not None
    ]
    liquid = sum((value for kind, value in values if kind in ("cash", "savings")), ZERO)
    bills = pending - sum((value for kind, value in values if kind == "debt"), ZERO)
    reserve_target, reserve_row = rule(reserve, "Reserve") if reserve else (ZERO, None)
    keep_target, keep_row = rule(keep, "Keep") if keep else (ZERO, None)
    free = liquid - reserve_target - max(keep_target, bills)
    return {
        "reserve": reserve_row,
        "keep": keep_row,
        "liquid_eur": _money(liquid),
        "bills_eur": _money(bills),
        "bills_exceed_keep": bool(keep) and bills > keep_target,
        "free_eur": _money(free) if reserve or keep else None,
    }


def _snapshot(ledger_dir):
    """Return the holdings and the settled trades of the newest Scalable snapshot."""
    newest = latest_snapshot(ledger_dir)
    if not newest:
        return {}, []
    _, folder = newest
    held = payload(
        (folder / "holdings.json").read_text(encoding="utf-8"), "broker.holdings"
    )
    holdings = {row["isin"]: row for row in held.get("items", held.get("holdings", []))}
    trades = []
    for path in sorted(folder.glob("broker/transactions-*.json")):
        page = payload(path.read_text(encoding="utf-8"), "broker.transactions")
        trades += [
            row
            for row in page.get("items", [])
            if row.get("type") == "SECURITY_TRANSACTION"
            and row.get("status") in SETTLED
            and row.get("quantity")
        ]
    return holdings, trades


def _trades(position, trades):
    own = {position["isin"]} | position["earlier"]
    rows = [
        {
            "date": row["last_event_datetime"][:10],
            "side": row["side"].lower(),
            "quantity": str(row["quantity"]),
            "price_eur": _money(abs(Decimal(row["amount"])) / Decimal(row["quantity"])),
        }
        for row in trades
        if row["isin"] in own
    ]
    return sorted(rows, key=lambda row: row["date"])


def _series(candles, average=None):
    rows = []
    for index, candle in enumerate(candles):
        mean = None
        if average and index + 1 >= average:
            closes = [row["close"] for row in candles[index + 1 - average : index + 1]]
            mean = sum(closes, ZERO) / average
        rows.append(
            {
                "start": candle["start"],
                "low_eur": _money(candle["low"]),
                "high_eur": _money(candle["high"]),
                "close_eur": _money(candle["close"]),
                "average_eur": _money(mean),
            }
        )
    return rows


def _chart(position, market, first_trade, terms):
    weeks = market.candles(position["chart_isin"], "one_year")
    months = market.candles(position["chart_isin"], "max")
    if first_trade:
        start = (date.fromisoformat(first_trade) - timedelta(days=92)).isoformat()
        months = [row for row in months if row["start"] >= start]
    quote = market.quote(position["chart_isin"])
    price = quote[0] if quote else weeks[-1]["close"] if weeks else None
    closes = [row["close"] for row in weeks]
    return price, closes, {
        "name": position["chart_name"],
        "price_eur": _money(price),
        "price_at": quote[1] if quote else None,
        "high_eur": _money(max(row["high"] for row in weeks)) if weeks else None,
        "low_eur": _money(min(row["low"] for row in weeks)) if weeks else None,
        "below_high_pct": _share(max(row["high"] for row in weeks) - price, max(row["high"] for row in weeks))
        if weeks
        else None,
        "averages": [
            {"weeks": n, "eur": _money(sum(closes[-n:], ZERO) / n)}
            for n in AVERAGES
            if len(closes) >= n
        ],
        "average_weeks": AVERAGE_WEEKS,
        "knock_out_eur": _money(terms.barrier) if terms else None,
        "weeks": _series(weeks, AVERAGE_WEEKS),
        "months": _series(months),
    }  # fmt: skip


def _passed(step, price):
    return price >= step["price"] if step["when"] == "above" else price <= step["price"]


def _since(step, weeks):
    """The first of the newest weeks in a row past the step, and whether older weeks are unknown."""
    first = None
    for week in reversed(weeks):
        if not _passed(step, week["close"]):
            return first, False
        first = week["start"]
    return first, first is not None


def _step(step, price, price_on, unit, cost, terms, done, running):
    """`done` are the finished weeks, and `running` is the start of the current one."""
    # A close decides a fall, so one bad hour does not trigger it.
    above = step["when"] == "above"
    seen = price if above else done[-1]["close"] if done else None
    seen_on = price_on if above else done[-1]["end"] if done else None
    reached = None if seen is None else _passed(step, seen)
    since, open_start = None, False
    if reached:
        live = [{"start": running, "close": price}] if above and running else []
        since, open_start = _since(step, [*done, *live])
    sale = step["price"]
    if terms:
        sale = None
        if unit is not None and price is not None and price > terms.strike:
            left = max(step["price"] - terms.strike, ZERO)
            sale = unit * left / (price - terms.strike)
    proceeds = None if None in (sale, step["quantity"]) else sale * step["quantity"]
    return {
        "when": step["when"],
        "price_eur": _money(step["price"]),
        "away_pct": None if price is None else f"{(step['price'] / price - 1) * 100:+.1f}",
        "quantity": None if step["quantity"] is None else str(step["quantity"]),
        "unit_eur": _money(sale),
        "proceeds_eur": _money(proceeds),
        "gain_eur": None
        if None in (proceeds, cost)
        else _money(proceeds - cost * step["quantity"]),
        "state": step["state"],
        "reached": reached if step["state"] != "done" else None,
        # The price that decides, its day, and the first week in a row past the step.
        "seen_eur": _money(seen),
        "seen_on": seen_on,
        "since": since,
        "since_or_earlier": open_start,
        "note": step["note"],
    }  # fmt: skip


def _position(
    position, market, holdings, trades, terms, company, securities, limit, today
):
    history = _trades(position, trades)
    held = holdings.get(position["isin"])
    quantity = Decimal(held["quantity"]) if held else ZERO
    cost = Decimal(held["fifo_price"]) if held and held.get("fifo_price") else None
    price, _, chart = _chart(
        position, market, history[0]["date"] if history else None, terms
    )
    if terms:
        quote = market.quote(position["isin"])
        unit = quote[0] if quote else None
    else:
        unit = price
    # The running week has no close yet. In old prices, neither has the week in which they were read.
    weeks = market.candles(position["chart_isin"], "one_year")
    read_on = min(today, market.candles_read_on(position["chart_isin"])).isoformat()
    done = [row for row in weeks if row["end"] < read_on]
    running = weeks[len(done)]["start"] if len(done) < len(weeks) else None
    price_at = chart["price_at"]
    steps = [
        _step(step, price, price_at and price_at[:10], unit, cost, terms, done, running)
        for step in position["steps"]
    ]
    exposure = Decimal(company["exposure_eur"]) if company else None
    value = None if unit is None else unit * quantity
    planned = sum(
        (step["quantity"] for step in position["steps"] if step["when"] == "above" and step["quantity"] and step["state"] != "done"),
        ZERO,
    )  # fmt: skip
    after = None
    if exposure is not None and unit is not None and securities:
        leverage = terms.leverage if terms else 1
        after = _share(exposure - planned * unit * leverage, securities)
    allowed = None if limit is None else securities * limit / 100
    return {
        "name": position["name"],
        "company": position["company"],
        "isin": position["isin"],
        "certificate": terms is not None,
        "quantity": str(quantity),
        "unit_eur": _money(unit),
        "value_eur": _money(value),
        "cost_eur": None if cost is None else _money(cost * quantity),
        "gain_eur": None
        if None in (value, cost)
        else _money(value - cost * quantity),
        "exposure_eur": company and company["exposure_eur"],
        "exposure_pct": company and company["exposure_pct"],
        "over_limit_eur": None
        if None in (exposure, allowed)
        else _money(max(exposure - allowed, ZERO)),
        "after_steps_pct": after,
        "chart": chart,
        "trades": history,
        "steps": steps,
    }  # fmt: skip


def guide(guide_path, accounts_path, ledger_dir, today, market):
    report = {
        "as_of": today.isoformat(),
        "limit_pct": None,
        "band_pp": None,
        "money": None,
        "positions": [],
    }
    if not guide_path.exists():
        return report | {"gaps": [{"text": f"No rules file. Create {guide_path}."}]}
    config = tomllib.loads(guide_path.read_text(encoding="utf-8"), parse_float=Decimal)
    _fields(config, {*PERCENTS, "reserve", "keep", "pending", "positions"}, set(), "Guide")  # fmt: skip
    limit, band = (percent_rule(config, name) for name in PERCENTS)
    positions = _load_positions(config.get("positions", []))
    accounts, _ = accounts_file.load(accounts_path)
    derivatives = _load_derivatives(accounts.get("derivatives", []), today)
    exposure = risk(accounts_path, ledger_dir, today)
    companies = {row["name"]: row for row in exposure["companies"]}
    for position in positions:
        if position["company"] not in companies:
            raise ValueError(
                f"{position['name']}: unknown company {position['company']}."
            )
    holdings, trades = _snapshot(ledger_dir) if positions else ({}, [])
    securities = Decimal(exposure["securities_eur"])

    # Fill the cache in parallel. The report then reads it.
    calls = {
        (market.candles, (row["chart_isin"], span))
        for row in positions
        for span in ("one_year", "max")
    }
    calls |= {
        (market.quote, (isin,))
        for row in positions
        for isin in (row["isin"], row["chart_isin"])
    }
    with ThreadPoolExecutor(max_workers=6) as pool:
        for job in [pool.submit(call, *args) for call, args in calls]:
            job.result()

    rows = [
        _position(
            row,
            market,
            holdings,
            trades,
            derivatives.get(row["isin"]),
            companies[row["company"]],
            securities,
            limit,
            today,
        )
        for row in positions
    ]
    gaps = sorted(market.gaps)
    for row in rows:
        stamp = row["chart"]["price_at"]
        if stamp and (today - date.fromisoformat(stamp[:10])).days > STALE_DAYS:
            gaps.append(f"{row['name']}: the price is from {stamp[:10]}.")
        if row["quantity"] == "0":
            gaps.append(f"{row['name']}: not in the newest Scalable snapshot.")
    return report | {
        "limit_pct": None if limit is None else str(limit),
        "band_pp": None if band is None else str(band),
        "money": _money_rules(config, net_worth(accounts_path, ledger_dir, today)),
        "over_limit": [
            {"company": row["name"], "exposure_pct": row["exposure_pct"]}
            for row in exposure["companies"]
            if limit is not None
            and not row["fund"]
            and Decimal(row["exposure_pct"] or 0) > limit
        ],
        "positions": rows,
        "gaps": [{"text": gap} for gap in gaps],
    }  # fmt: skip


def render(report, paint):
    def known(value):
        return "–" if value is None else value

    out = [paint(f"Guide as of {report['as_of']}", "bold")]
    if money := report["money"]:
        out.append(f"Liquid {money['liquid_eur']} | open bills {money['bills_eur']} | free to invest {known(money['free_eur'])}")  # fmt: skip
        for label, row in (
            ("Reserve", money["reserve"]),
            ("Keep for bills", money["keep"]),
        ):
            if row:
                out.append(f"{label}: {known(row['have_eur'])} of {row['target_eur']} in {row['account']}")  # fmt: skip
    for row in report["positions"]:
        out += ["", paint(row["name"], "bold", "cyan")]
        out.append(
            f"  Value {known(row['value_eur'])} | gain {known(row['gain_eur'])}"
            f" | exposure {known(row['exposure_pct'])}% (limit {known(report['limit_pct'])}%)"
            f" | {row['chart']['name']} at {known(row['chart']['price_eur'])}"
        )
        if row["steps"]:
            out += table(
                ["Step", "Away", "Quantity", "Proceeds", "Gain", "State"],
                [
                    [
                        f"{step['when']} {step['price_eur']}",
                        known(step["away_pct"]) + "%",
                        known(step["quantity"]),
                        known(step["proceeds_eur"]),
                        known(step["gain_eur"]),
                        "reached" if step["reached"] else step["state"],
                    ]
                    for step in row["steps"]
                ],
                paint,
                align="lrrrrl",
            )
    if report["gaps"]:
        out += [
            "",
            paint("Gaps", "bold"),
            *(f"  {gap['text']}" for gap in report["gaps"]),
        ]
    return "\n".join(out)


def guide_file(args, accounts):
    path = Path(args.guide).expanduser() if args.guide else accounts.parent / "guide.toml"  # fmt: skip
    return path.resolve()


def live_market():
    # An app that the Finder starts has no Homebrew folder in PATH.
    if not shutil.which("sc"):
        os.environ["PATH"] = f"{os.environ.get('PATH', '')}:{BREW}"
    return Market(cache_dir(), datetime.now(UTC))


def cmd_guide(args):
    ledger_dir, accounts = accounts_file.paths(args)
    path = guide_file(args, accounts)
    report = guide(path, accounts, ledger_dir, date.today(), live_market())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
