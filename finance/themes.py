"""How investment themes moved when world shares fell. Past prices of public funds, never of a holding.

`themes.toml` names the themes. Prices come from Yahoo Finance, which is unofficial and can stop, so they serve this
research only. No portfolio value uses them. Each request carries a ticker of that file and nothing else.
"""

import http.client
import json
import math
import os
import sys
import time
import tomllib
import urllib.parse
import urllib.request
from bisect import bisect_right
from datetime import date, datetime, timedelta
from itertools import pairwise
from pathlib import Path
from statistics import fmean, stdev
from zoneinfo import ZoneInfo

from guide import cache_dir
from overview import Paint, table, use_color

DEFINITIONS = Path(__file__).with_name("themes.toml")
ADDRESS = "https://query1.finance.yahoo.com/v8/finance/chart/"
TIMEOUT = 20
REFRESH_DAYS = 30
# The hourly job asks for a ticker that failed once a day, not each hour.
RETRY_DAYS = 1
# Fewer months than this measure nothing.
FEWEST_MONTHS = 24
# A fall of world shares from its last high that counts as a crash, in percent.
CRASH = 15
# A theme with no price this many days after the start of a crash did not exist yet.
SLACK = 5
# The years over which the yearly figures are measured.
YEARS = 10
CURRENCIES = {"GBp": "GBP"}
MODEL = (
    "Past prices, not a forecast. Dividends are in, taxes and trading costs are not."
)


def definitions(path=DEFINITIONS):
    with path.open("rb") as file:
        config = tomllib.load(file)
    keys = [row["key"] for row in config["themes"]]
    if len(set(keys)) != len(keys):
        raise ValueError(f"{path.name}: two themes have the same key.")
    return config


def _fetch(ticker):
    """Return the currency and the adjusted daily closes."""
    query = urllib.parse.urlencode(
        {"period1": 1_000_000_000, "period2": int(time.time()), "interval": "1d"}
    )
    request = urllib.request.Request(
        f"{ADDRESS}{urllib.parse.quote(ticker)}?{query}",
        headers={"User-Agent": "Mozilla/5.0"},
    )
    with urllib.request.urlopen(request, timeout=TIMEOUT) as answer:
        result = json.load(answer)["chart"]["result"][0]
    # A day of an exchange rate starts at midnight in London, which is the day before in UTC during the summer.
    zone = ZoneInfo(result["meta"]["exchangeTimezoneName"])
    closes = {}
    for stamp, close in zip(
        result["timestamp"],
        result["indicators"]["adjclose"][0]["adjclose"],
        strict=True,
    ):
        if close is not None and math.isfinite(close) and close > 0:
            closes[datetime.fromtimestamp(stamp, zone).date().isoformat()] = close
    if not closes:
        raise ValueError("no closes")
    return {"currency": result["meta"]["currency"], "closes": closes}


class Prices:
    """Daily closes in euros. It reads the files of the cache, and asks the service only in `refresh`."""

    def __init__(self, folder, fetch=_fetch):
        self.folder, self.fetch = folder, fetch

    def _path(self, ticker):
        return self.folder / f"{ticker}.json"

    def _read(self, ticker):
        try:
            return json.loads(self._path(ticker).read_text(encoding="utf-8"))
        except (OSError, ValueError):
            return None

    def _update(self, ticker, now):
        path = self._path(ticker)
        if path.is_file() and now - path.stat().st_mtime < REFRESH_DAYS * 86400:
            return True
        tried = path.with_suffix(".tried")
        if tried.is_file() and now - tried.stat().st_mtime < RETRY_DAYS * 86400:
            return False
        self.folder.mkdir(mode=0o700, parents=True, exist_ok=True)
        tried.touch()
        os.utime(tried, (now, now))
        try:
            data = self.fetch(ticker)
        except (
            OSError,
            http.client.HTTPException,
            ValueError,
            LookupError,
            TypeError,
        ):
            return False
        old = self._read(ticker)
        # A short answer must not replace a long history.
        if old and min(data["closes"]) > min(old["closes"]):
            return False
        data = {**data, "read": date.fromtimestamp(now).isoformat()}
        part = path.with_suffix(".part")
        part.write_text(json.dumps(data), encoding="utf-8")
        part.replace(path)
        os.utime(path, (now, now))
        tried.unlink()
        return True

    def refresh(self, tickers, now=None):
        """Read again what is older than `REFRESH_DAYS`. Return the tickers that failed. They keep their last file."""
        now = now or time.time()
        failed = [ticker for ticker in tickers if not self._update(ticker, now)]
        found = {data["currency"] for t in tickers if (data := self._read(t))}
        rates = {_rate(currency) for currency in found} - {None}
        return failed + [rate for rate in sorted(rates) if not self._update(rate, now)]

    def read(self, ticker):
        """The day on which the service gave these prices."""
        return date.fromisoformat(self._read(ticker)["read"])

    def euro(self, ticker):
        """Return the closes in euros by day, or None without a file for the price or for its exchange rate."""
        data = self._read(ticker)
        if data is None:
            return None
        closes = {date.fromisoformat(day): price for day, price in data["closes"].items()}  # fmt: skip
        if (rate := _rate(data["currency"])) is None:
            return dict(sorted(closes.items()))
        rates = self._read(rate)
        if rates is None:
            return None
        known = Series({date.fromisoformat(d): p for d, p in rates["closes"].items()})
        return {
            day: price / factor
            for day, price in sorted(closes.items())
            if (factor := known.at(day))
        }


def _rate(currency):
    """The ticker of the exchange rate to the euro. Pence and pounds differ by a constant, which no change shows."""
    code = CURRENCIES.get(currency, currency)
    return None if code == "EUR" else f"EUR{code}=X"


class Series:
    def __init__(self, values):
        self.days = sorted(values)
        self.values = [values[day] for day in self.days]

    def at(self, day):
        """The last value on or before this day."""
        index = bisect_right(self.days, day)
        return self.values[index - 1] if index else None

    def change(self, start, end):
        if self.days[0] > start + timedelta(days=SLACK):
            return None
        first = self.at(start) or self.values[0]
        return self.at(end) / first - 1

    def months(self, before):
        """Returns by complete month, from the last close of each one."""
        closes = {}
        for day, value in zip(self.days, self.values, strict=True):
            if (day.year, day.month) < (before.year, before.month):
                closes[day.year * 12 + day.month] = value
        return {
            month: value / last - 1
            for (earlier, last), (month, value) in pairwise(closes.items())
            if month == earlier + 1
        }


def basket(parts):
    """Equal parts, balanced each day. A part counts from its second price on."""
    returns = {}
    for closes in parts:
        for (_, before), (day, close) in pairwise(closes.items()):
            returns.setdefault(day, []).append(close / before - 1)
    first = min(min(closes) for closes in parts)
    level, values = 1.0, {first: 1.0}
    for day in sorted(returns):
        level *= 1 + fmean(returns[day])
        values[day] = level
    return Series(values)


def crashes(world):
    """The time from each high to the lowest day before the next high, when the fall reaches `CRASH`."""
    found, high, low = [], 0, 0
    values = world.values
    for index in range(1, len(values) + 1):
        if index == len(values) or values[index] >= values[high]:
            if values[low] / values[high] - 1 <= -CRASH / 100:
                found.append((world.days[high], world.days[low]))
            high = low = index
        elif values[index] < values[low]:
            low = index
    return found


def _name(start, end):
    return str(start.year) if start.year == end.year else f"{start.year}–{end:%y}"


def _correlation(one, two):
    shared = sorted(one.keys() & two.keys())
    if len(shared) < 24:
        return None
    a, b = [one[m] for m in shared], [two[m] for m in shared]
    mean_a, mean_b = fmean(a), fmean(b)
    spread = math.sqrt(sum((x - mean_a) ** 2 for x in a) * sum((y - mean_b) ** 2 for y in b))  # fmt: skip
    if not spread:
        return None
    return sum((x - mean_a) * (y - mean_b) for x, y in zip(a, b, strict=True)) / spread


def _path(returns):
    """Return per year, yearly swing and worst fall between month ends."""
    level = high = 1.0
    worst = 0.0
    for value in returns:
        level *= 1 + value
        high = max(high, level)
        worst = min(worst, level / high - 1)
    return {
        "year_pct": _pct(level ** (12 / len(returns)) - 1),
        "swing_pct": _pct(stdev(returns) * math.sqrt(12)),
        "worst_pct": _pct(worst),
    }


# A theme that is younger than the window has none of these.
NOTHING = {"year_pct": None, "swing_pct": None, "worst_pct": None}


def _points(value):
    """Hundredths of a percent, which keeps a long list of months short."""
    return None if value is None else round(value * 10_000)


def _pct(value):
    if value is None:
        return None
    # A tiny fall would otherwise print as "-0.0".
    return f"{round(value * 100, 1) + 0.0:.1f}"


def _basket(prices, row, last=None):
    """The series of a theme, or the reason why there is none. Each part must have a history and still trade."""
    parts = []
    for ticker in row["tickers"]:
        closes = prices.euro(ticker)
        if not closes:
            return None, f"{row['name']}: no prices of {ticker}."
        one = Series(closes)
        if (one.days[-1] - one.days[0]).days < FEWEST_MONTHS * 31:
            return None, f"{row['name']}: too few prices of {ticker}."
        if last and (last - one.days[-1]).days > REFRESH_DAYS:
            return None, f"{row['name']}: the prices of {ticker} end on {one.days[-1]}."
        parts.append(closes)
    return basket(parts), None


def themes(prices, today, config=None):
    config = config or definitions()
    report = {
        "as_of": None,
        "model": MODEL,
        "years": YEARS,
        "first_month": None,
        "base": None,
        "crashes": [],
        "themes": [],
        "gaps": [],
    }
    world, gap = _basket(prices, config["world"])
    if gap:
        report["gaps"].append(f"{gap} Run finance themes --refresh.")
        return report
    found = []
    for row in config["themes"]:
        series, gap = _basket(prices, row, world.days[-1])
        if gap:
            report["gaps"].append(gap)
        else:
            found.append((row, series))
    # A month counts when every price was read after its end. Otherwise two days could stand for a month.
    tickers = [t for row in (config["world"], *(row for row, _ in found)) for t in row["tickers"]]  # fmt: skip
    until = min([today, *(prices.read(ticker) for ticker in tickers)])
    falls = crashes(world)
    world_months = world.months(until)
    every = sorted(world_months)
    window = every[-YEARS * 12 :]
    report["first_month"] = f"{(every[0] - 1) // 12}-{(every[0] - 1) % 12 + 1:02d}"
    report["as_of"] = world.days[-1].isoformat()
    report["base"] = {
        "name": config["world"]["name"],
        "since": world.days[0].isoformat(),
        "crashes": [_pct(world.change(start, end)) for start, end in falls],
        **_path([world_months[month] for month in window]),
        "returns": [_points(world_months[month]) for month in every],
    }
    report["crashes"] = [
        {"name": _name(start, end), "from": start.isoformat(), "to": end.isoformat()}
        for start, end in falls
    ]
    for row, series in found:
        months = series.months(until)
        long = len(window) == YEARS * 12 and all(month in months for month in window)
        together = _correlation(months, world_months)
        report["themes"].append(
            {
                "key": row["key"],
                "name": row["name"],
                "stand_in": row["stand_in"],
                "sector": row.get("sector"),
                "region": row.get("region"),
                "since": series.days[0].isoformat(),
                "crashes": [_pct(series.change(start, end)) for start, end in falls],
                "correlation": None if together is None else f"{together:.2f}",
                **(_path([months[m] for m in window]) if long else NOTHING),
                # A month before its first price is null. The page mixes any share of these with the world.
                "returns": [_points(months.get(month)) for month in every],
            }
        )
    return report


def render(report, paint):
    if not report["base"]:
        return "\n".join(report["gaps"])
    shown = lambda value: "–" if value is None else f"{value}%"  # noqa: E731
    base = report["base"]
    rows = [
        [base["name"], *map(shown, base["crashes"]), "1.00", shown(base["year_pct"])]
    ]
    for row in report["themes"]:
        rows.append([row["name"], *map(shown, row["crashes"]), row["correlation"] or "–", shown(row["year_pct"])])  # fmt: skip
    names = [crash["name"] for crash in report["crashes"]]
    out = [
        paint(f"Themes when world shares fell, in EUR, through {report['as_of']}", "bold"),
        paint(report["model"], "yellow"),
        "",
        *table(
            ["Theme", *names, "With world", f"A year, {report['years']} years"],
            rows,
            paint,
            align="l" + "r" * (len(names) + 2),
        ),
    ]  # fmt: skip
    notes = [*report["gaps"], f"World shares start on {base['since']}, so the first fall can have begun earlier."]  # fmt: skip
    return "\n".join([*out, "", *notes])


def cmd_themes(args):
    config = definitions()
    prices = Prices(cache_dir() / "themes")
    failed = []
    if args.refresh:
        rows = [config["world"], *config["themes"]]
        failed = prices.refresh([ticker for row in rows for ticker in row["tickers"]])
    report = themes(prices, date.today(), config)
    if failed:
        report["gaps"].append(f"Not read again: {', '.join(failed)}.")
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 1 if failed else 0
