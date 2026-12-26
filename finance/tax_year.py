"""Capital income as booked and exemption orders per institution, for one calendar year.

The output names institutions only. It never prints companies or positions.
"""

import json
import sys
from datetime import date
from decimal import Decimal

import accounts_file
from accounts_file import text
from finance_io import eur_amount
from ledger_store import load_vault_ledger
from networth import _money
from overview import Paint, table, use_color
from sale_plan import _fields, _number

ZERO = Decimal(0)
INTEREST = "income:interest"
DIVIDENDS = "income:investments:dividends"
TAX = "expenses:tax"
AMOUNTS = ("order_eur", "used_eur", "stock_loss_eur", "other_loss_eur")
LOSSES = {"stock_loss_eur", "other_loss_eur"}  # unknown when left out
KEY = {"institution", "year"}
AS_BOOKED = (
    "Income is as booked. Some banks book it after withheld tax,"
    " so it does not have to match the used order."
)


def _eur(value, label):
    return eur_amount(_number(value, label, positive=False), label)


def _load_orders(entries, today):
    """Map (institution, year) to the amounts and date, or to the reason they are missing."""
    orders = {}
    for number, entry in enumerate(accounts_file.tables(entries, "tax"), 1):
        label = f"Tax entry {number}"
        if isinstance(entry, dict) and "missing" in entry:
            _fields(entry, KEY | {"missing"}, KEY, label)
        else:
            allowed = KEY | {"as_of", *AMOUNTS}
            _fields(entry, allowed, allowed - LOSSES, label)
        name = text(entry["institution"], f"{label}: institution")
        if type(entry["year"]) is not int:
            raise ValueError(f"{label}: year must be a whole number.")
        key = name, entry["year"]
        if key in orders:
            raise ValueError(f"{name} {key[1]}: duplicate tax entry.")
        if "missing" in entry:
            orders[key] = {"missing": text(entry["missing"], f"{label}: missing")}
            continue
        order = {
            field: _eur(entry[field], f"{label}: {field}") if field in entry else None
            for field in AMOUNTS
        }
        if order["used_eur"] > order["order_eur"]:
            raise ValueError(f"{name} {key[1]}: usage exceeds the order.")
        order["as_of"] = accounts_file.past_date(entry["as_of"], label, today)
        orders[key] = order
    return orders


def _income(rows, year):
    """Return the income fields. Without rows every amount is unknown, not zero."""
    if not rows:
        return {
            "interest_eur": None,
            "dividends_eur": None,
            "tax_booked_eur": None,
            "income_to": None,
        }, []

    def total(category, month=None):
        return _money(
            sum(
                (
                    row.amount
                    for row in rows
                    if row.category == category and month in (None, row.txn_date.month)
                ),
                ZERO,
            )
        )

    last = max(
        (row.txn_date.month for row in rows if row.category in (INTEREST, DIVIDENDS)),
        default=0,
    )
    return {
        "interest_eur": total(INTEREST),
        "dividends_eur": total(DIVIDENDS),
        "tax_booked_eur": total(TAX),
        "income_to": max(row.txn_date for row in rows).isoformat(),
    }, [
        {
            "month": f"{year:04d}-{month:02d}",
            "interest_eur": total(INTEREST, month),
            "dividends_eur": total(DIVIDENDS, month),
        }
        for month in range(1, last + 1)
    ]


def tax_year(accounts_path, ledger_dir, year, today):
    config, sources = accounts_file.load(accounts_path)
    orders = _load_orders(config.get("tax", []), today)
    allowance = config.get("allowance_eur")
    if allowance is not None:
        allowance = _eur(allowance, "allowance_eur")

    ledgers = {}  # institution -> its ledger accounts, in file order
    for entry, source in zip(config["accounts"], sources):
        if "institution" in entry and entry["kind"] != "debt":  # a card earns nothing
            own = ledgers.setdefault(entry["institution"].strip(), set())
            if source == "ledger":
                own.add(entry["ledger"].strip().lower())
    for name, entry_year in orders:
        if entry_year == year:
            ledgers.setdefault(name, set())
    rows = [
        row
        for row in (load_vault_ledger(ledger_dir) if any(ledgers.values()) else [])
        if row.txn_date.year == year
    ]

    institutions, gaps = [], []
    ordered, used = ZERO, ZERO

    def gap(name, reason):
        reason = f"{reason.rstrip('.')}."
        gaps.append(
            {"institution": name, "text": f"{name}: {reason}" if name else reason}
        )

    for name, names in ledgers.items():
        own = [row for row in rows if row.account in names]
        if any(row.currency != "EUR" for row in own):
            raise ValueError(f"{name}: a ledger account has non-EUR rows.")
        if not names:
            gap(name, "No ledger account, so the income is unknown")
        elif not own:
            gap(name, f"No ledger rows in {year}, so the income is unknown")
        order = orders.get((name, year), {"missing": f"No tax entry for {year}"})
        if "missing" in order:
            gap(name, order["missing"])
            order = dict.fromkeys((*AMOUNTS, "as_of"))
            left = None
        else:
            left = order["order_eur"] - order["used_eur"]
            ordered += order["order_eur"]
            used += order["used_eur"]
        income, months = _income(own, year)
        institutions.append(
            {
                "name": name,
                **income,
                "order_eur": _money(order["order_eur"]),
                "used_eur": _money(order["used_eur"]),
                "left_eur": _money(left),
                "stock_loss_eur": _money(order["stock_loss_eur"]),
                "other_loss_eur": _money(order["other_loss_eur"]),
                "status_as_of": order["as_of"] and order["as_of"].isoformat(),
                "months": months,
            }
        )

    unassigned = None if allowance is None else allowance - ordered
    if unassigned is None:
        gap(None, "No allowance_eur in the accounts file")
    elif unassigned < 0:
        gap(None, f"The orders exceed the allowance by {_money(-unassigned)} EUR")
    return {
        "year": year,
        "as_of": today.isoformat(),
        "complete": not gaps,
        "allowance_eur": _money(allowance),
        "ordered_eur": _money(ordered),
        "used_eur": _money(used),
        "unassigned_eur": _money(unassigned),
        "institutions": institutions,
        "gaps": gaps,
    }


def render(report, paint):
    def known(value):
        return value or "unknown"

    unassigned = known(report["unassigned_eur"])
    if report["unassigned_eur"] and any(
        row["order_eur"] is None for row in report["institutions"]
    ):
        unassigned = f"at most {unassigned}"
    out = [
        paint(f"Tax year {report['year']} as of {report['as_of']}", "bold"),
        f"Allowance {known(report['allowance_eur'])} EUR"
        f" | ordered {report['ordered_eur']} | used {report['used_eur']}"
        f" | unassigned {unassigned}",
    ]
    if not report["complete"]:
        out.append(paint("Incomplete. See Gaps.", "yellow"))
    out += ["", *table(
        ["Institution", "Interest", "Dividends", "Tax booked", "Rows to"],
        [
            [
                row["name"],
                known(row["interest_eur"]),
                known(row["dividends_eur"]),
                known(row["tax_booked_eur"]),
                row["income_to"] or "–",
            ]
            for row in report["institutions"]
        ],
        paint,
    )]  # fmt: skip
    out += [f"  {AS_BOOKED}"]
    out += ["", *table(
        ["Institution", "Order", "Used", "Left", "Share loss", "Other loss", "Status"],
        [
            [
                row["name"],
                known(row["order_eur"]),
                known(row["used_eur"]),
                known(row["left_eur"]),
                known(row["stock_loss_eur"]),
                known(row["other_loss_eur"]),
                row["status_as_of"] or "–",
            ]
            for row in report["institutions"]
        ],
        paint,
    )]  # fmt: skip
    if report["gaps"]:
        out += ["", paint("Gaps", "bold")]
        out += [f"  {gap['text']}" for gap in report["gaps"]]
    return "\n".join(out)


def cmd_tax_year(args):
    ledger_dir, accounts = accounts_file.paths(args)
    today = date.today()
    year = today.year if args.year is None else args.year
    report = tax_year(accounts, ledger_dir, year, today)
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
