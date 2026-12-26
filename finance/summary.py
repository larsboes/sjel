"""Cash-flow summary of the yearly ledger and the summary command."""

from __future__ import annotations

import argparse
import json
from collections import defaultdict
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Sequence

from cash_checks import TRANSFER_WINDOW_DAYS, recurring_charges, unmatched_transfers
from coverage_report import coverage, dashboard, update_note
from finance_io import parse_date_str, quantize_money
from ledger_store import LedgerRow, default_ledger_dir, load_vault_ledger

FIXED_EXPENSE_PREFIXES = (
    "expenses:housing",
    "expenses:subscriptions",
    "expenses:insurance",
    "expenses:utilities",
    "expenses:telecom",
    "expenses:banking",
    "expenses:tax",
)


def classify_cashflow_bucket(category: str) -> str:
    """Separate living expenses from income, transfers/repayments, and investments."""
    cat = category.strip().lower()
    if cat.startswith("equity:"):
        return "opening"
    if cat.startswith("income:"):
        return "income"
    if cat.startswith("transfers:investment") or cat.startswith("assets:broker:"):
        return "investment"
    if cat.startswith(("assets:", "liabilities:", "transfers:")):
        return "transfer"
    if cat.startswith(FIXED_EXPENSE_PREFIXES):
        return "fixed"
    return "discretionary"


def summarize_vault_ledger(
    rows: Sequence[LedgerRow],
    *,
    year: int | None = None,
    date_from: date | None = None,
    date_to: date | None = None,
    account: str | None = None,
    cash_reserve: Decimal | None = None,
    target_reserve_months: int = 6,
    statements: Path | None = None,
) -> dict[str, Any]:
    """Compute monthly income, fixed vs discretionary living spend, transfers, savings rate, and runway."""
    acct_filter = account.strip().lower() if account else None
    filtered: list[LedgerRow] = []
    for r in rows:
        if year is not None and r.txn_date.year != year:
            continue
        if date_from is not None and r.txn_date < date_from:
            continue
        if date_to is not None and r.txn_date > date_to:
            continue
        if acct_filter and r.account != acct_filter:
            continue
        filtered.append(r)

    check = coverage(filtered, year, date_from, date_to, statements, acct_filter)
    if cash_reserve is not None and (not cash_reserve.is_finite() or cash_reserve < 0):
        raise ValueError("Cash reserve must be finite and nonnegative.")
    if target_reserve_months < 0:
        raise ValueError("Reserve months cannot be negative.")
    monthly: dict[str, dict[str, Decimal]] = defaultdict(
        lambda: {
            "income": Decimal("0"),
            "fixed": Decimal("0"),
            "discretionary": Decimal("0"),
            "uncategorized": Decimal("0"),
            "transfers": Decimal("0"),
            "investments": Decimal("0"),
            "count": Decimal("0"),
        }
    )
    by_category: dict[str, Decimal] = defaultdict(Decimal)
    uncat_count = 0
    uncat_total = Decimal("0")
    salary_months = set()

    for r in filtered:
        month = r.txn_date.strftime("%Y-%m")
        m = monthly[month]
        m["count"] += 1
        bucket = classify_cashflow_bucket(r.category)
        if bucket == "opening":
            continue
        if bucket == "income":
            m["income"] += r.amount
            if r.category == "income:salary" and r.amount > 0:
                salary_months.add(month)
        elif bucket == "transfer":
            m["transfers"] += r.amount
        elif bucket == "investment":
            m["investments"] += -r.amount
        elif bucket == "fixed":
            spend = -r.amount
            m["fixed"] += spend
            by_category[r.category] += spend
        else:
            spend = -r.amount
            m["discretionary"] += spend
            by_category[r.category] += spend
            if r.category.endswith(":uncategorized"):
                m["uncategorized"] += spend
                uncat_count += 1
                uncat_total += spend

    month_rows: list[dict[str, Any]] = []
    tot_income = Decimal("0")
    tot_fixed = Decimal("0")
    tot_disc = Decimal("0")
    tot_transfers = Decimal("0")
    tot_inv = Decimal("0")

    for month in sorted(monthly.keys()):
        m = monthly[month]
        living = quantize_money(m["fixed"] + m["discretionary"])
        net_cash = quantize_money(m["income"] - living)
        savings_rate: str | None = None
        if month in salary_months and m["income"] > 0:
            savings_rate = (
                f"{quantize_money((net_cash / m['income']) * Decimal('100')):.1f}"
            )
        tot_income += m["income"]
        tot_fixed += m["fixed"]
        tot_disc += m["discretionary"]
        tot_transfers += m["transfers"]
        tot_inv += m["investments"]
        month_rows.append(
            {
                "month": month,
                "transactions": int(m["count"]),
                "income": f"{quantize_money(m['income']):.2f}",
                "fixed": f"{quantize_money(m['fixed']):.2f}",
                "discretionary": f"{quantize_money(m['discretionary']):.2f}",
                "living": f"{living:.2f}",
                "uncategorized": f"{quantize_money(m['uncategorized']):.2f}",
                "transfers": f"{quantize_money(m['transfers']):.2f}",
                "investments": f"{quantize_money(m['investments']):.2f}",
                "net_savings": f"{net_cash:.2f}",
                "savings_rate_pct": savings_rate,
            }
        )

    n_months = max(len(month_rows), 1)
    tot_living = quantize_money(tot_fixed + tot_disc)
    avg_income = quantize_money(tot_income / Decimal(n_months))
    avg_living = quantize_money(tot_living / Decimal(n_months))
    avg_surplus = quantize_money(avg_income - avg_living)

    overall_savings_rate: str | None = None
    if tot_income > 0 and check["salary_complete"]:
        overall_savings_rate = f"{quantize_money(((tot_income - tot_living) / tot_income) * Decimal('100')):.1f}"

    liquidity: dict[str, Any] | None = None
    if cash_reserve is not None and avg_living > 0 and check["salary_complete"]:
        runway = quantize_money(cash_reserve / avg_living)
        target_eur = quantize_money(avg_living * Decimal(target_reserve_months))
        gap = quantize_money(cash_reserve - target_eur)
        liquidity = {
            "cash_reserve": f"{quantize_money(cash_reserve):.2f}",
            "avg_monthly_living": f"{avg_living:.2f}",
            "runway_months": f"{runway:.1f}",
            "target_months": target_reserve_months,
            "target_reserve": f"{target_eur:.2f}",
            "reserve_gap": f"{gap:.2f}",
        }

    top_categories = [
        {
            "category": cat,
            "total": f"{quantize_money(val):.2f}",
            "monthly_avg": f"{quantize_money(val / Decimal(n_months)):.2f}",
        }
        for cat, val in sorted(by_category.items(), key=lambda kv: kv[1], reverse=True)
    ]

    transfers = [
        r for r in filtered if classify_cashflow_bucket(r.category) == "transfer"
    ]
    unmatched = unmatched_transfers(transfers, TRANSFER_WINDOW_DAYS)
    through = date_to or max((r.txn_date for r in filtered), default=date.min)
    ready = bool(
        check["matched"]
        and not acct_filter
        and filtered
        and not unmatched
        and all(m["salary"] for m in check["months"])
        and not any(r.category.endswith(":uncategorized") for r in filtered)
    )
    return {
        "coverage": check,
        "decision_ready": ready,
        "unmatched_transfer_ids": unmatched,
        "recurring_candidates": recurring_charges(filtered, through),
        "basis": "statement_checked" if ready else "observed_rows_only",
        "transactions": len(filtered),
        "months_covered": len(month_rows),
        "has_salary": bool(salary_months),
        "totals": {
            "income": f"{quantize_money(tot_income):.2f}",
            "fixed": f"{quantize_money(tot_fixed):.2f}",
            "discretionary": f"{quantize_money(tot_disc):.2f}",
            "living": f"{tot_living:.2f}",
            "transfers": f"{quantize_money(tot_transfers):.2f}",
            "investments": f"{quantize_money(tot_inv):.2f}",
            "net_savings": f"{quantize_money(tot_income - tot_living):.2f}",
            "savings_rate_pct": overall_savings_rate,
        },
        "monthly_average": {
            "income": f"{avg_income:.2f}",
            "living": f"{avg_living:.2f}",
            "investable_surplus": f"{avg_surplus:.2f}" if ready else None,
        },
        "uncategorized": {
            "count": uncat_count,
            "total": f"{quantize_money(uncat_total):.2f}",
        },
        "liquidity": liquidity,
        "months": month_rows,
        "categories": top_categories,
    }


def cmd_summary(args: argparse.Namespace) -> int:
    ledger_dir = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    )
    rows = load_vault_ledger(ledger_dir)
    date_from = parse_date_str(args.date_from) if args.date_from else None
    date_to = parse_date_str(args.date_to) if args.date_to else None
    cash_reserve = (
        Decimal(str(args.cash_reserve)) if args.cash_reserve is not None else None
    )

    report = summarize_vault_ledger(
        rows,
        year=args.year,
        date_from=date_from,
        date_to=date_to,
        account=args.account,
        cash_reserve=cash_reserve,
        target_reserve_months=args.target_reserve_months,
        statements=args.statements,
    )
    if args.dashboard:
        if args.account or args.date_from or args.date_to:
            raise ValueError("Select a year or all years for the dashboard.")
        body = dashboard(report)
        if args.apply:
            update_note(ledger_dir, body)
        if not args.json:
            print(body)
            return 0
    elif args.apply:
        raise ValueError("--apply requires --dashboard.")

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0

    if not report["transactions"]:
        print(f"No transactions found in {ledger_dir}.")
        return 0

    scope = f"year {args.year}" if args.year else "all years"
    print(
        f"Ledger summary ({scope} · {report['transactions']} txns across {report['months_covered']} month(s))"
    )
    if not report["decision_ready"]:
        print(
            "Observed rows only. Check statements, transfers, income coverage and categories before planning."
        )
    if report["unmatched_transfer_ids"]:
        print(f"Transfer legs to review: {len(report['unmatched_transfer_ids'])}")
    checked = sum(m["matched"] for m in report["coverage"]["months"])
    print(
        f"Statement checks: {checked}/{len(report['coverage']['months'])} months match."
    )
    t = report["totals"]
    avg = report["monthly_average"]
    sr = (
        f"{t['savings_rate_pct']}%"
        if t["savings_rate_pct"] is not None
        else "n/a (salary incomplete)"
    )
    print(
        f"Totals: income {t['income']} EUR | living {t['living']} EUR "
        f"(fixed {t['fixed']}, discretionary {t['discretionary']}) | savings rate {sr}"
    )
    print(
        f"Excluded from living: transfers/repayments {t['transfers']} EUR | investments {t['investments']} EUR"
    )
    print(
        f"Monthly avg: income {avg['income']} EUR | living {avg['living']} EUR | "
        f"investable surplus (EUR): {avg['investable_surplus'] or 'unavailable'}"
    )
    if report["uncategorized"]["count"] > 0:
        print(
            f"Uncategorized: {report['uncategorized']['count']} rows ({report['uncategorized']['total']} EUR)"
        )
    if report["liquidity"]:
        liq = report["liquidity"]
        print(
            f"Liquidity: reserve {liq['cash_reserve']} EUR = {liq['runway_months']} mo runway "
            f"(target {liq['target_months']} mo = {liq['target_reserve']} EUR, gap {liq['reserve_gap']} EUR)"
        )

    print("\nMonthly cash flow:")
    print(
        "  Month      Income      Fixed     Discret.     Living   Transfers   Sav.Rate"
    )
    for m in report["months"]:
        rate = (
            f"{m['savings_rate_pct']}%" if m["savings_rate_pct"] is not None else "n/a"
        )
        print(
            f"  {m['month']}  {m['income']:>9}  {m['fixed']:>9}  {m['discretionary']:>9}  "
            f"{m['living']:>9}  {m['transfers']:>10}  {rate:>8}"
        )

    if report["recurring_candidates"]:
        print("\nPossible recurring charges, not confirmed obligations:")
        for charge in report["recurring_candidates"]:
            print(
                f"  {charge['next_date']}  {charge['last_eur']} EUR  {charge['description']}"
                f" (change {charge['change_eur']} EUR)"
            )

    print("\nTop expense categories:")
    for c in report["categories"][:12]:
        print(f"  - {c['category']:<36} {c['total']:>9} EUR ({c['monthly_avg']:>8}/mo)")
    return 0
