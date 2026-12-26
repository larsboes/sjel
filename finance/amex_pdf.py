"""Read the cycle dates and the two balances from an American Express Germany statement PDF.

The layout is unverified: no real statement was available. The reader accepts an amount beside or
below its label and refuses everything that it cannot read in exactly one way. The PDF gives no
bookings. The CSV export has them, and the balance check of the import joins the two.
"""

import re
from dataclasses import dataclass
from datetime import date
from decimal import Decimal

from finance_io import parse_date_str, parse_decimal_amount

OPENING = re.compile(r"Saldo\s+der\s+Vorabrechnung", re.I)
CLOSING = re.compile(r"Neuer\s+Saldo", re.I)
MONEY = re.compile(
    r"(?<![\d.,])([-+]?\s?(?:\d{1,3}(?:\.\d{3})+|\d+),\d\d)(?![\d.,])(\s?-(?!\s?\d))?(?:\s*(?:€|EUR))?(\s*CR\b)?"
)
# Only these may stand between a label and its amount on the same line.
FILLER = re.compile(r"[\s:.…*€]*(?:EUR|in EUR|in Euro)?[\s:.…*€]*", re.I)
DATE = r"(\d{1,2}[./]\d{1,2}[./]\d{2}(?:\d{2})?)"
RANGE = re.compile(DATE + r"\s*(?:bis(?:\s+zum)?|-|–|—)\s*" + DATE, re.I)
CYCLE_DAYS = range(20, 46)
LINES_BELOW = 3
HEADER_LINES = 15


@dataclass(frozen=True)
class Statement:
    start: date
    end: date
    opening: Decimal
    closing: Decimal
    platinum: bool  # The head of the first page names the Platinum card.


def is_statement(text):
    return bool(
        re.search(r"American\s+Express", text, re.I)
        and OPENING.search(text)
        and CLOSING.search(text)
    )


def _ledger_value(found):
    """The statement prints debt as a positive amount. The ledger stores it as a negative one."""
    amount = parse_decimal_amount(found[1])
    if found[2] or found[3]:
        amount = -abs(amount)
    return -amount or Decimal("0.00")


def _below(lines, label):
    """Return the one amount that overlaps the label's columns in the next line with amounts."""
    for line in lines[:LINES_BELOW]:
        amounts = list(MONEY.finditer(line))
        if amounts:
            under = [
                m
                for m in amounts
                if m.start() < label.end() and m.end() > label.start()
            ]
            return under[0] if len(under) == 1 else None
    return None


def _balance(text, pattern):
    lines = text.splitlines()
    beside, below = set(), set()
    for number, line in enumerate(lines):
        for label in pattern.finditer(line):
            gap = FILLER.match(line, label.end())
            if found := MONEY.match(line, gap.end()):
                beside.add(_ledger_value(found))
            elif found := _below(lines[number + 1 :], label):
                below.add(_ledger_value(found))
    values = beside or below
    if len(values) != 1:
        raise ValueError("Sjel cannot read the balances of this Amex statement.")
    return values.pop()


def parse_statement(text):
    cycles = set()
    for first, last in RANGE.findall(text):
        try:
            start, end = parse_date_str(first), parse_date_str(last)
        except ValueError:
            continue
        if (end - start).days in CYCLE_DAYS:
            cycles.add((start, end))
    if len(cycles) != 1:
        raise ValueError("Sjel cannot read the cycle dates of this Amex statement.")
    start, end = cycles.pop()
    head = [line for line in text.splitlines() if line.strip()][:HEADER_LINES]
    return Statement(
        start,
        end,
        _balance(text, OPENING),
        _balance(text, CLOSING),
        any(re.search(r"\bplatinum\b", line, re.I) for line in head),
    )
