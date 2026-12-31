"""What it would mean to sell a quarter, a half or all of a position of the sale plan today.

`sale-plan` calculates. This report gives it the newest value of the holding and the newest exemption order,
so an old price in the plan file does not count.
"""

import json
import sys
import tomllib
from datetime import date
from decimal import Decimal, DecimalException
from pathlib import Path

import accounts_file
from networth import _money, net_worth, securities_gaps
from overview import STALE_DAYS, Paint, table, use_color
from sale_plan import compare
from targets import all_classed, shares_after, targets
from tax_year import tax_year

SHARES = (25, 50, 100)
# The broker adds fees to its cost, so the lots can differ a little.
COST_TOLERANCE = Decimal("0.02")
MODEL = (
    "An estimate at the last known price. It ignores fees, spreads, foreign tax, the advance lump sum"
    " of funds, other sales this year and your personal tax rate."
)


def _same(left, right):
    return str(left).strip().casefold() == str(right).strip().casefold()


def _holding(entry, worth):
    """The one holding that this position means, or the reason why there is none."""
    if "isin" not in entry:
        raise ValueError("Add its isin to the sale plan.")
    accounts = {row["id"]: row for row in worth["accounts"]}
    isin = accounts_file.text(entry["isin"], "isin").upper()
    found = [
        row
        for row in worth["positions"]
        if row["isin"] == isin
        and _same(
            accounts[row["account"]]["institution"] or accounts[row["account"]]["name"],
            entry["institution"],
        )
    ]
    if len(found) != 1:
        raise ValueError("The newest data has no such holding at this institution.")
    if accounts[found[0]["account"]]["stale"]:
        raise ValueError("The value of the holding is old.")
    if found[0]["gain_eur"] is None:
        raise ValueError("The cost of the holding is unknown.")
    return found[0]


def _order(entry, tax, today):
    """The exemption order and loss pots of the bank, for `sale-plan`."""
    own = [row for row in tax["institutions"] if _same(row["name"], entry["institution"])]  # fmt: skip
    if not own or own[0]["order_eur"] is None:
        raise ValueError(f"The exemption order for {tax['year']} is unknown.")
    row = own[0]
    if (today - date.fromisoformat(row["status_as_of"])).days > STALE_DAYS:
        raise ValueError(f"The exemption order is from {row['status_as_of']}.")
    losses = ("stock_loss_eur", "other_loss_eur")
    return {
        "institution": entry["institution"],
        "year": tax["year"],
        **{key: Decimal(row[key]) for key in ("order_eur", "used_eur")},
        **{key: Decimal(row[key] or 0) for key in losses},
    }, all(row[key] is not None for key in losses)


def _with_value(entry, holding):
    """The position with its newest value. Lots must agree with the cost that the broker reports."""
    value, gain = Decimal(holding["value_eur"]), Decimal(holding["gain_eur"])
    given = {key: entry[key] for key in ("id", "institution", "pot", "exempt_pct") if key in entry}  # fmt: skip
    if "lots" not in entry:
        return given | {"value_eur": value, "gain_eur": gain}, None
    if any(not isinstance(lot, list) or len(lot) != 3 for lot in entry["lots"]):
        raise ValueError("Write each lot as date, units and unit cost.")
    units = sum((Decimal(count) for _, count, _ in entry["lots"]), Decimal(0))
    cost = sum((Decimal(count) * Decimal(each) for _, count, each in entry["lots"]), Decimal(0))  # fmt: skip
    if units <= 0 or abs(cost - (value - gain)) > cost * COST_TOLERANCE:
        raise ValueError("The lots in the sale plan do not match the cost of the holding.")  # fmt: skip
    return given | {"price_eur": value / units, "lots": entry["lots"]}, units


def _position(entry, plan, worth, mix, tax, today):
    holding = _holding(entry, worth)
    order, losses_known = _order(entry, tax, today)
    position, units = _with_value(entry, holding)
    allowance = tax["allowance_eur"]
    if allowance is None:
        raise ValueError("The accounts file has no allowance_eur.")
    sale = [entry["id"], "all", tax["year"], entry["institution"]]
    shares = SHARES if units else (100,)
    results = compare(
        {
            "allowance_eur": Decimal(allowance),
            "church_tax_pct": plan.get("church_tax_pct", 0),
            "tax_years": [order],
            "positions": [position],
            "scenarios": {
                share: [[sale[0], "all" if share == 100 else units * share / 100, *sale[2:]]]
                for share in shares
            },
        }
    )  # fmt: skip
    name = next(row["class"] for row in mix["holdings"] if row["isin"] == holding["isin"])  # fmt: skip
    # Without every class and every depot, the shares would be wrong.
    known = all_classed(mix) and not securities_gaps(worth)
    steps = []
    for share, result in results.items():
        after = shares_after(mix["classes"], {name: -result["proceeds"]}) if known else {}  # fmt: skip
        steps.append(
            {
                "share_pct": share,
                "proceeds_eur": _money(result["proceeds"]),
                "gain_eur": _money(result["gain"]),
                "tax_eur": _money(result["withheld"]),
                "after_tax_eur": _money(result["proceeds"] - result["withheld"]),
                "order_left_eur": _money(order["order_eur"] - result["years"][0]["used"]),
                "mix": [
                    {
                        "name": row["name"],
                        "actual_pct": row["actual_pct"],
                        "after_pct": after[row["name"]],
                        "target_pct": row["target_pct"],
                    }
                    for row in mix["classes"]
                ]
                if after
                else [],
            }
        )  # fmt: skip
    notes = []
    if not units:
        notes.append(
            "Without lots in the sale plan, only a whole sale can be estimated."
        )
    if not losses_known:
        notes.append("A loss balance is unknown and counts as 0.")
    if not known:
        notes.append("The mix is unknown, because a class or a depot is missing or old.")  # fmt: skip
    return steps, notes


def sale_steps(accounts_path, ledger_dir, today):
    worth = net_worth(accounts_path, ledger_dir, today, detail=True)
    report = {
        "as_of": today.isoformat(),
        "positions": [],
        "problem": None,
        "model": MODEL,
    }
    if not worth["sale_plan"]:
        return report | {
            "problem": "There is no sale plan. Name its file as sale_plan in accounts.toml."
        }
    # A mistake in this file must not stop the other finance reports.
    try:
        plan = tomllib.loads(
            Path(worth["sale_plan"]).read_text(encoding="utf-8"), parse_float=Decimal
        )
        entries = accounts_file.tables(plan.get("positions", []), "positions")
        names = [accounts_file.text(entry["id"], "id") for entry in entries]
    except (OSError, ValueError, KeyError, TypeError):
        return report | {"problem": "The sale plan cannot be read. Run finance sale-plan."}  # fmt: skip
    mix = targets(accounts_path, ledger_dir, today, worth)
    tax = tax_year(accounts_path, ledger_dir, today.year, today)
    for name, entry in zip(names, entries):
        problem, steps, notes = None, [], []
        try:
            steps, notes = _position(entry, plan, worth, mix, tax, today)
        except (ValueError, DecimalException) as exc:
            problem = str(exc) or "A number in the sale plan cannot be read."
        except (KeyError, TypeError):
            problem = "The sale plan entry is not complete. Run finance sale-plan."
        report["positions"].append(
            {"name": name, "problem": problem, "steps": steps, "notes": notes}
        )
    return report


def render(report, paint):
    out = [paint(f"What a sale would mean as of {report['as_of']}", "bold")]
    out.append(report["problem"] or report["model"])
    for row in report["positions"]:
        out += ["", paint(row["name"], "bold", "cyan")]
        if row["problem"]:
            out.append(f"  Cannot say. {row['problem']}")
            continue
        out += table(
            ["Sell", "Proceeds", "Gain", "Tax", "After tax", "Order left"],
            [
                [
                    f"{step['share_pct']}%",
                    *(
                        step[key]
                        for key in ("proceeds_eur", "gain_eur", "tax_eur", "after_tax_eur", "order_left_eur")
                    ),
                ]
                for step in row["steps"]
            ],
            paint,
        )  # fmt: skip
        out += [f"  {note}" for note in row["notes"]]
    return "\n".join(out)


def cmd_sale_steps(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = sale_steps(accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
