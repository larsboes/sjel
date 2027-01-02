#!/usr/bin/env python3
"""Local cash ledger, portfolio analysis and planning CLI."""

from __future__ import annotations

import argparse
import csv
import json
import sys
from collections import defaultdict
from dataclasses import replace
from datetime import date
from decimal import Decimal, DecimalException
from pathlib import Path
from typing import Any, Sequence

import categorize
import edit
import inbox
import proposals
from broker_daily import cmd_broker_daily
from broker_returns import cmd_broker_returns
from cash_checks import TRANSFER_WINDOW_DAYS
from hledger import cmd_csv_review, cmd_subscriptions
from holdings import (
    check_positions,
    consolidate_holdings,
    fund_diagnostics,
    read_holdings,
)
from importers import BankRow
from ledger_import import cmd_ledger_import
from ledger_store import LedgerRow, default_ledger_dir, load_vault_ledger, save_years
from networth import cmd_networth
from overview import cmd_overview
from performance import cmd_performance
from flows import cmd_flows
from guide import cmd_guide
from month_plan import cmd_month_plan
from plan import cmd_plan
from planning import compute_contribution_plan
from policy import allocation_blockers, cmd_policy_check, load_policy
from projection import cmd_project
from risk import cmd_risk
from rules import RulesConfig, classify_row, load_rules_config
from rules_check import cmd_rules_check
from sale_plan import cmd_sale_plan
from sale_steps import cmd_sale_steps
from scalable import cmd_scalable
from scalable_fetch import cmd_scalable_fetch
from sources import cmd_sources
from summary import cmd_summary, summarize_vault_ledger
from targets import cmd_targets, instrument_classes
from themes import cmd_themes
from tax_review import cmd_tax_review
from tax_returns import cmd_tax_returns
from tax_year import cmd_tax_year
from worth_history import MONTHS, cmd_worth_history


# ---------------------------------------------------------------------------
# Recategorization
# ---------------------------------------------------------------------------


def recategorize_vault_ledger(
    ledger_dir: Path,
    config: RulesConfig,
    *,
    year: int | None = None,
    include_categorized: bool = False,
    apply: bool = False,
) -> dict[str, Any]:
    """Re-apply classification rules to the yearly CSV files (uncategorized rows only by default)."""
    directory = ledger_dir.parent if ledger_dir.is_file() else ledger_dir
    existing = load_vault_ledger(directory)
    grouped = defaultdict(list)
    pending = {}
    for row in existing:
        path = directory / f"{row.txn_date.year:04d}.csv"
        if (year is None or year == row.txn_date.year) and (
            ledger_dir == directory or path == ledger_dir
        ):
            grouped[path].append(row)

    changes: list[dict[str, Any]] = []
    remaining_uncategorized = 0
    total_scanned = 0

    for fpath, rows in grouped.items():
        file_changed = False
        updated_rows: list[LedgerRow] = []
        for idx, r in enumerate(rows, start=2):
            total_scanned += 1
            is_uncat = r.category.endswith(":uncategorized")
            if not include_categorized and not is_uncat:
                updated_rows.append(r)
                continue
            bank_row = BankRow(
                row_number=idx,
                txn_date=r.txn_date,
                payee=r.description,
                description=r.description,
                amount=r.amount,
                currency=r.currency,
            )
            counter, _payee, matched_rule, _tags = classify_row(bank_row, config)
            new_cat = counter.lower()
            if matched_rule and new_cat != r.category:
                changes.append(
                    {
                        "file": fpath.name,
                        "date": r.txn_date.isoformat(),
                        "account": r.account,
                        "amount": f"{r.amount:.2f}",
                        "description": r.description,
                        "old_category": r.category,
                        "new_category": new_cat,
                        "rule": matched_rule,
                    }
                )
                updated_rows.append(replace(r, category=new_cat))
                file_changed = True
            else:
                if is_uncat:
                    remaining_uncategorized += 1
                updated_rows.append(r)

        if apply and file_changed:
            pending[int(fpath.stem)] = updated_rows
    if pending:
        save_years(directory, existing, pending)
    return {
        "ledger_dir": str(ledger_dir),
        "applied": apply,
        "total_scanned": total_scanned,
        "matched_count": len(changes),
        "remaining_uncategorized": remaining_uncategorized,
        "changes": changes,
    }


def cmd_recategorize(args: argparse.Namespace) -> int:
    ledger_dir = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    )
    config = load_rules_config(Path(args.rules))
    result = recategorize_vault_ledger(
        ledger_dir,
        config,
        year=args.year,
        include_categorized=args.all,
        apply=args.apply,
    )
    if args.json:
        print(json.dumps(result, indent=2, ensure_ascii=False))
        return 0

    mode = "APPLIED" if args.apply else "PREVIEW (read-only)"
    print(
        f"[{mode}] Scanned {result['total_scanned']} rows: "
        f"{result['matched_count']} would change, {result['remaining_uncategorized']} remain uncategorized."
    )
    for ch in result["changes"][:25]:
        print(
            f"  ~ {ch['file']} {ch['date']} {ch['amount']:>8}  "
            f"{ch['old_category']} -> {ch['new_category']}  ({ch['description']})"
        )
    if len(result["changes"]) > 25:
        print(f"  … and {len(result['changes']) - 25} more")
    if not args.apply and result["matched_count"] > 0:
        print("\nAdd --apply to update the yearly CSV files.")
    return 0


# ---------------------------------------------------------------------------
# Investment reports
# ---------------------------------------------------------------------------


def cmd_portfolio(args: argparse.Namespace) -> int:
    all_holdings = read_holdings(args.holdings)
    position_check = check_positions(all_holdings, args.check_positions)

    def read_map(path):
        data = json.loads(
            Path(path).expanduser().read_text(encoding="utf-8"), parse_float=Decimal
        )
        if not isinstance(data, dict):
            raise ValueError("Supply a JSON object for fund data.")
        return data

    report = consolidate_holdings(
        all_holdings,
        concentration_limit_pct=Decimal(str(args.concentration_limit)),
        etf_lookthrough=read_map(args.etf_holdings) if args.etf_holdings else None,
    )
    report["position_check"] = position_check
    if args.fund_data:
        report["fund_data"] = fund_diagnostics(report, read_map(args.fund_data))

    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0

    perf = (
        f"cost {report['total_cost_basis']} EUR | unrealized {report['total_unrealized_gain']} EUR ({report['total_unrealized_gain_pct']}%)"
        if report["performance_known"]
        else "historical performance unknown (missing acquisition cost)"
    )
    print(
        f"Portfolio ({report['positions_count']} position(s) · total {report['total_market_value']} EUR)"
    )
    print(f"Statement date: {position_check['as_of'] or 'not checked'}")
    print(f"Cost and gain: {perf}")

    print("\nAllocation by asset class:")
    for a in report["allocation"]:
        print(
            f"  - {a['asset_class']:<24} {a['market_value']:>10} EUR  ({a['weight_pct']:>6}%)"
        )

    print("\nPositions:")
    for p in report["positions"]:
        brokers = ", ".join(p["brokers"])
        gain_note = (
            f" | P&L {p['unrealized_gain']} ({p['unrealized_gain_pct']}%)"
            if p["performance_known"]
            else " | P&L unknown"
        )
        print(
            f"  - {p['isin']:<14} {p['name']:<28} {p['market_value']:>10} {p['currency']} "
            f"({p['weight_pct']:>5}%) [{p['asset_class']}] ({brokers}){gain_note}"
        )

    if report["concentration_warnings"]:
        print("\nConcentration warnings:")
        for w in report["concentration_warnings"]:
            print(f"  ! {w}")

    if report["lookthrough_coverage_pct"] is not None:
        print(
            f"\nMapped exposure: {report['lookthrough_coverage_pct']}% of holdings (top 10):"
        )
        for lt in report["lookthrough"][:10]:
            print(
                f"  - {lt['component']:<28} {lt['value']:>10} EUR ({lt['weight_pct']:>5}%)"
            )
        print(f"Components held through multiple positions: {len(report['overlap'])}")
    for dimension, result in report.get("fund_data", {}).items():
        if dimension == "fees":
            print(
                f"Annual costs: {result['known_annual_eur'] or 'unknown'} EUR"
                f" on {result['coverage_pct']}% of holdings"
            )
            if result["weighted_pct"] is not None:
                print(f"Weighted fee: {result['weighted_pct']}%")
        else:
            print(
                f"{dimension.removesuffix('_pct').title()} coverage: {result['coverage_pct']}%"
            )
            for row in result["rows"][:10]:
                print(f"  - {row['component']}: {row['weight_pct']}%")
    return 0


def _check_budget(args, plan, policy, position_check):
    if not any((args.statements, args.date_from, args.date_to, args.ledger_dir)):
        return None
    if not all(
        (args.statements, args.date_from, args.date_to, position_check["matched"])
    ):
        raise ValueError(
            "Supply --statements, --from, --to and --check-positions together for a budget check."
        )
    start, end = date.fromisoformat(args.date_from), date.fromisoformat(args.date_to)
    if end.isoformat() != position_check["as_of"]:
        raise ValueError("Use the same closing date for cash flow and holdings.")
    directory = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    )
    report = summarize_vault_ledger(
        load_vault_ledger(directory),
        date_from=start,
        date_to=end,
        statements=args.statements,
    )
    if not report["decision_ready"]:
        raise ValueError(
            "Check statement coverage, salary, transfer pairs and categories in summary."
        )
    months = report["months_covered"]
    living = Decimal(report["totals"]["living"])
    savings = Decimal(report["totals"]["net_savings"])
    planned_living = Decimal(str(policy["monthly_living_expenses"])) * months
    if living <= 0 or planned_living < living:
        raise ValueError(
            "Check monthly spending. The policy must cover observed living costs."
        )
    if Decimal(plan["monthly_contribution"]) * months > savings - (
        planned_living - living
    ):
        raise ValueError(
            "The contribution exceeds average savings after planned living costs."
        )
    return {
        "from": start.isoformat(),
        "to": end.isoformat(),
        **report["monthly_average"],
    }


def cmd_allocate(args: argparse.Namespace) -> int:
    policy = load_policy(args.policy)
    if args.contribution is not None:
        policy["monthly_contribution"] = args.contribution
    if args.cash_reserve is not None:
        policy["cash_reserve"] = args.cash_reserve

    current_by_bucket: dict[str, Decimal] = defaultdict(Decimal)
    holdings = read_holdings(args.holdings)
    position_check = check_positions(holdings, args.check_positions)
    beside = Path(args.policy).expanduser().with_name("accounts.toml")
    accounts = Path(args.accounts).expanduser() if args.accounts else beside
    # The same source as `targets`. The class in the holdings file counts only without one.
    named = {} if args.by_isin else instrument_classes(accounts)
    for h in holdings:
        asset_class = named.get(h.isin.upper(), h.asset_class)
        key = h.isin.lower() if args.by_isin else asset_class.lower()
        current_by_bucket[key] += h.market_value

    plan = compute_contribution_plan(policy, current_by_bucket)
    plan["position_check"] = position_check
    plan["budget_check"] = _check_budget(args, plan, policy, position_check)
    blockers = allocation_blockers(
        policy, holdings, position_check, plan["budget_check"]
    )
    plan["decision_ready"] = not blockers
    plan["blockers"] = blockers
    withheld = bool(blockers) and not args.illustrate
    if withheld:
        for name in plan["scenarios"].keys() - {"keep_cash"}:
            del plan["scenarios"][name]
    if args.json:
        print(json.dumps(plan, indent=2, ensure_ascii=False))
        return 1 if withheld else 0
    if blockers:
        print("Not ready to act on:")
        for text in blockers:
            print(f"- {text}")
        if withheld:
            print("Orders withheld. Use --illustrate to print them as an example.")
            return 1

    curr = plan["currency"]
    print(
        f"Illustrative scenarios ({plan['monthly_contribution']} {curr}). Only explicit flat fees. No taxes."
    )
    if plan["budget_check"]:
        print(
            f"Average recorded savings: {plan['budget_check']['investable_surplus']} EUR before investments."
        )
    else:
        print("No cash-flow check. The contribution comes from the policy.")
    print(f"Statement date: {position_check['as_of'] or 'not checked'}")
    print(
        f"Liquidity: reserve {plan['cash_reserve']} {curr} vs required {plan['required_cash']} {curr} "
        f"(holdback {plan['cash_holdback']} {curr} -> investable {plan['investable']} {curr})"
    )
    print(
        f"Current portfolio: {plan['current_portfolio_total']} {curr} | drift from target: {plan['before_drift_pct']} pp"
    )

    sc = plan["scenarios"]
    kc = sc["keep_cash"]
    rw = f" ({kc['runway_months']} mo runway)" if kc["runway_months"] else ""
    print(
        f"\n1. Keep in cash: reserve -> {kc['new_cash_reserve']} {curr}{rw} | drift {kc['after_drift_pct']} pp"
    )

    labels = {
        "pro_rata": "Pro-rata",
        "buy_only_rebalance": "Buy-only rebalance",
        "savings_plan": "Savings plan",
    }
    for index, (key, label) in enumerate(labels.items(), 2):
        if key not in sc:
            continue
        result = sc[key]
        print(
            f"{index}. {label}: drift {result['after_drift_pct']} pp | fees {result['fees']} {curr}"
            f" | unspent {result['unspent']} {curr}"
        )
        for k, amt in result["orders"].items():
            print(f"   - {k:<24} {amt:>9} {curr}")
    return 0


# ---------------------------------------------------------------------------
# CLI parser
# ---------------------------------------------------------------------------


def build_parser() -> argparse.ArgumentParser:
    root_common = argparse.ArgumentParser(add_help=False)
    root_common.add_argument(
        "--json", action="store_true", help="Output machine-readable JSON"
    )

    sub_common = argparse.ArgumentParser(add_help=False)
    sub_common.add_argument(
        "--json",
        action="store_true",
        default=argparse.SUPPRESS,
        help="Output machine-readable JSON",
    )

    parser = argparse.ArgumentParser(
        prog="finance",
        description="Plaintext ledger (hledger / Markdown) companion CLI — read-only by default.",
        parents=[root_common],
    )
    sub = parser.add_subparsers(dest="command", required=True)

    p_csv = sub.add_parser(
        "csv-review",
        parents=[sub_common],
        help="Review bank CSV against rules and existing journal",
    )
    p_csv.add_argument("csv_file", help="Path to bank CSV export")
    p_csv.add_argument("--rules", help="Path to classification rules JSON or TOML file")
    p_csv.add_argument(
        "--journal", help="Path to existing hledger journal for duplicate detection"
    )
    p_csv.add_argument(
        "--output",
        help="Write proposed non-duplicate entries to a staging .journal file",
    )
    p_csv.add_argument(
        "--account", help="Bank asset account (default: Assets:Bank:Checking)"
    )
    p_csv.add_argument(
        "--default-expense",
        help="Fallback expense account (default: Expenses:Uncategorized)",
    )
    p_csv.add_argument(
        "--default-income",
        help="Fallback income account (default: Income:Uncategorized)",
    )
    p_csv.add_argument("--currency", help="Default currency code (default: EUR)")
    p_csv.add_argument(
        "--delimiter", help="CSV delimiter override (auto-detected by default)"
    )
    p_csv.add_argument(
        "--source",
        choices=("auto", "amex", "ing", "trade-republic", "scalable", "generic"),
        default="auto",
        help="Bank CSV format adapter (default: auto)",
    )
    p_csv.add_argument(
        "--date-order",
        choices=("dmy", "mdy"),
        default="dmy",
        help="Slash date order for ambiguous dates like 03/08/2026 (default: dmy)",
    )
    p_csv.add_argument(
        "--invert-sign", action="store_true", help="Flip transaction amount signs"
    )
    p_csv.add_argument(
        "--skip-rows",
        type=int,
        default=0,
        help="Leading metadata rows to skip before CSV header",
    )
    p_csv.add_argument(
        "--date-window",
        type=int,
        default=3,
        help="Days window for duplicate detection (default: 3)",
    )
    p_csv.add_argument(
        "--include-duplicates",
        action="store_true",
        help="Include flagged duplicates in staging output",
    )
    p_csv.add_argument("--date-col", help="CSV column name for date")
    p_csv.add_argument("--payee-col", help="CSV column name for payee/merchant")
    p_csv.add_argument("--desc-col", help="CSV column name for description/memo")
    p_csv.add_argument("--amount-col", help="CSV column name for signed amount")
    p_csv.add_argument("--debit-col", help="CSV column name for debit/outflow")
    p_csv.add_argument("--credit-col", help="CSV column name for credit/inflow")
    p_csv.add_argument("--currency-col", help="CSV column name for currency")

    p_imp = sub.add_parser(
        "ledger-import",
        parents=[sub_common],
        help="Preview or apply a bank CSV import into the yearly CSV ledger",
    )
    p_imp.add_argument(
        "csv_file",
        help="Path to bank CSV export (Amex, ING, Trade Republic, Scalable, or generic)",
    )
    p_imp.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p_imp.add_argument(
        "--source",
        choices=("auto", "amex", "ing", "trade-republic", "scalable", "generic"),
        default="auto",
        help="Bank CSV format adapter (default: auto)",
    )
    p_imp.add_argument(
        "--account",
        help="Target ledger account (e.g. liabilities:card:amex, assets:bank:ing)",
    )
    p_imp.add_argument(
        "--match-account",
        action="append",
        default=[],
        help="Additional existing ledger account label(s) to treat as the same account during reconciliation",
    )
    p_imp.add_argument("--rules", help="Path to classification rules JSON or TOML file")
    p_imp.add_argument(
        "--review", help="JSON map from incoming source ID to existing ID or new"
    )
    p_imp.add_argument(
        "--period-start", help="First statement date, inclusive (YYYY-MM-DD)"
    )
    p_imp.add_argument(
        "--period-end", help="Last statement date, inclusive (YYYY-MM-DD)"
    )
    p_imp.add_argument(
        "--default-expense",
        help="Fallback expense category (default: expenses:uncategorized)",
    )
    p_imp.add_argument(
        "--default-income",
        help="Fallback income category (default: income:uncategorized)",
    )
    p_imp.add_argument("--currency", help="Default currency code (default: EUR)")
    p_imp.add_argument(
        "--delimiter", help="CSV delimiter override (auto-detected by default)"
    )
    p_imp.add_argument(
        "--date-order",
        choices=("dmy", "mdy"),
        default="dmy",
        help="Slash date order for ambiguous dates (default: dmy)",
    )
    p_imp.add_argument(
        "--invert-sign", action="store_true", help="Flip transaction amount signs"
    )
    p_imp.add_argument(
        "--skip-rows",
        type=int,
        default=0,
        help="Leading metadata rows to skip before CSV header",
    )
    p_imp.add_argument(
        "--date-window",
        type=int,
        default=3,
        help="Days window for fuzzy duplicate detection (default: 3)",
    )
    p_imp.add_argument(
        "--transfer-window",
        type=int,
        default=TRANSFER_WINDOW_DAYS,
        help="Days window for cross-account transfer matching (default: %(default)s)",
    )
    p_imp.add_argument(
        "--opening-balance",
        type=Decimal,
        help="Optional statement opening balance to verify opening + net == closing",
    )
    p_imp.add_argument(
        "--closing-balance",
        type=Decimal,
        help="Optional statement closing balance to verify opening + net == closing",
    )
    p_imp.add_argument(
        "--apply",
        action="store_true",
        help="Write new rows after all import checks pass",
    )

    p_sum = sub.add_parser(
        "summary",
        parents=[sub_common],
        help="Summarize cash flow, living spend, savings rate, and liquidity runway",
    )
    p_sum.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p_sum.add_argument(
        "--year", type=int, help="Filter to one calendar year (e.g. 2026)"
    )
    p_sum.add_argument("--from", dest="date_from", help="Start date (YYYY-MM-DD)")
    p_sum.add_argument("--to", dest="date_to", help="End date (YYYY-MM-DD)")
    p_sum.add_argument("--account", help="Filter to one ledger account")
    p_sum.add_argument(
        "--statements", help="CSV with monthly account balances and transaction counts"
    )
    p_sum.add_argument(
        "--dashboard",
        action="store_true",
        help="Preview the Ledger.md statement dashboard",
    )
    p_sum.add_argument(
        "--apply",
        action="store_true",
        help="Update only the dashboard between the note markers",
    )
    p_sum.add_argument(
        "--cash-reserve",
        type=Decimal,
        help="Current liquid cash reserve in EUR for runway calculation",
    )
    p_sum.add_argument(
        "--target-reserve-months",
        type=int,
        default=6,
        help="Target emergency reserve in months of living spend (default: 6)",
    )

    p_ov = sub.add_parser(
        "overview",
        parents=[sub_common],
        help="Where you stand: data freshness, cash flow, categories, upcoming charges, next actions",
    )
    p_ov.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p_ov.add_argument(
        "--months",
        type=int,
        default=6,
        help="Complete calendar months to report (default: 6)",
    )
    p_ov.add_argument(
        "--to", dest="date_to", help="Report as of this date (default: today)"
    )
    p_ov.add_argument(
        "--statements", help="CSV with monthly account balances and transaction counts"
    )

    p_rec = sub.add_parser(
        "recategorize",
        parents=[sub_common],
        help="Re-apply rules.toml to uncategorized rows in the yearly CSV ledger",
    )
    p_rec.add_argument(
        "--rules", required=True, help="Path to classification rules JSON or TOML file"
    )
    p_rec.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p_rec.add_argument(
        "--year", type=int, help="Limit to one calendar year (e.g. 2026)"
    )
    p_rec.add_argument(
        "--all",
        action="store_true",
        help="Re-evaluate already-categorized rows too (default: uncategorized only)",
    )
    p_rec.add_argument(
        "--apply", action="store_true", help="Write updated categories back to YYYY.csv"
    )
    categorize.add_parser(sub, [sub_common])
    edit.add_parser(sub, [sub_common])
    inbox.add_parser(sub, [sub_common])
    proposals.add_parser(sub, [sub_common])

    p_tax = sub.add_parser(
        "tax-review",
        parents=[sub_common],
        help="Compare reported German exemption orders",
    )
    p_tax.add_argument(
        "controls", help="CSV of orders, usage and loss balances per institution"
    )
    p_tax.add_argument(
        "--allowance-eur",
        type=Decimal,
        required=True,
        help="Applicable annual saver allowance in EUR",
    )

    p_sale = sub.add_parser(
        "sale-plan",
        parents=[sub_common],
        help="Compare the German tax of planned sales across banks and years",
    )
    p_sale.add_argument(
        "plan",
        help="TOML with exemption orders, loss balances, positions and scenarios",
    )

    p_net = sub.add_parser(
        "networth",
        parents=[sub_common],
        help="Add up all accounts, with the age of each figure and known gaps",
    )
    p_net.add_argument(
        "--detail",
        action="store_true",
        help="Also print companies and positions by name",
    )

    p_year = sub.add_parser(
        "tax-year",
        parents=[sub_common],
        help="Compare booked capital income with the exemption orders of one year",
    )
    p_year.add_argument("--year", type=int, help="Calendar year (default: this year)")

    p_returns = sub.add_parser(
        "tax-returns",
        parents=[sub_common],
        help="Show the state, missing documents and deadline of each income tax return",
    )
    p_returns.add_argument(
        "--file",
        help="Returns file (default: tax-returns.toml beside the accounts file)",
    )

    p_risk = sub.add_parser(
        "risk",
        parents=[sub_common],
        help="Show concentration, leverage and simple price falls. Prints company names",
    )
    p_plan = sub.add_parser(
        "plan",
        parents=[sub_common],
        help="Show the account map with yearly flows and the open decisions",
    )
    p_plan.add_argument(
        "--plan", help="Plan file (default: plan.toml beside the accounts file)"
    )
    p_guide = sub.add_parser(
        "guide",
        parents=[sub_common],
        help="Show the investment rules with live prices and planned price steps",
    )
    p_check = sub.add_parser(
        "rules-check",
        parents=[sub_common],
        help="Compare the present figures with each rule of the owner. Prints company names",
    )
    for command in (p_guide, p_check):
        command.add_argument(
            "--guide", help="Rules file (default: guide.toml beside the accounts file)"
        )
    p_month = sub.add_parser(
        "month-plan",
        parents=[sub_common],
        help="Spread the monthly amount of a complete policy by its target weights",
    )
    p_steps = sub.add_parser(
        "sale-steps",
        parents=[sub_common],
        help="Estimate tax and mix after selling a part of each position of the sale plan",
    )
    p_daily = sub.add_parser(
        "broker-daily",
        parents=[sub_common],
        help="Save a daily Scalable snapshot, fill prices and collect opted-in Safari statements",
    )
    statement_options = p_daily.add_mutually_exclusive_group()
    statement_options.add_argument(
        "--enable-statements",
        action="store_true",
        help="Set up automatic Scalable downloads in Safari. Downloads may mark documents as read.",
    )
    statement_options.add_argument(
        "--retry-statements",
        action="store_true",
        help="Retry an interrupted mailbox check after inspecting Downloads. A PDF may download again.",
    )
    p_broker_returns = sub.add_parser(
        "broker-returns",
        parents=[sub_common],
        help="Separate broker deposits, withdrawals and investment gains in EUR",
    )
    p_broker_returns.add_argument(
        "--compare",
        help="Compare reconstructed balances to a private Scalable max portfolio chart JSON",
    )
    p_flows = sub.add_parser(
        "flows",
        parents=[sub_common],
        help="Show where money came from and where it went",
    )
    p_targets = sub.add_parser(
        "targets",
        parents=[sub_common],
        help="Compare the securities with the target weights of the policy. Prints holdings by name",
    )
    p_themes = sub.add_parser(
        "themes",
        parents=[sub_common],
        help="Show how investment themes moved when world shares fell. Uses public prices, never a holding",
    )
    p_themes.add_argument(
        "--refresh",
        action="store_true",
        help="Read prices again that are older than a month. Exit 1 when one fails",
    )
    p_sources = sub.add_parser(
        "sources",
        parents=[sub_common],
        help="List where each account gets its data, how old that is and the next step",
    )
    p_history = sub.add_parser(
        "worth-history",
        parents=[sub_common],
        help="Show net worth over time from the recorded data, with its gaps",
    )
    p_history.add_argument(
        "--months",
        type=int,
        default=MONTHS,
        help=f"How far to look back (default: {MONTHS})",
    )
    p_policy = sub.add_parser(
        "policy-check",
        parents=[sub_common],
        help="List what is missing or wrong in an investment policy. Exit 1 if anything is",
    )
    p_policy.add_argument(
        "policy",
        nargs="?",
        help="Path to investment policy TOML file (default: policy.toml beside the accounts file)",
    )

    own_files = (p_net, p_year, p_returns, p_risk, p_plan, p_guide, p_flows, p_policy)
    own_files += (p_targets, p_sources, p_history, p_broker_returns, p_daily)
    own_files += (p_check, p_month, p_steps)
    for command in own_files:
        command.add_argument(
            "--ledger-dir",
            help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
        )
    for command in (p_ov, *own_files):
        command.add_argument(
            "--accounts",
            help="Accounts file (default: accounts.toml in the ledger directory)",
        )

    p_perf = sub.add_parser(
        "performance",
        parents=[sub_common],
        help="Compare daily EUR returns with a benchmark",
    )
    p_perf.add_argument(
        "valuations",
        help="CSV of consecutive daily closes, external flows and benchmark levels",
    )
    p_project = sub.add_parser(
        "project",
        parents=[sub_common],
        help="Compare illustrative long-term wealth paths",
    )
    p_project.add_argument(
        "config",
        help="TOML with explicit goals, inflation, return and contribution assumptions",
    )
    p_sc = sub.add_parser(
        "scalable-review",
        parents=[sub_common],
        help="Check broker transaction pages without posting",
    )
    p_sc.add_argument(
        "pages",
        nargs="+",
        help="Local Scalable CLI transaction JSON files in pagination order",
    )

    p_sf = sub.add_parser(
        "scalable-fetch",
        parents=[sub_common],
        help="Save holdings, cash and transactions from the read-only sc CLI. Prints totals only",
    )
    p_sf.add_argument(
        "--out",
        help="Snapshot folder outside the repo (default: ~/Documents/Finance/Statements/Scalable)",
    )

    p_port = sub.add_parser(
        "portfolio",
        parents=[sub_common],
        help="Consolidate investment holdings across brokers (Scalable JSON, Portfolio Performance CSV)",
    )
    p_port.add_argument(
        "holdings", nargs="+", help="One or more holdings JSON/CSV files"
    )
    p_port.add_argument(
        "--etf-holdings",
        help="Optional JSON map of ISIN -> {component: weight_pct} for look-through overlap",
    )
    p_port.add_argument(
        "--fund-data",
        help="JSON with country and sector weights or annual fee percentages",
    )
    p_port.add_argument(
        "--concentration-limit",
        type=float,
        default=25.0,
        help="Warn if any position exceeds this %% (default: 25)",
    )

    p_alloc = sub.add_parser(
        "allocate",
        parents=[sub_common],
        help="Compare cash, pro-rata, and buy-only rebalancing scenarios for your next contribution",
    )
    p_alloc.add_argument(
        "--policy", required=True, help="Path to investment policy TOML file"
    )
    p_alloc.add_argument(
        "--holdings",
        action="append",
        default=[],
        help="Current holdings JSON/CSV file (repeatable)",
    )
    for command in (p_port, p_alloc):
        command.add_argument(
            "--check-positions",
            help="Compare the holdings with a dated position statement CSV",
        )
    p_alloc.add_argument(
        "--statements", help="Check the total monthly budget against statement controls"
    )
    p_alloc.add_argument(
        "--from", dest="date_from", help="First day of the budget period"
    )
    p_alloc.add_argument(
        "--to",
        dest="date_to",
        help="Last day of the budget period and position statement date",
    )
    p_alloc.add_argument(
        "--ledger-dir", help="Yearly CSV directory for the budget check"
    )
    p_alloc.add_argument(
        "--accounts",
        help="Accounts file with the class of each security (default: accounts.toml beside the policy)",
    )
    p_alloc.add_argument(
        "--by-isin",
        action="store_true",
        help="Match policy [targets] keys by ISIN instead of asset_class",
    )
    p_alloc.add_argument(
        "--contribution",
        type=Decimal,
        help="Override monthly_contribution from policy.toml",
    )
    p_alloc.add_argument(
        "--cash-reserve", type=Decimal, help="Override cash_reserve from policy.toml"
    )
    p_alloc.add_argument(
        "--illustrate",
        action="store_true",
        help="Print example orders although blockers remain. Do not act on them",
    )

    p_sub = sub.add_parser(
        "subscriptions",
        parents=[sub_common],
        help="Analyze recurring subscription burn and flag price hikes",
    )
    p_sub.add_argument(
        "input_file", help="Path to Markdown table or hledger journal file"
    )
    p_sub.add_argument(
        "--format",
        choices=("auto", "markdown", "journal"),
        default="auto",
        help="Input format (default: auto)",
    )
    p_sub.add_argument(
        "--account-prefix",
        help="Journal mode: filter postings under this account prefix (e.g. Expenses:Subscriptions)",
    )
    p_sub.add_argument(
        "--currency", default="EUR", help="Default currency code (default: EUR)"
    )
    p_sub.add_argument(
        "--hike-threshold",
        type=float,
        default=0.0,
        help="Minimum percent increase to report as a price hike (default: 0.0)",
    )

    return parser


def main(argv: Sequence[str] | None = None) -> int:
    parser = build_parser()
    args = parser.parse_args(argv)
    commands = {
        "csv-review": cmd_csv_review,
        "ledger-import": cmd_ledger_import,
        "summary": cmd_summary,
        "recategorize": cmd_recategorize,
        "categorize-suggest": categorize.cmd_categorize_suggest,
        "portfolio": cmd_portfolio,
        "allocate": cmd_allocate,
        "policy-check": cmd_policy_check,
        "subscriptions": cmd_subscriptions,
        "performance": cmd_performance,
        "project": cmd_project,
        "scalable-fetch": cmd_scalable_fetch,
        "scalable-review": cmd_scalable,
        "sale-plan": cmd_sale_plan,
        "networth": cmd_networth,
        "tax-review": cmd_tax_review,
        "tax-year": cmd_tax_year,
        "tax-returns": cmd_tax_returns,
        "risk": cmd_risk,
        "plan": cmd_plan,
        "guide": cmd_guide,
        "rules-check": cmd_rules_check,
        "month-plan": cmd_month_plan,
        "sale-steps": cmd_sale_steps,
        "flows": cmd_flows,
        "broker-returns": cmd_broker_returns,
        "broker-daily": cmd_broker_daily,
        "edit": edit.cmd_edit,
        "inbox": inbox.cmd_inbox,
        "propose": proposals.cmd_propose,
        "proposals": proposals.cmd_proposals,
        "targets": cmd_targets,
        "themes": cmd_themes,
        "sources": cmd_sources,
        "worth-history": cmd_worth_history,
        "overview": cmd_overview,
    }
    try:
        return commands[args.command](args)
    except (OSError, ValueError, DecimalException, csv.Error) as exc:
        print(f"error: {exc}", file=sys.stderr)
        return 2


if __name__ == "__main__":
    raise SystemExit(main())
