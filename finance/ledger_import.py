"""Ledger import: reconcile parsed bank rows against the yearly ledger and the ledger-import command."""

from __future__ import annotations

import argparse
import hashlib
import json
import re
import sys
from collections import defaultdict
from dataclasses import dataclass, field as dc_field, replace
from datetime import date, timedelta
from decimal import Decimal
from pathlib import Path
from typing import Any, Sequence

import scalable
from cash_checks import TRANSFER_WINDOW_DAYS
from finance_io import quantize_money
from importers import (
    SOURCE_DEFAULT_ACCOUNTS,
    TR_DIVIDEND_TYPES,
    TR_INTEREST_TYPES,
    TR_INVESTMENT_TYPES,
    TR_TRANSFER_TYPES,
    BankRow,
    _collapse_ws,
    _text_tokens,
    parse_bank_export,
)
from ledger_store import (
    LedgerRow,
    apply_ledger_import,
    default_ledger_dir,
    load_vault_ledger,
)
from rules import RulesConfig, amex_category_hint, classify_row, load_rules_config


@dataclass
class ReconciledLedgerItem:
    row: BankRow
    ledger_row: LedgerRow
    status: str
    candidates: list[str] = dc_field(default_factory=list)
    matched_rule: str = ""
    duplicate_of: str | None = None
    duplicate_reason: str = ""
    transfer_match: str | None = None
    hinted: bool = False  # The category came from the bank's category label.


def compute_source_id(account: str, row: BankRow, occurrence: int = 0) -> str:
    """Compute a deterministic 64-char SHA-256 source_id for idempotent CSV imports."""
    acct = account.strip().lower()
    if row.external_id:
        key = f"{acct}|ext|{row.external_id.strip()}"
    else:
        desc_norm = _collapse_ws(row.description or row.payee).lower()
        key = (
            f"{acct}|{row.txn_date.isoformat()}|{quantize_money(row.amount):.2f}"
            f"|{row.currency.upper()}|{desc_norm}|{occurrence}"
        )
    return hashlib.sha256(key.encode("utf-8")).hexdigest()


AMEX_BANK_DEBIT = re.compile(r"\b(?:american express|amex)\b", re.I)
SCALABLE_BANK_TEXT = re.compile(r"\bscalable\b", re.I)
# A route links a bank row with the row of the other account. Both legs need evidence: the bank
# text names the route, and the other export types its row as a payment. Amount alone never links.
PAYMENT_ROUTES = {
    "amex": {
        "category": "transfers:card-repayment",
        "bank_text": AMEX_BANK_DEBIT,
        "account": "liabilities:card:amex",
    },
    "scalable": {
        "category": "transfers:bank",
        "bank_text": SCALABLE_BANK_TEXT,
        "account": "assets:broker:scalable",
    },
}


def _payment_leg(row: BankRow) -> tuple[str, str] | None:
    """Return the payment route and side ("bank" or "account") of a row, or None."""
    if row.source_format == "amex" and row.tx_type == "card-repayment":
        return "amex", "account"
    if row.source_format == "scalable" and row.tx_type in scalable.TRANSFER_TYPES:
        return "scalable", "account"
    if row.source_format != "ing":
        return None
    if (
        row.amount < 0
        and AMEX_BANK_DEBIT.search(row.payee)
        and "lastschrift" in row.tx_type.lower()
    ):
        return "amex", "bank"
    if SCALABLE_BANK_TEXT.search(row.payee):
        return "scalable", "bank"
    return None


def _default_ledger_category(row: BankRow, config: RulesConfig) -> str:
    tx = row.tx_type.lower()
    if leg := _payment_leg(row):
        return PAYMENT_ROUTES[leg[0]]["category"]
    if row.source_format == "scalable":
        return scalable.category(tx)
    if tx == "card-refund":
        return "expenses:refunds"
    if row.source_format == "trade-republic":
        if tx in TR_INVESTMENT_TYPES:
            return "transfers:investment"
        if tx in TR_TRANSFER_TYPES:
            return "transfers:bank"
        if tx in TR_INTEREST_TYPES:
            return "income:interest"
        if tx in TR_DIVIDEND_TYPES:
            return "income:investments:dividends"
        if tx in {"card_ordering_fee", "fee"}:
            return "expenses:banking:fees"
        if "tax" in tx:
            return "expenses:tax"
        if tx.startswith("card") and row.amount > 0:
            return "expenses:refunds"
    return (config.default_expense if row.amount < 0 else config.default_income).lower()


def reconcile_rows_against_ledger(
    rows: Sequence[BankRow],
    account: str,
    existing: Sequence[LedgerRow],
    config: RulesConfig,
    *,
    match_accounts: Sequence[str] | None = None,
    date_window_days: int = 3,
    transfer_window_days: int = TRANSFER_WINDOW_DAYS,
    decisions: dict[str, str] | None = None,
) -> list[ReconciledLedgerItem]:
    """Reserve strong identities first. Never decide a weak match by date and amount."""
    account = account.strip().lower()
    aliases = {account, *(a.strip().lower() for a in match_accounts or [])}
    if not account or min(date_window_days, transfer_window_days) < 0:
        raise ValueError("Check the account and date windows.")
    by_id = {r.source_id: r for r in existing}
    seen = set()
    reserved = set()
    occurrences = defaultdict(int)
    items = []
    weak_pool = defaultdict(list)
    for ex in existing:
        if ex.account in aliases:
            weak_pool[ex.amount, ex.currency].append(ex)

    for row in rows:
        desc = row.description or row.payee or "Unknown"
        key = (row.txn_date, row.amount, row.currency, _collapse_ws(desc).lower())
        occurrence = occurrences[key]
        occurrences[key] += 1
        digest = compute_source_id(account, row, occurrence)
        source_id = "bank:" + digest if row.external_id else digest
        if source_id in seen:
            raise ValueError(f"Repeated source ID at row {row.row_number}.")
        seen.add(source_id)
        counter, _, rule, _ = classify_row(row, config)
        category = counter.lower() if rule else _default_ledger_category(row, config)
        if _payment_leg(row) or (
            row.tx_type == "card-refund" and not category.startswith("expenses:")
        ):
            category = _default_ledger_category(row, config)
        # The bank's category only fills a row that no rule and no default classified.
        hint = (
            amex_category_hint(row.bank_category, config)
            if row.source_format == "amex"
            else ""
        )
        hinted = bool(hint) and not rule and category.endswith(":uncategorized")
        category = hint if hinted else category
        entry = LedgerRow(
            row.txn_date, desc, account, row.amount, row.currency, category, source_id
        )
        item = ReconciledLedgerItem(row, entry, "new", matched_rule=rule, hinted=hinted)
        items.append(item)
        matches = []
        for label in sorted(aliases):
            legacy = compute_source_id(label, row, occurrence)
            for identity in [legacy, "bank:" + legacy] if row.external_id else [legacy]:
                if identity in by_id:
                    matches.append(by_id[identity])
        if matches:
            ex = matches[0]
            if (
                len(matches) != 1
                or ex.source_id in reserved
                or ex.account not in aliases
                or (ex.txn_date, ex.amount, ex.currency) != key[:3]
            ):
                raise ValueError(f"Conflicting source ID at row {row.row_number}.")
            item.status = "duplicate_source_id"
            item.duplicate_of = ex.source_id
            item.duplicate_reason = "same source ID"
            reserved.add(ex.source_id)

    choices = dict(decisions or {})
    for item in items:
        row, entry = item.row, item.ledger_row
        choice = choices.pop(entry.source_id, None)
        if item.status == "duplicate_source_id":
            if choice not in (None, "new", item.duplicate_of):
                raise ValueError("Review conflicts with a source ID.")
            continue
        tokens = _text_tokens(entry.description)
        for ex in weak_pool[row.amount, row.currency]:
            if ex.source_id in reserved or (
                row.external_id and ex.source_id.startswith("bank:")
            ):
                continue
            days = abs((row.txn_date - ex.txn_date).days)
            if days == 0 or (
                days <= date_window_days and tokens & _text_tokens(ex.description)
            ):
                item.candidates.append(ex.source_id)
        if choice and choice != "new":
            if choice not in item.candidates:
                raise ValueError(
                    f"Stale or reused review choice at row {row.row_number}."
                )
            item.status = "duplicate_exact"
            item.duplicate_of = choice
            item.duplicate_reason = "reviewed match"
            reserved.add(choice)
        elif item.candidates and not choice:
            item.status = "review"
            item.duplicate_reason = "possible overlap, not a confirmed duplicate"
    if choices:
        raise ValueError("Review contains unknown source IDs.")

    # A payment needs evidence on both legs. Amount alone never links a transfer.
    candidates = defaultdict(list)
    uses = defaultdict(int)
    for i, item in enumerate(items):
        leg = _payment_leg(item.row)
        if not leg:
            continue
        route, side = PAYMENT_ROUTES[leg[0]], leg[1]
        for other in existing:
            if (
                other.account in aliases
                or other.currency != item.row.currency
                or other.amount != -item.row.amount
                or abs((other.txn_date - item.row.txn_date).days) > transfer_window_days
            ):
                continue
            bank = other.account.startswith("assets:bank:") and route[
                "bank_text"
            ].search(other.description)
            account_leg = other.account.startswith(route["account"])
            if (
                side == "account" and bank or side == "bank" and account_leg
            ) and other.category in {route["category"], *aliases}:
                candidates[i].append(other)
                uses[other.source_id] += 1
    for i, possible in candidates.items():
        if len(possible) == 1 and uses[possible[0].source_id] == 1:
            other = possible[0]
            items[i].transfer_match = other.source_id
            items[i].ledger_row = replace(items[i].ledger_row, category=other.account)
    return items


def balance_order(rows):
    """Return the rows oldest first, proven by the running balances. None without balances."""
    if not any(r.running_balance is not None for r in rows):
        return None
    if any(r.running_balance is None for r in rows):
        raise ValueError("The export contains only some running balances.")
    for ordered in (rows, rows[::-1]):
        if all(
            a.txn_date <= b.txn_date
            and a.running_balance + b.amount == b.running_balance
            for a, b in zip(ordered, ordered[1:])
        ):
            return ordered
    raise ValueError("Check statement order and intermediate running balances.")


# A card can go this many days without a booking. A longer stretch without ledger rows next to the
# incoming export is reported as a gap.
CONTINUITY_QUIET_DAYS = 7


def ledger_continuity(
    existing: Sequence[LedgerRow], labels: set[str], start: date, end: date
) -> dict[str, Any]:
    """Compare the export's date range with the ledger rows of the same account."""
    dates = sorted(
        r.txn_date
        for r in existing
        if r.account in labels and not r.category.startswith("equity:")
    )
    before = max((d for d in dates if d < start), default=None)
    after = min((d for d in dates if d > end), default=None)
    inside = [d for d in dates if start <= d <= end]
    one = timedelta(days=1)
    gaps = []
    if before and (start - before).days > CONTINUITY_QUIET_DAYS:
        gaps.append(f"missing {before + one}..{start - one}")
    if after and (after - end).days > CONTINUITY_QUIET_DAYS:
        gaps.append(f"missing {end + one}..{after - one}")
    overlap = (
        {
            "from": inside[0].isoformat(),
            "to": inside[-1].isoformat(),
            "ledger_rows": len(inside),
        }
        if inside
        else None
    )
    return {
        "from": start.isoformat(),
        "to": end.isoformat(),
        "ledger_last_before": before.isoformat() if before else None,
        "ledger_first_after": after.isoformat() if after else None,
        "overlap": overlap,
        "gaps": gaps,
        "status": "gap"
        if gaps
        else "overlap"
        if overlap
        else "continuous"
        if dates
        else "first import",
    }


def _same_day_pairs(review, by_id, suggested, taken) -> dict[str, str]:
    """Pair rows whose date and amount occur equally often in the export and the ledger.

    The descriptions differ between sources, so they only decide between same-day twins.
    """
    incoming, booked = defaultdict(list), defaultdict(set)
    for item in review:
        if item.ledger_row.source_id in suggested:
            continue
        key = item.row.txn_date, item.row.amount
        incoming[key].append(item)
        booked[key].update(
            c
            for c in item.candidates
            if c not in taken and by_id[c].txn_date == item.row.txn_date
        )
    pairs = {}
    for key, items in incoming.items():
        free = sorted(booked[key])
        if len(free) != len(items):
            continue
        scored = sorted(
            (
                -len(
                    _text_tokens(item.ledger_row.description)
                    & _text_tokens(by_id[other].description)
                ),
                item.ledger_row.source_id,
                other,
            )
            for item in items
            for other in free
        )
        used = set()
        for _, new, old in scored:
            if new not in pairs and old not in used:
                pairs[new] = old
                used.add(old)
    return pairs


@dataclass
class ImportCheck:
    """The result of every check on one statement. `problems` blocks the import."""

    items: list[ReconciledLedgerItem]
    new: list[ReconciledLedgerItem]
    duplicate_id: list[ReconciledLedgerItem]
    duplicate_exact: list[ReconciledLedgerItem]
    review: list[ReconciledLedgerItem]
    suggested: dict[str, str]
    transfers: list[ReconciledLedgerItem]
    uncategorized: list[ReconciledLedgerItem]
    hinted: list[ReconciledLedgerItem]
    inflows: Decimal
    outflows: Decimal
    net: Decimal
    latest_running_balance: Decimal | None
    balance_check: dict[str, Any] | None
    continuity: dict[str, Any]
    problems: list[str]


def require_eur_rows(rows: Sequence[BankRow], config: RulesConfig) -> None:
    if not rows:
        raise ValueError("No transactions found.")
    if {r.currency for r in rows} != {"EUR"} or config.currency != "EUR":
        raise ValueError(
            "The cash ledger requires EUR amounts. Convert the statement first."
        )


def check_import(
    rows: Sequence[BankRow],
    source: str,
    account: str,
    existing: Sequence[LedgerRow],
    config: RulesConfig,
    *,
    opening_balance: Decimal | None = None,
    closing_balance: Decimal | None = None,
    period_start: str | None = None,
    period_end: str | None = None,
    match_accounts: Sequence[str] = (),
    date_window_days: int = 3,
    transfer_window_days: int = TRANSFER_WINDOW_DAYS,
    decisions: dict[str, str] | None = None,
    vault: bool = True,
    apply: bool = True,
) -> ImportCheck:
    """Check one statement against the ledger rows. Write nothing.

    `apply` adds the checks that only block a write. `vault` requires a period and both balances.
    """
    items = reconcile_rows_against_ledger(
        rows,
        account,
        existing,
        config,
        match_accounts=match_accounts,
        date_window_days=date_window_days,
        transfer_window_days=transfer_window_days,
        decisions=decisions,
    )

    new_items = [i for i in items if i.status == "new"]
    dup_id = [i for i in items if i.status == "duplicate_source_id"]
    dup_exact = [i for i in items if i.status == "duplicate_exact"]
    review = [i for i in items if i.status == "review"]
    by_id = {r.source_id: r for r in existing}
    suggested = {}
    taken = {item.duplicate_of for item in items if item.duplicate_of}
    for item in review:
        exact = [
            key
            for key in item.candidates
            if key not in taken
            and by_id[key].txn_date == item.row.txn_date
            and _collapse_ws(by_id[key].description).casefold()
            == item.ledger_row.description.casefold()
        ]
        if exact:
            suggested[item.ledger_row.source_id] = exact[0]
            taken.add(exact[0])
    suggested.update(_same_day_pairs(review, by_id, suggested, taken))
    transfers = [i for i in items if i.transfer_match is not None]
    uncat_new = [
        i for i in new_items if i.ledger_row.category.endswith(":uncategorized")
    ]
    hinted_new = [i for i in new_items if i.hinted]

    inflows = sum((i.row.amount for i in items if i.row.amount > 0), Decimal("0"))
    outflows = sum((i.row.amount for i in items if i.row.amount < 0), Decimal("0"))
    net = quantize_money(inflows + outflows)

    ordered = balance_order(rows)
    latest_running_balance = ordered[-1].running_balance if ordered else None
    balance_check: dict[str, Any] | None = None
    if opening_balance is not None and closing_balance is not None:
        opening = quantize_money(opening_balance)
        closing = quantize_money(closing_balance)
        if opening != opening_balance or closing != closing_balance:
            raise ValueError("Use statement balances in whole cents.")
        expected = quantize_money(opening + net)
        diff = quantize_money(closing - expected)
        balance_check = {
            "opening": f"{opening:.2f}",
            "expected_closing": f"{expected:.2f}",
            "actual_closing": f"{closing:.2f}",
            "difference": f"{diff:.2f}",
            "matched": diff == Decimal("0.00"),
        }

    problems = []
    if balance_check is not None and not balance_check["matched"]:
        problems.append("Statement balances do not match.")
    if bool(period_start) != bool(period_end):
        raise ValueError("Supply both dates of the statement period.")
    labels = {account, *(label.strip().lower() for label in match_accounts)}
    if period_start:
        span = (
            date.fromisoformat(period_start),
            date.fromisoformat(period_end),
        )
    else:
        span = min(r.txn_date for r in rows), max(r.txn_date for r in rows)
    continuity = ledger_continuity(existing, labels, *span)
    if period_start:
        start, end = (
            date.fromisoformat(period_start),
            date.fromisoformat(period_end),
        )
        if any(not start <= r.txn_date <= end for r in rows):
            problems.append("The export contains rows outside the statement period.")
        prior = [
            r
            for r in existing
            if r.account in labels
            and start <= r.txn_date <= end
            and not r.category.startswith("equity:")
        ]
        if not review and (
            len(prior) + len(new_items) != len(rows)
            or sum(r.amount for r in prior) + sum(i.row.amount for i in new_items)
            != net
            or any(r.currency != "EUR" for r in prior)
        ):
            problems.append(
                "The projected ledger differs from the statement. Check ledger-only rows."
            )
    elif apply and new_items and vault:
        problems.append("Supply --period-start and --period-end for the main ledger.")
    if balance_check and latest_running_balance is not None:
        balance_check["running_balance_matched"] = (
            latest_running_balance == closing_balance
        )
        if apply and not balance_check["running_balance_matched"]:
            problems.append(
                "The latest reported running balance differs from the closing balance."
            )
    if apply and review:
        problems.append("Resolve all candidate matches with --review before applying.")
    # Scalable's fee and tax signs are unverified. Only the balance check proves them.
    if (
        apply
        and new_items
        and not balance_check
        and (
            vault
            or source.startswith("scalable")
            or any(r.account in labels for r in existing)
        )
    ):
        problems.append("Supply both statement balances before updating this ledger.")
    return ImportCheck(
        items=items,
        new=new_items,
        duplicate_id=dup_id,
        duplicate_exact=dup_exact,
        review=review,
        suggested=suggested,
        transfers=transfers,
        uncategorized=uncat_new,
        hinted=hinted_new,
        inflows=inflows,
        outflows=outflows,
        net=net,
        latest_running_balance=latest_running_balance,
        balance_check=balance_check,
        continuity=continuity,
        problems=problems,
    )


def cmd_ledger_import(args: argparse.Namespace) -> int:
    csv_path = Path(args.csv_file)
    config = (
        load_rules_config(Path(args.rules))
        if args.rules
        else RulesConfig(
            default_expense="expenses:uncategorized",
            default_income="income:uncategorized",
        )
    )
    if args.default_expense:
        config.default_expense = args.default_expense
    if args.default_income:
        config.default_income = args.default_income
    if args.currency:
        config.currency = args.currency.upper()

    rows, detected_source = parse_bank_export(
        csv_path,
        source=args.source,
        delimiter=args.delimiter,
        default_currency=config.currency,
        skip_rows=args.skip_rows,
        date_order=args.date_order,
        invert_sign=args.invert_sign,
    )

    require_eur_rows(rows, config)
    statement = getattr(rows, "statement", None)
    if statement and args.opening_balance is None and args.closing_balance is None:
        args.opening_balance = statement["opening"]
        args.closing_balance = statement["closing"]
        args.period_start = args.period_start or statement["period_start"]
        args.period_end = args.period_end or statement["period_end"]
    if (args.opening_balance is None) != (args.closing_balance is None):
        raise ValueError("Supply both opening and closing balances.")
    if args.ledger_dir and Path(args.ledger_dir).expanduser().is_file():
        raise ValueError("Use a directory for the yearly ledger.")
    if args.skip_rows and detected_source != "generic":
        raise ValueError("Use --source generic with --skip-rows.")
    account = (
        (
            args.account
            or SOURCE_DEFAULT_ACCOUNTS.get(detected_source, config.default_account)
        )
        .strip()
        .lower()
    )
    ledger_dir = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    )
    existing = load_vault_ledger(ledger_dir)
    decisions = (
        json.loads(Path(args.review).read_text(encoding="utf-8")) if args.review else {}
    )
    if not isinstance(decisions, dict) or not all(
        isinstance(v, str) and v for v in decisions.values()
    ):
        raise ValueError("Review must map incoming source IDs to ledger IDs or new.")

    check = check_import(
        rows,
        detected_source,
        account,
        existing,
        config,
        opening_balance=args.opening_balance,
        closing_balance=args.closing_balance,
        period_start=args.period_start,
        period_end=args.period_end,
        match_accounts=args.match_account or [],
        date_window_days=args.date_window,
        transfer_window_days=args.transfer_window,
        decisions=decisions,
        vault=ledger_dir.resolve() == default_ledger_dir().resolve(),
        apply=args.apply,
    )
    problems = check.problems
    applied = args.apply and not problems
    added_per_year = (
        apply_ledger_import(
            ledger_dir, [i.ledger_row for i in check.new], existing=existing
        )
        if applied
        else {}
    )
    if args.json:
        payload = {
            "errors": problems,
            "source_file": str(csv_path),
            "detected_source": detected_source,
            "skipped": getattr(rows, "skipped", {}),
            "account": account,
            "ledger_dir": str(ledger_dir),
            "applied": applied,
            "total_rows": len(check.items),
            "new_count": len(check.new),
            "duplicate_source_id_count": len(check.duplicate_id),
            "duplicate_exact_count": len(check.duplicate_exact),
            "review_count": len(check.review),
            "transfer_match_count": len(check.transfers),
            "uncategorized_new_count": len(check.uncategorized),
            "hinted_new_count": len(check.hinted),
            "continuity": check.continuity,
            "inflows": f"{quantize_money(check.inflows):.2f}",
            "outflows": f"{quantize_money(check.outflows):.2f}",
            "net": f"{check.net:.2f}",
            "latest_running_balance": f"{check.latest_running_balance:.2f}"
            if check.latest_running_balance is not None
            else None,
            "balance_check": check.balance_check,
            "added_per_year": {str(k): v for k, v in added_per_year.items()},
            "suggested_review": check.suggested,
            "transactions": [
                {
                    "row": i.row.row_number,
                    "status": i.status,
                    "date": i.ledger_row.txn_date.isoformat(),
                    "description": i.ledger_row.description,
                    "account": i.ledger_row.account,
                    "amount": f"{i.ledger_row.amount:.2f}",
                    "currency": i.ledger_row.currency,
                    "category": i.ledger_row.category,
                    "source_id": i.ledger_row.source_id,
                    "external_id": i.row.external_id or None,
                    "tx_type": i.row.tx_type or None,
                    "matched_rule": i.matched_rule or None,
                    "bank_category": i.row.bank_category or None,
                    "hinted": i.hinted,
                    "candidate_ids": i.candidates,
                    "duplicate_of": i.duplicate_of,
                    "duplicate_reason": i.duplicate_reason or None,
                    "transfer_match": i.transfer_match,
                }
                for i in check.items
            ],
        }
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 2 if problems else 0

    mode = "APPLIED" if applied else "BLOCKED" if problems else "PREVIEW (read-only)"
    print(f"[{mode}] {csv_path.name} ({detected_source} -> {account})")
    if skipped := getattr(rows, "skipped", {}):
        print(
            "Skipped export rows: "
            + ", ".join(f"{count} {kind}" for kind, count in sorted(skipped.items()))
        )
    print(f"Ledger: {ledger_dir} ({len(existing)} existing rows)")
    print(
        f"Rows: {len(check.items)} total | {len(check.new)} new | "
        f"{len(check.duplicate_id) + len(check.duplicate_exact)} already in ledger "
        f"({len(check.duplicate_id)} source_id, {len(check.duplicate_exact)} exact) | "
        f"{len(check.review)} need review | {len(check.transfers)} transfer match(es)"
    )
    print(
        f"Sums: inflows +{quantize_money(check.inflows):.2f}, outflows {quantize_money(check.outflows):.2f}, "
        f"net {check.net:.2f} {config.currency}"
    )
    if check.latest_running_balance is not None:
        print(
            f"Latest running balance (export): {check.latest_running_balance:.2f} {config.currency}"
        )
    if check.balance_check is not None:
        if check.balance_check.get("running_balance_matched") is False:
            print("Running balance differs from the statement. This blocks --apply.")
        status_str = (
            "OK"
            if check.balance_check["matched"]
            else f"MISMATCH ({check.balance_check['difference']} {config.currency})"
        )
        print(
            f"Balance check: opening {check.balance_check['opening']} + net {check.net:.2f} = "
            f"{check.balance_check['expected_closing']} vs closing {check.balance_check['actual_closing']} -> {status_str}"
        )
    overlap = check.continuity["overlap"]
    print(
        f"Continuity {check.continuity['from']}..{check.continuity['to']}: {check.continuity['status']}"
        + (
            f" | overlap {overlap['from']}..{overlap['to']} ({overlap['ledger_rows']} ledger rows)"
            if overlap
            else ""
        )
    )
    for gap in check.continuity["gaps"]:
        print(
            f"  Gap: {gap}. Import that statement or confirm the card had no bookings."
        )
    if check.uncategorized:
        print(f"Uncategorized new rows: {len(check.uncategorized)}")
    if check.hinted:
        print(f"Categories from the bank's label (marked *): {len(check.hinted)}")
    if check.review:
        print("Possible matches. Use --json to inspect candidate IDs:")
        for i in check.review[:15]:
            print(
                f"  row {i.row.row_number}: {i.ledger_row.txn_date} {i.ledger_row.amount} EUR"
            )
    if check.transfers:
        print("\nMatched transfers / repayments:")
        for i in check.transfers[:15]:
            print(
                f"  - {i.ledger_row.txn_date.isoformat()} {i.ledger_row.amount:.2f} {i.ledger_row.description} "
                f"<-> {i.transfer_match}"
            )
    if problems:
        print(" ".join(problems), file=sys.stderr)
        return 2
    if check.new and not args.apply:
        print(f"\nSample new rows ({min(len(check.new), 15)} of {len(check.new)}):")
        for i in check.new[:15]:
            print(
                f"  + {i.ledger_row.txn_date.isoformat()}  {i.ledger_row.amount:>9.2f} {i.ledger_row.currency}  "
                f"[{i.ledger_row.category}{'*' if i.hinted else ''}]  {i.ledger_row.description}"
            )
        if (
            not check.review
            and not problems
            and (check.balance_check or {}).get("running_balance_matched") is not False
        ):
            print("\nCheck the dates and balances before adding --apply.")
    elif args.apply:
        if added_per_year:
            summary = ", ".join(
                f"{yr}.csv (+{cnt})" for yr, cnt in sorted(added_per_year.items())
            )
            print(f"\nUpdated: {summary}")
        else:
            print("\nNo new rows to write (already up to date).")
    return 0
