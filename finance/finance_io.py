"""Numeric, date and CSV readers shared by cash and securities imports."""

import re
from datetime import date, datetime
from decimal import Decimal, InvalidOperation, ROUND_HALF_UP
from pathlib import Path
from typing import Sequence

CENT = Decimal("0.01")

CURRENCY_SYMBOLS = {
    "€": "EUR",
    "$": "USD",
    "£": "GBP",
    "¥": "JPY",
    "CHF": "CHF",
}


def quantize_money(val: Decimal) -> Decimal:
    if not val.is_finite():
        raise ValueError("Expected a finite amount.")
    return val.quantize(CENT, rounding=ROUND_HALF_UP)


def eur_amount(value, label):
    if isinstance(value, bool):
        raise ValueError(f"{label} must be a number.")
    n = Decimal(str(value))
    if not n.is_finite() or n < 0 or n != n.quantize(CENT):
        raise ValueError(f"{label} must be a nonnegative EUR amount in cents.")
    return n


def parse_decimal_amount(raw: str) -> Decimal:
    """Parse German ('1.234,56', '-45,90') or English ('1,234.56', '1234.56') numbers."""
    text = raw.strip()
    if not text:
        raise ValueError("Empty amount string")

    # Strip currency symbols/codes and spaces around sign
    for sym in ("€", "$", "£", "¥", "EUR", "USD", "GBP", "CHF", "JPY"):
        text = text.replace(sym, "")
    text = text.replace("\u00a0", "").replace(" ", "").strip()

    # Handle accounting parentheses like (42.50) -> -42.50
    negative = False
    if text.startswith("(") and text.endswith(")"):
        negative = True
        text = text[1:-1].strip()
    elif text.startswith("-"):
        negative = True
        text = text[1:].strip()
    elif text.startswith("+"):
        text = text[1:].strip()
    elif text.endswith("-"):
        negative = True
        text = text[:-1].strip()

    if not text:
        raise ValueError(f"Invalid amount: {raw!r}")

    has_comma = "," in text
    has_dot = "." in text

    if has_comma and has_dot:
        # Whichever separator appears last is the decimal separator
        if text.rfind(",") > text.rfind("."):
            # German: 1.234,56
            normalized = text.replace(".", "").replace(",", ".")
        else:
            # English: 1,234.56
            normalized = text.replace(",", "")
    elif has_comma:
        parts = text.split(",")
        if len(parts) == 2 and len(parts[1]) in (1, 2):
            # German decimal: 45,90 or 12,5
            normalized = text.replace(",", ".")
        elif all(len(p) == 3 for p in parts[1:]):
            # English thousands only: 1,234
            normalized = text.replace(",", "")
        else:
            normalized = text.replace(",", ".")
    elif has_dot:
        parts = text.split(".")
        if len(parts) > 2 and all(len(p) == 3 for p in parts[1:]):
            # German thousands only: 1.234.567
            normalized = text.replace(".", "")
        else:
            normalized = text
    else:
        normalized = text

    try:
        value = Decimal(normalized)
    except InvalidOperation as exc:
        raise ValueError(
            f"Could not parse amount {raw!r} (normalized {normalized!r})"
        ) from exc

    if not value.is_finite():
        raise ValueError("Expected a finite number.")
    return -value if negative else value


def parse_money_with_currency(
    raw: str, default_currency: str = "EUR"
) -> tuple[Decimal, str]:
    text = raw.strip()
    detected_currency = default_currency

    for sym, code in CURRENCY_SYMBOLS.items():
        if sym in text:
            detected_currency = code
            text = text.replace(sym, " ")
            break

    code_match = re.search(r"\b([A-Z]{3})\b", text)
    if code_match:
        detected_currency = code_match.group(1)
        text = (text[: code_match.start()] + " " + text[code_match.end() :]).strip()

    amount = parse_decimal_amount(text)
    return amount, detected_currency


def detect_csv_delimiter(sample_lines: Sequence[str]) -> str:
    """Sniff `;`, `,` or tab from up to 10 lines of a CSV whose layout is unknown.

    Scores header and data lines together and prefers `;` on a tie.
    Adapters for a known header use `header_delimiter` instead.
    """
    candidates = (";", ",", "\t")
    non_empty = [line for line in sample_lines if line.strip()][:10]
    if not non_empty:
        return ","

    best_delim = ","
    best_score = -1.0
    for delim in candidates:
        counts = [line.count(delim) for line in non_empty]
        if max(counts) == 0:
            continue
        # Prefer consistent positive column counts across header + rows
        nonzero = [c for c in counts if c > 0]
        consistency = 1.0 if len(set(nonzero)) == 1 else 0.7
        score = (sum(nonzero) / len(non_empty)) * consistency
        if score > best_score:
            best_score = score
            best_delim = delim
    return best_delim


def header_delimiter(header_line: str) -> str:
    """Choose `;` or `,` from the header line of a known bank layout.

    A known layout puts only column names on its header line, so the count there is exact.
    Data lines are not counted: they carry quoted free text, German decimal commas and quoted
    line breaks (the Amex `Adresse` field), which `detect_csv_delimiter` would score.
    Returns `,` on a tie. These layouts never use tabs.
    """
    return ";" if header_line.count(";") > header_line.count(",") else ","


def _read_csv_text(path: Path) -> str:
    raw = path.read_bytes()
    for enc in ("utf-8-sig", "cp1252", "latin-1"):
        try:
            return raw.decode(enc)
        except UnicodeDecodeError:
            continue
    return raw.decode("utf-8", errors="replace")


DATE_FORMATS_DMY = (
    "%Y-%m-%d",
    "%d.%m.%Y",
    "%d.%m.%y",
    "%Y/%m/%d",
    "%d/%m/%Y",
    "%d/%m/%y",
    "%m/%d/%Y",
)

DATE_FORMATS_MDY = (
    "%Y-%m-%d",
    "%d.%m.%Y",
    "%d.%m.%y",
    "%Y/%m/%d",
    "%m/%d/%Y",
    "%m/%d/%y",
    "%d/%m/%Y",
)


def parse_date_str(raw: str, date_order: str = "dmy") -> date:
    cleaned = raw.strip()
    formats = DATE_FORMATS_MDY if date_order == "mdy" else DATE_FORMATS_DMY
    for fmt in formats:
        try:
            return datetime.strptime(cleaned, fmt).date()
        except ValueError:
            continue
    raise ValueError(f"Unrecognized date format: {raw!r}")
