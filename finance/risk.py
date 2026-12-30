"""Concentration, leverage and simple price falls over the positions of `networth`.

A simple model, not a forecast. The output names companies and positions.
"""

import json
import re
import sys
from datetime import date
from decimal import ROUND_HALF_UP, Decimal

import accounts_file
from networth import _load_companies, _money, _share, net_worth
from overview import STALE_DAYS, Paint, table, use_color
from sale_plan import _fields, _number

ZERO = Decimal(0)
CRASHES = (20, 40, 60)  # percent, every security
SINGLE_FALL = 50  # percent, one company
SINGLE_COUNT = 3
DERIVATIVE = {
    "isin",
    "underlying_price_eur",
    "strike_eur",
    "knock_out_eur",
    "as_of",
}
LOOKS_DERIVATIVE = re.compile(
    r"\b(turbo|knock-out|call|put|optionsschein|hebel)\b", re.IGNORECASE
)
MODEL = (
    "A simple model, not a forecast. It ignores price gaps at the open, spreads,"
    " currency and changing financing levels."
)


class KnockOut:
    """A long knock-out certificate on one underlying."""

    def __init__(self, price, strike, barrier, as_of):
        self.price, self.strike, self.barrier = price, strike, barrier
        self.as_of = as_of

    @property
    def leverage(self):
        return self.price / (self.price - self.strike)

    def knocked_out(self, fall):
        return self.price * (1 - fall) <= self.barrier

    def value_after(self, value, fall):
        if self.knocked_out(fall):
            return ZERO
        left = self.price * (1 - fall) - self.strike
        return value * left / (self.price - self.strike)


def _load_derivatives(entries, today):
    found = {}
    for number, entry in enumerate(accounts_file.tables(entries, "derivatives"), 1):
        label = f"Derivative {number}"
        _fields(entry, DERIVATIVE, DERIVATIVE, label)
        isin = accounts_file.text(entry["isin"], f"{label}: isin").upper()
        if isin in found:
            raise ValueError(f"{label}: duplicate ISIN.")
        price, strike, barrier = (
            _number(entry[field], f"{label}: {field}")
            for field in ("underlying_price_eur", "strike_eur", "knock_out_eur")
        )
        if not price > barrier >= strike:
            raise ValueError(
                f"{label}: needs underlying_price_eur > knock_out_eur >= strike_eur."
            )
        as_of = accounts_file.past_date(entry["as_of"], label, today)
        found[isin] = KnockOut(price, strike, barrier, as_of)
    return found


def _tenth(value):
    return f"{value.quantize(Decimal('0.1'), rounding=ROUND_HALF_UP):.1f}"


def _merge(positions, derivatives):
    """Return one holding per ISIN, summed over the accounts."""
    held = {}
    for row in positions:
        entry = held.setdefault(
            row["isin"],
            {
                "isin": row["isin"],
                "name": row["name"],
                "company": row["company"],
                "value": ZERO,
                "derivative": derivatives.get(row["isin"]),
            },
        )
        entry["value"] += Decimal(row["value_eur"])
    for entry in held.values():
        terms = entry["derivative"]
        entry["exposure"] = entry["value"] * (terms.leverage if terms else 1)
    return sorted(held.values(), key=lambda row: (-row["exposure"], row["name"]))


def _group(held, owners, funds):
    """Group holdings by company. An unmapped ISIN is its own company, as in networth."""
    groups = {}
    for row in held:
        isin = row["isin"]
        key = ("company", owners[isin]) if isin in owners else ("isin", isin)
        groups.setdefault(key, []).append(row)
    companies = []
    for rows in groups.values():
        # A certificate on a fund does not change what the group is.
        base = [row for row in rows if not row["derivative"]] or rows
        companies.append(
            {
                "name": rows[0]["company"],
                "value": sum((row["value"] for row in rows), ZERO),
                "exposure": sum((row["exposure"] for row in rows), ZERO),
                "fund": all(row["isin"] in funds for row in base),
                "rows": rows,
            }
        )
    return sorted(companies, key=lambda row: (-row["exposure"], row["name"]))


def _effective(companies):
    total = sum((row["exposure"] for row in companies), ZERO)
    if not total:
        return None
    squares = sum(
        ((row["exposure"] / total) ** 2 for row in companies if not row["fund"]), ZERO
    )
    return _tenth(1 / squares) if squares else None


def _fall(rows, percent):
    """Return the loss of these holdings and the names of the knocked-out ones."""
    fall = Decimal(percent) / 100
    loss, knocked_out = ZERO, []
    for row in rows:
        terms = row["derivative"]
        if terms is None:
            loss += row["value"] * fall
            continue
        loss += row["value"] - terms.value_after(row["value"], fall)
        if terms.knocked_out(fall):
            knocked_out.append(row["name"])
    return loss, knocked_out


def risk(accounts_path, ledger_dir, today, worth=None):
    """`worth` is the detailed report of `net_worth`, when the caller already has it."""
    config, _ = accounts_file.load(accounts_path)
    funds = {
        isin.upper() for isin in accounts_file.text_list(config.get("funds", []), "funds")
    }  # fmt: skip
    derivatives = _load_derivatives(config.get("derivatives", []), today)
    worth = worth or net_worth(accounts_path, ledger_dir, today, detail=True)

    held = _merge(worth["positions"], derivatives)
    companies = _group(held, _load_companies(config.get("companies", {})), funds)
    securities = sum(
        (
            Decimal(row["total_eur"])
            for row in worth["by_kind"]
            if row["kind"] == "securities"
        ),
        ZERO,
    )
    total = Decimal(worth["total_eur"])
    # Securities accounts with a total only. They fall with the market, but have no company.
    unlisted = securities - sum((row["value"] for row in held), ZERO)

    gaps = [gap["text"] for gap in worth["gaps"]]
    if unlisted:
        gaps.append(
            f"Securities of {_money(unlisted)} EUR have no positions."
            " They count in the crashes, not in the companies."
        )
    products = []
    for row in held:
        terms = row["derivative"]
        if terms is None:
            if row["isin"] not in funds and LOOKS_DERIVATIVE.search(row["name"]):
                gaps.append(
                    f"{row['name']}: looks like a derivative without a derivatives"
                    " entry. It counts at market value only."
                )
            continue
        days = (today - terms.as_of).days
        if days > STALE_DAYS:
            gaps.append(f"{row['name']}: derivative data {days} days old.")
        products.append(
            {
                "name": row["name"],
                "isin": row["isin"],
                "company": row["company"],
                "value_eur": _money(row["value"]),
                "exposure_eur": _money(row["exposure"]),
                "leverage": _tenth(terms.leverage),
                "knock_out_fall_pct": _share(terms.price - terms.barrier, terms.price),
                "stale": days > STALE_DAYS,
            }
        )

    crashes = []
    for percent in CRASHES:
        loss, knocked_out = _fall(held, percent)
        loss += unlisted * percent / 100
        crashes.append(
            {
                "fall_pct": _tenth(Decimal(percent)),
                "securities_after_eur": _money(securities - loss),
                "loss_eur": _money(loss),
                "loss_pct": _share(loss, securities),
                "net_worth_after_eur": _money(total - loss),
                "knocked_out": knocked_out,
            }
        )
    singles = []
    for company in [row for row in companies if not row["fund"]][:SINGLE_COUNT]:
        loss, knocked_out = _fall(company["rows"], SINGLE_FALL)
        singles.append(
            {
                "name": company["name"],
                "fall_pct": _tenth(Decimal(SINGLE_FALL)),
                "loss_eur": _money(loss),
                "loss_pct": _share(loss, total) if total > 0 else None,
                "knocked_out": knocked_out,
            }
        )
    return {
        "as_of": today.isoformat(),
        "complete": not gaps,
        "securities_eur": _money(securities),
        "net_worth_eur": _money(total),
        "effective_holdings": _effective(companies),
        "companies": [
            {
                "name": row["name"],
                "value_eur": _money(row["value"]),
                "share_pct": _share(row["value"], securities),
                "exposure_eur": _money(row["exposure"]),
                "exposure_pct": _share(row["exposure"], securities),
                "fund": row["fund"],
            }
            for row in companies
        ],
        "derivatives": products,
        "crashes": crashes,
        "single_falls": singles,
        "gaps": [{"text": text} for text in gaps],
    }


def render(report, paint):
    def percent(value):
        return "–" if value is None else f"{value}%"

    def names(values):
        return ", ".join(values) or "–"

    out = [
        paint(f"Risk as of {report['as_of']}", "bold"),
        f"Securities {report['securities_eur']} EUR"
        f" | net worth {report['net_worth_eur']}"
        f" | effective holdings {report['effective_holdings'] or 'unknown'}",
        paint(MODEL, "yellow"),
    ]
    if not report["complete"]:
        out.append(paint("Incomplete. See Gaps.", "yellow"))
    out += ["", *table(
        ["Company", "EUR", "Of securities", "Exposure", "Of securities", "Fund"],
        [
            [
                row["name"],
                row["value_eur"],
                percent(row["share_pct"]),
                row["exposure_eur"],
                percent(row["exposure_pct"]),
                "yes" if row["fund"] else "",
            ]
            for row in report["companies"]
        ],
        paint,
        align="lrrrrl",
    )]  # fmt: skip
    if report["derivatives"]:
        out += ["", *table(
            ["Derivative", "Company", "EUR", "Exposure", "Leverage", "Knock-out at"],
            [
                [
                    row["name"],
                    row["company"],
                    row["value_eur"],
                    row["exposure_eur"],
                    row["leverage"],
                    f"-{row['knock_out_fall_pct']}%",
                ]
                for row in report["derivatives"]
            ],
            paint,
            align="llrrrr",
        )]  # fmt: skip
    out += ["", *table(
        ["All fall", "Securities after", "Loss", "Of securities", "Net worth after", "Knocked out"],
        [
            [
                percent(row["fall_pct"]),
                row["securities_after_eur"],
                row["loss_eur"],
                percent(row["loss_pct"]),
                row["net_worth_after_eur"],
                names(row["knocked_out"]),
            ]
            for row in report["crashes"]
        ],
        paint,
        align="rrrrrl",
    )]  # fmt: skip
    if report["single_falls"]:
        out += ["", *table(
            ["One falls", "By", "Loss", "Of net worth", "Knocked out"],
            [
                [
                    row["name"],
                    percent(row["fall_pct"]),
                    row["loss_eur"],
                    percent(row["loss_pct"]),
                    names(row["knocked_out"]),
                ]
                for row in report["single_falls"]
            ],
            paint,
            align="lrrrl",
        )]  # fmt: skip
    if report["gaps"]:
        out += ["", paint("Gaps", "bold")]
        out += [f"  {gap['text']}" for gap in report["gaps"]]
    return "\n".join(out)


def cmd_risk(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = risk(accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
