"""Legacy hledger tools: journal parsing, the csv-review and subscriptions commands."""

from __future__ import annotations

import argparse
import json
import re
import statistics
import sys
from collections import defaultdict
from dataclasses import dataclass, field as dc_field
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Sequence

from finance_io import parse_date_str, parse_money_with_currency, quantize_money
from importers import BankRow, _text_tokens, parse_bank_export
from rules import RulesConfig, classify_row, load_rules_config

CADENCE_TO_MONTHLY: dict[str, Decimal] = {
    "daily": Decimal("30.4375"),
    "weekly": Decimal("52") / Decimal("12"),
    "biweekly": Decimal("26") / Decimal("12"),
    "monthly": Decimal("1"),
    "bimonthly": Decimal("0.5"),
    "quarterly": Decimal("1") / Decimal("3"),
    "semiannual": Decimal("1") / Decimal("6"),
    "semi-annual": Decimal("1") / Decimal("6"),
    "annual": Decimal("1") / Decimal("12"),
    "annually": Decimal("1") / Decimal("12"),
    "yearly": Decimal("1") / Decimal("12"),
    # German aliases
    "wöchentlich": Decimal("52") / Decimal("12"),
    "monatlich": Decimal("1"),
    "quartalsweise": Decimal("1") / Decimal("3"),
    "vierteljährlich": Decimal("1") / Decimal("3"),
    "halbjährlich": Decimal("1") / Decimal("6"),
    "jährlich": Decimal("1") / Decimal("12"),
}

TXN_HEADER_RE = re.compile(
    r"^(?P<date>\d{4}[-/]\d{2}[-/]\d{2})(?:=\d{4}[-/]\d{2}[-/]\d{2})?"
    r"(?:\s+(?P<status>[*!]))?"
    r"(?:\s+\((?P<code>[^)]*)\))?"
    r"\s+(?P<desc>[^;]*?)"
    r"(?:\s*;\s*(?P<comment>.*))?$"
)

POSTING_RE = re.compile(
    r"^\s+(?P<account>\S(?:.*?\S)?)(?:\s{2,}|\t+)(?P<amount>[^;]+?)(?:\s*;\s*(?P<comment>.*))?$"
)


@dataclass
class JournalPosting:
    account: str
    amount: Decimal | None
    currency: str
    comment: str = ""


@dataclass
class JournalTransaction:
    txn_date: date
    description: str
    status: str = ""
    code: str = ""
    comment: str = ""
    postings: list[JournalPosting] = dc_field(default_factory=list)
    line_number: int = 0


@dataclass
class ReviewedTransaction:
    row: BankRow
    counter_account: str
    bank_account: str
    normalized_payee: str
    matched_rule: str
    tags: list[str]
    duplicate_of: str | None = None
    duplicate_reason: str = ""


@dataclass
class SubscriptionRecord:
    name: str
    category: str
    amount: Decimal
    currency: str
    cadence: str
    monthly_amount: Decimal
    annual_amount: Decimal
    previous_amount: Decimal | None = None
    latest_date: str = ""
    previous_date: str = ""
    status: str = "active"


@dataclass
class PriceHikeAlert:
    name: str
    category: str
    currency: str
    previous_amount: Decimal
    current_amount: Decimal
    delta: Decimal
    percent_change: Decimal
    previous_date: str = ""
    latest_date: str = ""


# ---------------------------------------------------------------------------
# hledger journal parser
# ---------------------------------------------------------------------------


def parse_hledger_journal(
    text: str, default_currency: str = "EUR"
) -> list[JournalTransaction]:
    transactions: list[JournalTransaction] = []
    current: JournalTransaction | None = None

    for lineno, raw_line in enumerate(text.splitlines(), start=1):
        stripped = raw_line.strip()
        if not stripped:
            if current is not None:
                _finalize_journal_txn(current)
                transactions.append(current)
                current = None
            continue
        if stripped.startswith((";", "#", "*")):
            continue

        if not raw_line[0].isspace():
            if current is not None:
                _finalize_journal_txn(current)
                transactions.append(current)
                current = None
            m = TXN_HEADER_RE.match(raw_line)
            if not m:
                continue
            txn_date = parse_date_str(m.group("date"))
            current = JournalTransaction(
                txn_date=txn_date,
                description=(m.group("desc") or "").strip(),
                status=(m.group("status") or "").strip(),
                code=(m.group("code") or "").strip(),
                comment=(m.group("comment") or "").strip(),
                line_number=lineno,
            )
        elif current is not None:
            pm = POSTING_RE.match(raw_line)
            if pm:
                account = pm.group("account").strip()
                amt_raw = pm.group("amount").strip()
                comment = (pm.group("comment") or "").strip()
                try:
                    amount, currency = parse_money_with_currency(
                        amt_raw, default_currency
                    )
                except ValueError:
                    amount, currency = None, default_currency
                current.postings.append(
                    JournalPosting(
                        account=account,
                        amount=amount,
                        currency=currency,
                        comment=comment,
                    )
                )
            else:
                # Posting with elided amount (e.g. "    Assets:Bank:Checking")
                no_comment = stripped.split(";", 1)
                account = no_comment[0].strip()
                comment = no_comment[1].strip() if len(no_comment) > 1 else ""
                if account:
                    current.postings.append(
                        JournalPosting(
                            account=account,
                            amount=None,
                            currency=default_currency,
                            comment=comment,
                        )
                    )

    if current is not None:
        _finalize_journal_txn(current)
        transactions.append(current)

    return transactions


def _finalize_journal_txn(txn: JournalTransaction) -> None:
    """Infer a single elided posting amount when all other postings are balanced."""
    missing = [p for p in txn.postings if p.amount is None]
    if len(missing) == 1 and len(txn.postings) >= 2:
        known = [p for p in txn.postings if p.amount is not None]
        currencies = {p.currency for p in known}
        if len(currencies) == 1:
            missing[0].amount = -sum(
                (p.amount for p in known if p.amount is not None), Decimal("0")
            )
            missing[0].currency = next(iter(currencies))


def find_potential_duplicate(
    row: BankRow,
    existing_txns: Sequence[JournalTransaction],
    date_window_days: int = 3,
) -> tuple[str | None, str]:
    row_tokens = _text_tokens(f"{row.payee} {row.description}")
    abs_amount = abs(row.amount)

    for txn in existing_txns:
        day_diff = abs((row.txn_date - txn.txn_date).days)
        if day_diff > date_window_days:
            continue

        amount_match = any(
            p.amount is not None
            and abs(p.amount) == abs_amount
            and (p.currency == row.currency or not p.currency)
            for p in txn.postings
        )
        if not amount_match:
            continue

        txn_tokens = _text_tokens(txn.description)
        overlap = row_tokens & txn_tokens

        if day_diff == 0:
            reason = f"same date ({txn.txn_date.isoformat()}) and amount ({abs_amount} {row.currency})"
            return (
                f"line {txn.line_number}: {txn.txn_date.isoformat()} {txn.description}",
                reason,
            )
        if overlap:
            reason = (
                f"date within {day_diff}d ({txn.txn_date.isoformat()}), same amount, "
                f"matching terms: {', '.join(sorted(overlap)[:3])}"
            )
            return (
                f"line {txn.line_number}: {txn.txn_date.isoformat()} {txn.description}",
                reason,
            )
        # Even without token overlap, same exact amount within window is worth flagging
        reason = f"date within {day_diff}d ({txn.txn_date.isoformat()}) and same amount ({abs_amount} {row.currency})"
        return (
            f"line {txn.line_number}: {txn.txn_date.isoformat()} {txn.description}",
            reason,
        )

    return None, ""


def format_hledger_entry(item: ReviewedTransaction) -> str:
    row = item.row
    counter_amount = -row.amount
    bank_amount = row.amount

    comment_parts: list[str] = []
    if item.matched_rule:
        comment_parts.append(f"rule:{item.matched_rule}")
    for tag in item.tags:
        comment_parts.append(f"{tag}:" if ":" not in tag else tag)
    if row.description and row.description != item.normalized_payee:
        clean_desc = row.description.replace(";", ",")
        comment_parts.append(clean_desc)

    header = f"{row.txn_date.isoformat()} {item.normalized_payee}"
    if comment_parts:
        header += f"  ; {', '.join(comment_parts)}"

    c_amt_str = f"{quantize_money(counter_amount):.2f} {row.currency}"
    b_amt_str = f"{quantize_money(bank_amount):.2f} {row.currency}"
    lines = [
        header,
        f"    {item.counter_account:<40}  {c_amt_str:>14}",
        f"    {item.bank_account:<40}  {b_amt_str:>14}",
    ]
    return "\n".join(lines)


# ---------------------------------------------------------------------------
# Subscriptions analysis (Markdown table or hledger journal)
# ---------------------------------------------------------------------------


def normalize_cadence(raw: str) -> str:
    key = raw.strip().lower()
    if key in CADENCE_TO_MONTHLY:
        return key
    if "month" in key or "monat" in key:
        return "monthly"
    if "year" in key or "annual" in key or "jähr" in key or "jahr" in key:
        return "annual"
    if "quarter" in key or "quartal" in key or "viertel" in key:
        return "quarterly"
    if "week" in key or "wöch" in key:
        return "weekly"
    return "monthly"


def infer_cadence_from_dates(dates: Sequence[date]) -> str:
    if len(dates) < 2:
        return "monthly"
    deltas = [
        (dates[i] - dates[i - 1]).days
        for i in range(1, len(dates))
        if (dates[i] - dates[i - 1]).days > 0
    ]
    if not deltas:
        return "monthly"
    med = statistics.median(deltas)
    if med <= 10:
        return "weekly"
    if med <= 18:
        return "biweekly"
    if med <= 45:
        return "monthly"
    if med <= 75:
        return "bimonthly"
    if med <= 120:
        return "quarterly"
    if med <= 220:
        return "semiannual"
    return "annual"


def parse_subscriptions_markdown(
    text: str, default_currency: str = "EUR"
) -> tuple[list[SubscriptionRecord], list[PriceHikeAlert]]:
    """Parse a GFM Markdown table of subscriptions.

    Supports either a `Previous` / `Previous Amount` column or multiple dated
    rows for the same subscription name to detect price hikes.
    """
    table_lines = [
        line.strip()
        for line in text.splitlines()
        if line.strip().startswith("|") and line.strip().endswith("|")
    ]
    if len(table_lines) < 3:
        return [], []

    def split_row(line: str) -> list[str]:
        return [cell.strip() for cell in line.strip("|").split("|")]

    headers = [h.lower() for h in split_row(table_lines[0])]
    # Skip separator row (---)
    data_rows = [
        split_row(line)
        for line in table_lines[2:]
        if not re.match(r"^\|[\s:\-|]+\|$", line)
    ]

    def col_idx(candidates: Sequence[str]) -> int | None:
        for cand in candidates:
            for i, h in enumerate(headers):
                if h == cand or cand in h:
                    return i
        return None

    name_i = col_idx(("name", "service", "merchant", "subscription", "vendor"))
    cat_i = col_idx(("category", "kategorie", "group", "type"))
    amt_i = col_idx(("amount", "price", "cost", "betrag", "preis"))
    curr_i = col_idx(("currency", "währung", "curr"))
    cad_i = col_idx(("cadence", "billing", "cycle", "period", "frequency", "intervall"))
    prev_i = col_idx(("previous", "prev", "prior", "old"))
    date_i = col_idx(("date", "charged", "updated", "last"))
    status_i = col_idx(("status", "state"))

    if name_i is None or amt_i is None:
        raise ValueError(
            f"Markdown table must contain Name and Amount columns (found: {headers})"
        )

    # Group rows by (name, currency) to support multi-row history too
    grouped_rows: dict[tuple[str, str], list[dict[str, Any]]] = defaultdict(list)

    for cells in data_rows:
        if len(cells) <= max(name_i, amt_i):
            continue
        name = cells[name_i].strip()
        if not name:
            continue
        status = (
            cells[status_i].strip().lower()
            if status_i is not None and status_i < len(cells)
            else "active"
        )
        if status in {"cancelled", "canceled", "inactive", "paused", "ended"}:
            continue

        category = (
            cells[cat_i].strip()
            if cat_i is not None and cat_i < len(cells) and cells[cat_i].strip()
            else "Uncategorized"
        )
        curr_hint = (
            cells[curr_i].strip().upper()
            if curr_i is not None and curr_i < len(cells) and cells[curr_i].strip()
            else default_currency
        )
        amount, currency = parse_money_with_currency(cells[amt_i], curr_hint)
        amount = quantize_money(abs(amount))

        cadence_raw = (
            cells[cad_i].strip()
            if cad_i is not None and cad_i < len(cells)
            else "monthly"
        )
        cadence = normalize_cadence(cadence_raw)

        prev_amount: Decimal | None = None
        if (
            prev_i is not None
            and prev_i < len(cells)
            and cells[prev_i].strip() not in {"", "-", "n/a", "none"}
        ):
            p_val, _ = parse_money_with_currency(cells[prev_i], currency)
            prev_amount = quantize_money(abs(p_val))

        row_date = (
            cells[date_i].strip() if date_i is not None and date_i < len(cells) else ""
        )

        grouped_rows[(name, currency)].append(
            {
                "name": name,
                "category": category,
                "amount": amount,
                "currency": currency,
                "cadence": cadence,
                "prev_amount": prev_amount,
                "date": row_date,
                "status": status,
            }
        )

    records: list[SubscriptionRecord] = []
    hikes: list[PriceHikeAlert] = []

    for (_, _), entries in sorted(grouped_rows.items()):
        # Sort by date if dates are present
        if all(e["date"] for e in entries):
            entries.sort(key=lambda e: e["date"])
        latest = entries[-1]
        prev_amount = latest["prev_amount"]
        prev_date = ""
        if prev_amount is None and len(entries) >= 2:
            prev_amount = entries[-2]["amount"]
            prev_date = entries[-2]["date"]

        factor = CADENCE_TO_MONTHLY.get(latest["cadence"], Decimal("1"))
        monthly = quantize_money(latest["amount"] * factor)
        annual = quantize_money(monthly * Decimal("12"))

        records.append(
            SubscriptionRecord(
                name=latest["name"],
                category=latest["category"],
                amount=latest["amount"],
                currency=latest["currency"],
                cadence=latest["cadence"],
                monthly_amount=monthly,
                annual_amount=annual,
                previous_amount=prev_amount,
                latest_date=latest["date"],
                previous_date=prev_date,
                status=latest["status"],
            )
        )

        if (
            prev_amount is not None
            and prev_amount > 0
            and latest["amount"] > prev_amount
        ):
            delta = quantize_money(latest["amount"] - prev_amount)
            pct = quantize_money((delta / prev_amount) * Decimal("100"))
            hikes.append(
                PriceHikeAlert(
                    name=latest["name"],
                    category=latest["category"],
                    currency=latest["currency"],
                    previous_amount=prev_amount,
                    current_amount=latest["amount"],
                    delta=delta,
                    percent_change=pct,
                    previous_date=prev_date,
                    latest_date=latest["date"],
                )
            )

    return records, hikes


def parse_subscriptions_journal(
    text: str,
    account_prefix: str | None = None,
    default_currency: str = "EUR",
) -> tuple[list[SubscriptionRecord], list[PriceHikeAlert]]:
    txns = parse_hledger_journal(text, default_currency=default_currency)

    # Group charges by (merchant, category, currency)
    charges: dict[tuple[str, str, str], list[tuple[date, Decimal, str]]] = defaultdict(
        list
    )

    for txn in txns:
        cadence_tag = ""
        tag_match = re.search(r"cadence:([a-zA-Z\-]+)", txn.comment, re.IGNORECASE)
        if tag_match:
            cadence_tag = normalize_cadence(tag_match.group(1))

        for posting in txn.postings:
            if posting.amount is None or posting.amount <= 0:
                continue
            acct = posting.account
            if account_prefix:
                if not acct.lower().startswith(account_prefix.lower()):
                    continue
            else:
                if not acct.lower().startswith("expenses:"):
                    continue

            # Derive category from account path
            parts = acct.split(":")
            if account_prefix:
                prefix_parts = account_prefix.rstrip(":").split(":")
                rem = parts[len(prefix_parts) :]
                category = ":".join(rem) if rem else parts[-1]
            else:
                category = parts[1] if len(parts) > 1 else acct

            merchant = txn.description.strip() or acct
            charges[(merchant, category, posting.currency)].append(
                (txn.txn_date, quantize_money(posting.amount), cadence_tag)
            )

    records: list[SubscriptionRecord] = []
    hikes: list[PriceHikeAlert] = []

    for (merchant, category, currency), history in sorted(charges.items()):
        history.sort(key=lambda item: item[0])
        # Without explicit prefix, only treat merchants with >=2 charges or explicit cadence tag as recurring
        has_explicit_cadence = any(c_tag for _, _, c_tag in history)
        if not account_prefix and len(history) < 2 and not has_explicit_cadence:
            continue

        dates = [d for d, _, _ in history]
        cadence = next(
            (c_tag for _, _, c_tag in reversed(history) if c_tag), ""
        ) or infer_cadence_from_dates(dates)
        latest_date, latest_amount, _ = history[-1]
        prev_amount: Decimal | None = None
        prev_date = ""
        if len(history) >= 2:
            prev_dt, prev_amount, _ = history[-2]
            prev_date = prev_dt.isoformat()

        factor = CADENCE_TO_MONTHLY.get(cadence, Decimal("1"))
        monthly = quantize_money(latest_amount * factor)
        annual = quantize_money(monthly * Decimal("12"))

        records.append(
            SubscriptionRecord(
                name=merchant,
                category=category,
                amount=latest_amount,
                currency=currency,
                cadence=cadence,
                monthly_amount=monthly,
                annual_amount=annual,
                previous_amount=prev_amount,
                latest_date=latest_date.isoformat(),
                previous_date=prev_date,
            )
        )

        if prev_amount is not None and prev_amount > 0 and latest_amount > prev_amount:
            delta = quantize_money(latest_amount - prev_amount)
            pct = quantize_money((delta / prev_amount) * Decimal("100"))
            hikes.append(
                PriceHikeAlert(
                    name=merchant,
                    category=category,
                    currency=currency,
                    previous_amount=prev_amount,
                    current_amount=latest_amount,
                    delta=delta,
                    percent_change=pct,
                    previous_date=prev_date,
                    latest_date=latest_date.isoformat(),
                )
            )

    return records, hikes


def summarize_subscriptions(
    records: Sequence[SubscriptionRecord],
    hikes: Sequence[PriceHikeAlert],
    hike_threshold_pct: Decimal = Decimal("0"),
) -> dict[str, Any]:
    by_category: dict[str, dict[str, dict[str, Decimal]]] = defaultdict(
        lambda: defaultdict(lambda: {"monthly": Decimal("0"), "annual": Decimal("0")})
    )
    totals: dict[str, dict[str, Decimal]] = defaultdict(
        lambda: {"monthly": Decimal("0"), "annual": Decimal("0")}
    )

    for rec in records:
        by_category[rec.currency][rec.category]["monthly"] += rec.monthly_amount
        by_category[rec.currency][rec.category]["annual"] += rec.annual_amount
        totals[rec.currency]["monthly"] += rec.monthly_amount
        totals[rec.currency]["annual"] += rec.annual_amount

    filtered_hikes = [h for h in hikes if h.percent_change >= hike_threshold_pct]

    return {
        "subscriptions": [
            {
                "name": r.name,
                "category": r.category,
                "amount": str(r.amount),
                "currency": r.currency,
                "cadence": r.cadence,
                "monthly_burn": str(r.monthly_amount),
                "annual_burn": str(r.annual_amount),
                "previous_amount": str(r.previous_amount)
                if r.previous_amount is not None
                else None,
                "latest_date": r.latest_date,
                "previous_date": r.previous_date,
            }
            for r in records
        ],
        "by_category": {
            curr: {
                cat: {
                    "monthly": str(quantize_money(vals["monthly"])),
                    "annual": str(quantize_money(vals["annual"])),
                }
                for cat, vals in sorted(cats.items())
            }
            for curr, cats in sorted(by_category.items())
        },
        "totals": {
            curr: {
                "monthly": str(quantize_money(vals["monthly"])),
                "annual": str(quantize_money(vals["annual"])),
            }
            for curr, vals in sorted(totals.items())
        },
        "price_hikes": [
            {
                "name": h.name,
                "category": h.category,
                "currency": h.currency,
                "previous_amount": str(h.previous_amount),
                "current_amount": str(h.current_amount),
                "delta": str(h.delta),
                "percent_change": str(h.percent_change),
                "previous_date": h.previous_date,
                "latest_date": h.latest_date,
            }
            for h in filtered_hikes
        ],
    }


# ---------------------------------------------------------------------------
# Subcommands
# ---------------------------------------------------------------------------


def cmd_csv_review(args: argparse.Namespace) -> int:
    csv_path = Path(args.csv_file)
    config = load_rules_config(Path(args.rules)) if args.rules else RulesConfig()

    if args.account:
        config.default_account = args.account
    if args.default_expense:
        config.default_expense = args.default_expense
    if args.default_income:
        config.default_income = args.default_income
    if args.currency:
        config.currency = args.currency.upper()

    col_overrides = dict(config.columns)
    for key, attr in (
        ("date", "date_col"),
        ("payee", "payee_col"),
        ("description", "desc_col"),
        ("amount", "amount_col"),
        ("debit", "debit_col"),
        ("credit", "credit_col"),
        ("currency", "currency_col"),
    ):
        val = getattr(args, attr, None)
        if val:
            col_overrides[key] = val

    journal_path = Path(args.journal) if args.journal else None
    output_path = Path(args.output) if args.output else None
    if journal_path and output_path and journal_path.resolve() == output_path.resolve():
        print(
            "error: --output must be a separate staging file, never the main --journal",
            file=sys.stderr,
        )
        return 2

    rows, _detected_source = parse_bank_export(
        csv_path,
        source=args.source,
        delimiter=args.delimiter,
        column_overrides=col_overrides,
        default_currency=config.currency,
        skip_rows=args.skip_rows,
        date_order=args.date_order,
        invert_sign=args.invert_sign,
    )

    existing_txns: list[JournalTransaction] = []
    if journal_path and journal_path.exists():
        existing_txns = parse_hledger_journal(
            journal_path.read_text(encoding="utf-8"),
            default_currency=config.currency,
        )

    reviewed: list[ReviewedTransaction] = []
    for row in rows:
        counter_account, payee, matched_rule, tags = classify_row(row, config)
        dup_ref, dup_reason = (
            find_potential_duplicate(
                row, existing_txns, date_window_days=args.date_window
            )
            if existing_txns
            else (None, "")
        )
        reviewed.append(
            ReviewedTransaction(
                row=row,
                counter_account=counter_account,
                bank_account=config.default_account,
                normalized_payee=payee,
                matched_rule=matched_rule,
                tags=tags,
                duplicate_of=dup_ref,
                duplicate_reason=dup_reason,
            )
        )

    proposed_entries = [
        format_hledger_entry(item)
        for item in reviewed
        if args.include_duplicates or item.duplicate_of is None
    ]
    duplicates = [item for item in reviewed if item.duplicate_of is not None]

    if output_path:
        output_path.parent.mkdir(parents=True, exist_ok=True)
        staged_text = "\n\n".join(proposed_entries) + ("\n" if proposed_entries else "")
        output_path.write_text(staged_text, encoding="utf-8")

    if args.json:
        payload = {
            "total_rows": len(reviewed),
            "proposed_count": len(proposed_entries),
            "duplicate_count": len(duplicates),
            "staged_output": str(output_path) if output_path else None,
            "transactions": [
                {
                    "row": r.row.row_number,
                    "date": r.row.txn_date.isoformat(),
                    "payee": r.normalized_payee,
                    "description": r.row.description,
                    "amount": str(r.row.amount),
                    "currency": r.row.currency,
                    "bank_account": r.bank_account,
                    "counter_account": r.counter_account,
                    "matched_rule": r.matched_rule or None,
                    "tags": r.tags,
                    "duplicate_of": r.duplicate_of,
                    "duplicate_reason": r.duplicate_reason or None,
                    "hledger_entry": format_hledger_entry(r),
                }
                for r in reviewed
            ],
        }
        print(json.dumps(payload, indent=2, ensure_ascii=False))
        return 0

    print(
        f"Reviewed {len(reviewed)} CSV rows: {len(proposed_entries)} proposed, "
        f"{len(duplicates)} potential duplicate(s)."
    )
    if duplicates:
        print(
            "\nPotential duplicates (skipped from staging unless --include-duplicates):"
        )
        for dup in duplicates:
            print(
                f"  - row {dup.row.row_number}: {dup.row.txn_date.isoformat()} {dup.normalized_payee} "
                f"({dup.row.amount} {dup.row.currency}) -> {dup.duplicate_of} [{dup.duplicate_reason}]"
            )
    if proposed_entries:
        print("\nProposed hledger entries:")
        print("\n\n".join(proposed_entries))
    if output_path:
        print(f"\nStaged {len(proposed_entries)} entries to {output_path}")
    return 0


def cmd_subscriptions(args: argparse.Namespace) -> int:
    input_path = Path(args.input_file)
    text = input_path.read_text(encoding="utf-8")

    fmt = args.format
    if fmt == "auto":
        if input_path.suffix.lower() in {".md", ".markdown"}:
            fmt = "markdown"
        elif input_path.suffix.lower() in {".journal", ".hledger", ".ledger"}:
            fmt = "journal"
        else:
            # Inspect content for Markdown table header
            fmt = (
                "markdown"
                if any(line.strip().startswith("|") for line in text.splitlines()[:20])
                else "journal"
            )

    if fmt == "markdown":
        records, hikes = parse_subscriptions_markdown(
            text, default_currency=args.currency.upper()
        )
    else:
        records, hikes = parse_subscriptions_journal(
            text,
            account_prefix=args.account_prefix,
            default_currency=args.currency.upper(),
        )

    threshold = Decimal(str(args.hike_threshold))
    summary = summarize_subscriptions(records, hikes, hike_threshold_pct=threshold)

    if args.json:
        print(json.dumps(summary, indent=2, ensure_ascii=False))
        return 0

    if not records:
        print("No active subscriptions found.")
        return 0

    print(f"Active subscriptions ({len(records)}):")
    for r in records:
        print(
            f"  - {r.name:<28} [{r.category:<16}] "
            f"{r.amount:>8.2f} {r.currency} ({r.cadence:<10}) "
            f"-> {r.monthly_amount:>7.2f}/mo | {r.annual_amount:>8.2f}/yr"
        )

    print("\nBurn by category:")
    for curr, cats in summary["by_category"].items():
        for cat, vals in cats.items():
            print(
                f"  - {cat:<24} {vals['monthly']:>8} {curr}/mo | {vals['annual']:>9} {curr}/yr"
            )
        tot = summary["totals"][curr]
        print(
            f"  TOTAL ({curr}):               {tot['monthly']:>8} {curr}/mo | {tot['annual']:>9} {curr}/yr"
        )

    if summary["price_hikes"]:
        print("\nPRICE HIKE ALERTS:")
        for h in summary["price_hikes"]:
            dates_note = (
                f" ({h['previous_date']} -> {h['latest_date']})"
                if h["previous_date"] or h["latest_date"]
                else ""
            )
            print(
                f"  ! {h['name']} [{h['category']}]: "
                f"{h['previous_amount']} -> {h['current_amount']} {h['currency']} "
                f"(+{h['delta']} {h['currency']}, +{h['percent_change']}%){dates_note}"
            )
    else:
        print("\nNo price hikes detected.")
    return 0
