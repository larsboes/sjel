"""Spread the owner's monthly amount by the owner's target weights, without a sale.

The planner of `allocate` calculates. Without a complete policy and complete data there are no amounts.
"""

import json
import sys
from datetime import date
from decimal import Decimal

import accounts_file
from networth import net_worth, securities_gaps
from overview import Paint, table, use_color
from planning import compute_contribution_plan
from policy import custodian_blockers, policy_beside
from targets import all_classed, shares_after, targets

MODEL = (
    "Arithmetic of your own plan, not advice. It uses the reserve written in the plan and ignores"
    " taxes, spreads and prices after the last snapshot."
)
# What `allocate` asks for in addition, and what a snapshot cannot supply.
UNCHECKED = (
    "The holdings are not compared with a statement.",
    "The amount is not compared with your income and spending.",
)


def _gaps(worth, mix, policy):
    """Why the present data cannot carry an amount."""
    gaps = securities_gaps(worth)
    if not Decimal(mix["securities_eur"]):
        return [*gaps, "There are no securities yet."]
    if not all_classed(mix):
        gaps.append(f"{mix['unmapped_pct']}% of the securities have no class.")
    gaps += [
        f"The class {row['name']} is not in your target weights."
        for row in mix["classes"]
        if not row["in_plan"]
    ]
    brokers = {
        row["institution"] or row["name"]
        for row in worth["accounts"]
        if row["kind"] == "securities" and row["value_eur"] is not None
    }
    return gaps + custodian_blockers(policy, brokers)


def _amounts(policy, mix):
    values = {row["name"]: Decimal(row["value_eur"]) for row in mix["classes"]}
    plan = compute_contribution_plan(policy, values)
    split = plan["scenarios"]["buy_only_rebalance"]
    amounts = {name: Decimal(value) for name, value in split["orders"].items()}
    after = shares_after(mix["classes"], amounts)
    return {
        "monthly_eur": plan["monthly_contribution"],
        "to_reserve_eur": plan["cash_holdback"],
        "to_invest_eur": plan["investable"],
        "fees_eur": split["fees"],
        "unspent_eur": split["unspent"],
        "drift_before_pp": plan["before_drift_pct"],
        "drift_after_pp": split["after_drift_pct"],
        "classes": [
            {
                "name": row["name"],
                "amount_eur": f"{amounts.get(row['name'], Decimal(0)):.2f}",
                "actual_pct": row["actual_pct"],
                "after_pct": after[row["name"]],
                "target_pct": row["target_pct"],
            }
            for row in mix["classes"]
        ],
    }


def month_plan(accounts_path, ledger_dir, today):
    worth = net_worth(accounts_path, ledger_dir, today, detail=True)
    mix = targets(accounts_path, ledger_dir, today, worth)
    policy = policy_beside(accounts_path)
    # The gaps in the data matter only once the owner has decided.
    gaps = _gaps(worth, mix, policy) if mix["policy"]["ready"] else []
    ready = mix["policy"]["ready"] and not gaps
    return {
        "as_of": today.isoformat(),
        "missing": mix["policy"]["missing"],
        "problems": mix["policy"]["problems"],
        "gaps": gaps,
        "amounts": _amounts(policy, mix) if ready else None,
        "unchecked": list(UNCHECKED),
        "model": MODEL,
    }


def render(report, paint):
    out = [paint(f"This month's money as of {report['as_of']}", "bold")]
    if amounts := report["amounts"]:
        out += [
            f"Monthly {amounts['monthly_eur']} EUR | to the reserve {amounts['to_reserve_eur']}"
            f" | to invest {amounts['to_invest_eur']} | fees {amounts['fees_eur']}"
            f" | left over {amounts['unspent_eur']}",
            f"Distance from the plan {amounts['drift_before_pp']} pp, then {amounts['drift_after_pp']} pp",
            "",
            *table(
                ["Class", "EUR", "Now", "Then", "Target"],
                [
                    [
                        row["name"],
                        row["amount_eur"],
                        *(f"{row[key]}%" for key in ("actual_pct", "after_pct", "target_pct")),
                    ]
                    for row in amounts["classes"]
                ],
                paint,
            ),
            "",
            report["model"],
            *report["unchecked"],
        ]  # fmt: skip
        return "\n".join(out)
    out.append("No amounts yet.")
    out += [f"  Decide: {row['text']} ({row['key']})" for row in report["missing"]]
    out += [f"  {text}" for text in report["problems"] + report["gaps"]]
    return "\n".join(out)


def cmd_month_plan(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = month_plan(accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
