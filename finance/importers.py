"""Bank and broker CSV adapters: source detection and parsing into BankRow."""

from __future__ import annotations

import csv
import io
import re
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from pathlib import Path
from typing import Any, Sequence

import scalable
import trade_republic_pdf
from finance_io import (
    _read_csv_text,
    detect_csv_delimiter,
    header_delimiter,
    parse_date_str,
    parse_decimal_amount,
    parse_money_with_currency,
    quantize_money,
)

SOURCE_DEFAULT_ACCOUNTS = {
    "amex": "liabilities:card:amex",
    "ing": "assets:bank:ing",
    "trade-republic": "assets:broker:trade-republic:cash",
    "scalable": scalable.BROKER_ACCOUNT,
    "scalable-overnight": scalable.OVERNIGHT_ACCOUNT,
    "generic": "assets:bank:checking",
}

AMEX_AMOUNT_RE = re.compile(r"-?(?:\d{1,3}(?:\.\d{3})+|\d+),\d{2}")

AMEX_REPAYMENT_RE = re.compile(
    r"\b(erhaltene\s+zahlung|zahlung(?:/(?:überweisung|ueberweisung))?\s+erhalten|lastschrift|payment\s+received|besten\s+dank)\b",
    re.IGNORECASE,
)

TR_INVESTMENT_TYPES = {
    "sparplan",
    "savings plan",
    "savings_plan",
    "savings_plan_execution",
    "savings_plan_buy",
    "handel",
    "trade",
    "kauf",
    "verkauf",
    "buy",
    "sell",
}

TR_TRANSFER_TYPES = {
    "einzahlung",
    "auszahlung",
    "deposit",
    "withdrawal",
    "überweisung",
    "ueberweisung",
    "transfer",
    # Native export (2026-04) cash types, from Portfolio Performance's TradeRepublicCSVExtractor.
    "customer_inbound",
    "customer_inpayment",
    "customer_outbound_request",
    "transfer_in",
    "transfer_inbound",
    "transfer_instant_inbound",
    "transfer_instant_outbound",
    "transfer_out",
    "transfer_outbound",
    "transfer_direct_debit_inbound",
    "viban_transfer_inbound",
    "viban_transfer_outbound",
    "manual_cash_transfer",
}

TR_INTEREST_TYPES = {"zinsen", "interest", "interest_payment"}
TR_DIVIDEND_TYPES = {
    "dividende",
    "dividend",
    "distribution",
    "ertrag",
    "ausschüttung",
    "ausschuettung",
}

# Common German & English bank CSV column header aliases (normalized lowercase)
COLUMN_ALIASES: dict[str, tuple[str, ...]] = {
    "date": (
        "date",
        "booking date",
        "transaction date",
        "value date",
        "buchungstag",
        "buchungsdatum",
        "valutadatum",
        "wertstellung",
        "datum",
    ),
    "payee": (
        "payee",
        "merchant",
        "name",
        "counterparty",
        "recipient",
        "begünstigter",
        "beguenstigter",
        "begünstigter/zahlungspflichtiger",
        "empfänger",
        "empfaenger",
        "auftraggeber",
        "auftraggeber/empfänger",
        "zahlungsempfänger",
    ),
    "description": (
        "description",
        "memo",
        "purpose",
        "reference",
        "details",
        "narrative",
        "verwendungszweck",
        "buchungstext",
        "beschreibung",
    ),
    "amount": (
        "amount",
        "betrag",
        "umsatz",
        "value",
        "sum",
    ),
    "debit": (
        "debit",
        "outflow",
        "withdrawal",
        "soll",
        "belastung",
        "ausgabe",
    ),
    "credit": (
        "credit",
        "inflow",
        "deposit",
        "haben",
        "gutschrift",
        "einnahme",
    ),
    "currency": (
        "currency",
        "währung",
        "waehrung",
        "curr",
    ),
}

WORD_RE = re.compile(r"[a-zA-Z0-9äöüßÄÖÜ]{2,}")


@dataclass
class BankRow:
    row_number: int
    txn_date: date
    payee: str
    description: str
    amount: Decimal
    currency: str
    external_id: str = ""
    tx_type: str = ""
    running_balance: Decimal | None = None
    source_format: str = "generic"
    bank_category: str = ""  # The bank's own category label, e.g. Amex `Kategorie`.


def _resolve_column(
    headers: Sequence[str], override: str | None, logical_name: str
) -> str | None:
    header_map = {h.strip().lower(): h for h in headers}
    if override:
        key = override.strip().lower()
        if key in header_map:
            return header_map[key]
        raise ValueError(
            f"Configured column {override!r} for {logical_name} not found in headers: {list(headers)}"
        )

    aliases = COLUMN_ALIASES.get(logical_name, ())
    for alias in aliases:
        if alias in header_map:
            return header_map[alias]
    # Substring fallback for verbose bank headers like "Betrag (EUR)"
    for alias in aliases:
        for h_low, orig in header_map.items():
            if alias in h_low:
                return orig
    return None


def _exact_column(headers: Sequence[str], *names: str) -> str | None:
    """Return the first header equal to one of `names`, ignoring case and outer spaces."""
    return next((h for h in headers if h.strip().lower() in names), None)


def _collapse_ws(text: str) -> str:
    return " ".join(text.split())


def detect_bank_source(text: str) -> str:
    """Auto-detect known German bank/broker CSV export formats from headers."""
    lines = [line.strip() for line in text.splitlines()[:30] if line.strip()]
    for line in lines:
        low = line.lower()
        # ING Germany CSV header (preceded by metadata lines)
        if (
            "buchung" in low
            and ("auftraggeber/empfänger" in low or "auftraggeber/empfaenger" in low)
            and "betrag" in low
        ):
            return "ing"
    if not lines:
        return "generic"
    first = lines[0].lower()
    if (
        "datum" in first
        and "beschreibung" in first
        and "betrag" in first
        and ("betreff" in first or "erscheint auf ihrer abrechnung als" in first)
    ):
        return "amex"
    if scalable.is_csv(text):
        return "scalable"
    if (
        ("datum" in first or "date" in first)
        and ("typ" in first or "type" in first)
        and (
            "betrag" in first
            or "wert" in first
            or "amount" in first
            or "value" in first
        )
        and any(
            key in first
            for key in (
                "isin",
                "beschreibung",
                "description",
                "titel",
                "transaction_id",
            )
        )
    ):
        return "trade-republic"
    return "generic"


def parse_amex_csv(text: str, default_currency: str = "EUR") -> list[BankRow]:
    """Parse American Express Germany CSV export (DD/MM/YYYY, inverted sign, Betreff ref)."""
    stripped = text.lstrip("\ufeff\r\n")
    if not stripped:
        return []
    delim = header_delimiter(stripped.splitlines()[0])
    reader = csv.DictReader(io.StringIO(stripped), delimiter=delim)
    if not reader.fieldnames:
        return []

    date_col = _resolve_column(reader.fieldnames, None, "date")
    desc_col = _resolve_column(reader.fieldnames, None, "description")
    amount_col = _resolve_column(reader.fieldnames, None, "amount")
    ref_col = _exact_column(reader.fieldnames, "betreff", "reference")
    # Exports since 2026-09 add a `Kategorie` column. Older exports lack it.
    category_col = _exact_column(reader.fieldnames, "kategorie", "category")
    if not date_col or not amount_col:
        raise ValueError(f"Amex CSV missing date or amount column: {reader.fieldnames}")

    rows: list[BankRow] = []
    # `idx` counts records. A quoted field with line breaks (Adresse) spans several lines.
    for idx, raw_row in enumerate(reader, start=2):
        raw_date = (raw_row.get(date_col) or "").strip()
        raw_desc = _collapse_ws(raw_row.get(desc_col) or "") if desc_col else ""
        raw_amt = (raw_row.get(amount_col) or "").strip()
        if (
            not raw_date
            or not raw_amt
            or not raw_desc
            or None in raw_row
            or None in raw_row.values()
        ):
            raise ValueError(f"Incomplete Amex row {idx}.")
        txn_date = parse_date_str(raw_date, date_order="dmy")
        # Amex Germany writes German amounts with two decimals. Anything else, such as "1,234",
        # is ambiguous between a decimal and a thousands separator.
        if not AMEX_AMOUNT_RE.fullmatch(raw_amt):
            raise ValueError(f"Check the amount format at Amex row {idx}.")
        amount, currency = parse_money_with_currency(raw_amt, default_currency)
        # Amex Germany exports charges as positive numbers and credits/repayments as negative.
        # Vault ledger records outflows as negative and inflows/repayments as positive.
        amount = quantize_money(-amount)
        ext_id = ""
        if ref_col:
            ext_id = (raw_row.get(ref_col) or "").strip().strip("'\"")

        if amount > 0 and AMEX_REPAYMENT_RE.search(raw_desc):
            tx_type = "card-repayment"
        elif amount > 0:
            tx_type = "card-refund"
        else:
            tx_type = "card-charge"

        rows.append(
            BankRow(
                row_number=idx,
                txn_date=txn_date,
                payee=raw_desc,
                description=raw_desc,
                amount=amount,
                currency=currency,
                external_id=ext_id,
                tx_type=tx_type,
                source_format="amex",
                bank_category=_collapse_ws(raw_row.get(category_col) or "")
                if category_col
                else "",
            )
        )
    return rows


def parse_ing_csv(text: str, default_currency: str = "EUR") -> list[BankRow]:
    """Parse ING Germany CSV export (skips metadata preamble, handles duplicate Währung columns)."""
    lines = text.splitlines()
    header_idx: int | None = None
    for i, line in enumerate(lines):
        low = line.lower()
        if (
            "buchung" in low
            and "betrag" in low
            and ("auftraggeber/empfänger" in low or "auftraggeber/empfaenger" in low)
        ):
            header_idx = i
            break
    if header_idx is None:
        raise ValueError(
            "Could not find ING CSV header row (expected 'Buchung;...;Betrag')"
        )

    delim = header_delimiter(lines[header_idx])
    body = "\n".join(lines[header_idx:])
    reader = csv.reader(io.StringIO(body), delimiter=delim)
    headers = [h.strip() for h in next(reader, [])]
    low_headers = [h.lower() for h in headers]

    def find_idx(*names: str) -> int | None:
        for name in names:
            for i, h in enumerate(low_headers):
                if h == name:
                    return i
        for name in names:
            for i, h in enumerate(low_headers):
                if name in h:
                    return i
        return None

    date_i = find_idx("buchung", "buchungstag", "valuta")
    payee_i = find_idx("auftraggeber/empfänger", "auftraggeber/empfaenger", "empfänger")
    type_i = find_idx("buchungstext")
    purpose_i = find_idx("verwendungszweck")
    amount_i = find_idx("betrag")
    saldo_i = find_idx("saldo")
    if date_i is None or amount_i is None:
        raise ValueError(f"ING CSV missing Buchung or Betrag column: {headers}")

    # ING puts a "Währung" column immediately after Saldo and another immediately after Betrag.
    curr_i: int | None = None
    if amount_i + 1 < len(low_headers) and (
        "währung" in low_headers[amount_i + 1]
        or "waehrung" in low_headers[amount_i + 1]
    ):
        curr_i = amount_i + 1
    else:
        curr_i = find_idx("währung", "waehrung", "currency")

    def cell(r: list[str], idx: int | None) -> str:
        if idx is None or idx >= len(r):
            return ""
        return r[idx].strip()

    rows: list[BankRow] = []
    for row_num, raw_row in enumerate(reader, start=header_idx + 2):
        raw_date = cell(raw_row, date_i)
        raw_amt = cell(raw_row, amount_i)
        if not any(raw_row):
            continue
        if not raw_date or not raw_amt or len(raw_row) != len(headers):
            raise ValueError(f"Incomplete ING row {row_num}.")
        txn_date = parse_date_str(raw_date, date_order="dmy")
        payee = _collapse_ws(cell(raw_row, payee_i))
        tx_type = _collapse_ws(cell(raw_row, type_i))
        purpose = _collapse_ws(cell(raw_row, purpose_i))
        curr_hint = cell(raw_row, curr_i).upper() or default_currency
        amount, currency = parse_money_with_currency(raw_amt, curr_hint)

        running_balance: Decimal | None = None
        raw_saldo = cell(raw_row, saldo_i)
        if currency != curr_hint or amount != quantize_money(amount):
            raise ValueError(f"Check the amount and currency at ING row {row_num}.")
        if raw_saldo:
            hint = currency
            if (
                saldo_i is not None
                and saldo_i + 1 < len(headers)
                and low_headers[saldo_i + 1] in {"währung", "waehrung", "currency"}
            ):
                hint = cell(raw_row, saldo_i + 1).upper() or currency
            bal, bal_currency = parse_money_with_currency(raw_saldo, hint)
            if (
                hint != currency
                or bal_currency != currency
                or bal != quantize_money(bal)
            ):
                raise ValueError(
                    f"Check the balance and currency at ING row {row_num}."
                )
            running_balance = quantize_money(bal)

        desc_parts = [p for p in (payee, purpose, tx_type) if p]
        description = (
            " · ".join(desc_parts) if desc_parts else payee or "ING transaction"
        )
        rows.append(
            BankRow(
                row_number=row_num,
                txn_date=txn_date,
                payee=payee,
                description=description,
                amount=quantize_money(amount),
                currency=currency,
                tx_type=tx_type,
                running_balance=running_balance,
                source_format="ing",
            )
        )
    return rows


def parse_trade_republic_csv(text: str, default_currency: str = "EUR") -> list[BankRow]:
    """Parse Trade Republic native transaction CSV export (German or English headers)."""
    stripped = text.lstrip("\ufeff\r\n")
    if not stripped:
        return []
    delim = header_delimiter(stripped.splitlines()[0])
    reader = csv.DictReader(io.StringIO(stripped), delimiter=delim)
    if not reader.fieldnames:
        return []

    date_col = _resolve_column(reader.fieldnames, None, "date")
    desc_col = _resolve_column(reader.fieldnames, None, "description") or _exact_column(
        reader.fieldnames, "titel", "title"
    )
    amount_col = _resolve_column(reader.fieldnames, None, "amount") or _exact_column(
        reader.fieldnames, "wert", "value", "gesamt", "total"
    )
    type_col = _exact_column(reader.fieldnames, "typ", "type")
    columns = {h.strip().lower(): h for h in reader.fieldnames}
    native = "transaction_id" in columns
    if (
        native
        and not {"fee", "tax", "currency", "category", "type", "amount"}
        <= columns.keys()
    ):
        raise ValueError("Incomplete Trade Republic cash export header.")
    isin_col = columns.get("isin") or columns.get("symbol")
    curr_col = _resolve_column(reader.fieldnames, None, "currency")

    if not date_col or not amount_col:
        raise ValueError(
            f"Trade Republic CSV missing date or amount column: {reader.fieldnames}"
        )

    rows: list[BankRow] = []
    for idx, raw_row in enumerate(reader, start=2):

        def field(name, raw_row=raw_row):
            return (raw_row.get(columns.get(name, "")) or "").strip()

        raw_date = (raw_row.get(date_col) or "").strip()
        raw_amt = (raw_row.get(amount_col) or "").strip()
        tx_type = _collapse_ws(raw_row.get(type_col) or "") if type_col else ""
        external_id = field("transaction_id")
        if native and field("category").upper() == "CORPORATE_ACTION":
            # Splits, redemptions and maturities. Portfolio Performance treats them as informational:
            # the cash moves in a separate CASH row. Skip them only when they carry no cash.
            if any(
                parse_decimal_amount(v)
                for v in (raw_amt, field("fee"), field("tax"))
                if v
            ):
                raise ValueError(
                    f"Review the corporate action with cash at row {idx} separately."
                )
            continue
        if (
            not raw_date
            or not tx_type
            or None in raw_row
            or None in raw_row.values()
            or native
            and (not external_id or not field("currency") or not field("category"))
        ):
            raise ValueError(f"Incomplete Trade Republic row {idx}.")
        txn_date = parse_date_str(
            raw_date.split("T")[0].split(" ")[0], date_order="dmy"
        )
        base_desc = _collapse_ws(raw_row.get(desc_col) or "") if desc_col else ""
        isin = (raw_row.get(isin_col) or "").strip() if isin_col else ""
        curr_hint = (
            (raw_row.get(curr_col) or "").strip().upper() if curr_col else ""
        ) or default_currency
        if not raw_amt and not (field("fee") or field("tax")):
            raise ValueError(f"No cash amount at Trade Republic row {idx}.")
        amount, currency = parse_money_with_currency(raw_amt or "0", curr_hint)
        if native:
            amount += sum(parse_decimal_amount(field(k) or "0") for k in ("fee", "tax"))
            if currency != curr_hint:
                raise ValueError(f"Conflicting currencies at row {idx}.")
            if (
                field("category").upper() == "TRADING"
                and tx_type.lower() not in TR_INVESTMENT_TYPES
            ):
                raise ValueError(f"Unsupported trade type at row {idx}.")
            if field("category").upper() not in {"TRADING", "CASH"}:
                raise ValueError(f"Review non-cash activity at row {idx} separately.")
        desc_parts = dict.fromkeys(
            p for p in (base_desc, field("name"), isin, tx_type) if p
        )
        description = " · ".join(desc_parts)
        rows.append(
            BankRow(
                row_number=idx,
                txn_date=txn_date,
                payee=base_desc or tx_type,
                description=description,
                amount=quantize_money(amount),
                currency=currency,
                tx_type=tx_type,
                source_format="trade-republic",
                external_id=external_id,
            )
        )
    return rows


def parse_bank_csv(
    text: str,
    delimiter: str | None = None,
    column_overrides: dict[str, str] | None = None,
    default_currency: str = "EUR",
    skip_rows: int = 0,
    date_order: str = "dmy",
    invert_sign: bool = False,
) -> list[BankRow]:
    """Parse a CSV of unknown layout through column aliases or `column_overrides`."""
    lines = text.splitlines()
    if skip_rows > 0:
        lines = lines[skip_rows:]
    # Strip leading empty lines
    while lines and not lines[0].strip():
        lines.pop(0)
    if not lines:
        return []

    delim = delimiter or detect_csv_delimiter(lines)
    reader = csv.DictReader(io.StringIO("\n".join(lines)), delimiter=delim)
    if not reader.fieldnames:
        return []

    overrides = {k.lower(): v for k, v in (column_overrides or {}).items() if v}
    date_col = _resolve_column(reader.fieldnames, overrides.get("date"), "date")
    payee_col = _resolve_column(reader.fieldnames, overrides.get("payee"), "payee")
    desc_col = _resolve_column(
        reader.fieldnames, overrides.get("description"), "description"
    )
    amount_col = _resolve_column(reader.fieldnames, overrides.get("amount"), "amount")
    debit_col = _resolve_column(reader.fieldnames, overrides.get("debit"), "debit")
    credit_col = _resolve_column(reader.fieldnames, overrides.get("credit"), "credit")
    currency_col = _resolve_column(
        reader.fieldnames, overrides.get("currency"), "currency"
    )

    if not date_col:
        raise ValueError(
            f"Could not detect date column in CSV headers: {reader.fieldnames}"
        )
    if not amount_col and not (debit_col or credit_col):
        raise ValueError(
            f"Could not detect amount or debit/credit columns in CSV headers: {reader.fieldnames}"
        )

    rows: list[BankRow] = []
    for idx, raw_row in enumerate(reader, start=skip_rows + 2):
        raw_date = (raw_row.get(date_col) or "").strip()
        if not raw_date or None in raw_row or None in raw_row.values():
            raise ValueError(f"Incomplete bank row {idx}.")
        txn_date = parse_date_str(raw_date, date_order=date_order)
        payee = _collapse_ws(raw_row.get(payee_col) or "") if payee_col else ""
        desc = _collapse_ws(raw_row.get(desc_col) or "") if desc_col else ""

        currency = (
            (raw_row.get(currency_col) or "").strip().upper() if currency_col else ""
        )
        if not currency:
            currency = default_currency

        if amount_col and (raw_row.get(amount_col) or "").strip():
            amount, detected_curr = parse_money_with_currency(
                raw_row[amount_col], currency
            )
            if currency_col and raw_row.get(currency_col) and currency != detected_curr:
                raise ValueError(f"Conflicting currencies at row {idx}.")
            currency = detected_curr
        else:
            debit_raw = (raw_row.get(debit_col) or "").strip() if debit_col else ""
            credit_raw = (raw_row.get(credit_col) or "").strip() if credit_col else ""
            if not debit_raw and not credit_raw:
                raise ValueError(f"Missing amount at row {idx}.")
            amount = Decimal("0")
            if debit_raw:
                d_val, detected_curr = parse_money_with_currency(debit_raw, currency)
                amount -= abs(d_val)
                currency = detected_curr
            if credit_raw:
                c_val, detected_curr = parse_money_with_currency(credit_raw, currency)
                amount += abs(c_val)
                currency = detected_curr

        if invert_sign:
            amount = -amount

        rows.append(
            BankRow(
                row_number=idx,
                txn_date=txn_date,
                payee=payee,
                description=desc,
                amount=quantize_money(amount),
                currency=currency,
            )
        )
    return rows


class SkippingRows(list):
    """Parsed rows plus the count of each kind of export row the adapter did not post."""

    skipped: dict[str, int]
    # Period and balances that the export itself proves, or None.
    statement: dict[str, Any] | None = None


def parse_scalable_csv(text: str, default_currency: str = "EUR") -> SkippingRows:
    """Parse the Scalable broker CSV export. Only executed rows that move cash become rows."""
    fields, skipped = scalable.cash_rows(text)
    rows = SkippingRows(BankRow(**item, source_format="scalable") for item in fields)
    rows.skipped = skipped
    return rows


def parse_bank_export(
    path: Path,
    source: str = "auto",
    delimiter: str | None = None,
    column_overrides: dict[str, str] | None = None,
    default_currency: str = "EUR",
    skip_rows: int = 0,
    date_order: str = "dmy",
    invert_sign: bool = False,
) -> tuple[list[BankRow], str]:
    """Parse a bank export CSV using an auto-detected or explicit adapter."""
    if path.is_dir():
        if source not in ("auto", "scalable") or invert_sign or skip_rows:
            raise ValueError("A folder must be a Scalable snapshot without overrides.")
        fields, skipped, account = scalable.snapshot_rows(path.resolve())
        snapshot = SkippingRows(
            BankRow(**item, source_format="scalable") for item in fields
        )
        snapshot.skipped = skipped
        overnight = account == scalable.OVERNIGHT_ACCOUNT
        return snapshot, "scalable-overnight" if overnight else "scalable"
    if path.suffix.lower() == ".pdf":
        if source not in ("auto", "trade-republic") or invert_sign or skip_rows:
            raise ValueError("Only the Trade Republic statement is readable as PDF.")
        fields, statement = trade_republic_pdf.parse_statement(
            trade_republic_pdf.read_pdf(path)
        )
        booked = SkippingRows(
            BankRow(**item, source_format="trade-republic") for item in fields
        )
        booked.statement = statement
        return booked, "trade-republic"
    text = _read_csv_text(path)
    resolved = detect_bank_source(text) if source == "auto" else source
    adapters = {
        "amex": parse_amex_csv,
        "ing": parse_ing_csv,
        "trade-republic": parse_trade_republic_csv,
        "scalable": parse_scalable_csv,
    }
    if resolved in adapters and not column_overrides and not skip_rows:
        if invert_sign:
            raise ValueError("Use --source generic to override the sign convention.")
        return adapters[resolved](text, default_currency=default_currency), resolved
    rows = parse_bank_csv(
        text,
        delimiter=delimiter,
        column_overrides=column_overrides,
        default_currency=default_currency,
        skip_rows=skip_rows,
        date_order=date_order,
        invert_sign=invert_sign,
    )
    return rows, resolved


def _text_tokens(text: str) -> set[str]:
    return {m.group(0).lower() for m in WORD_RE.finditer(text)}
