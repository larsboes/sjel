"""Read the Trade Republic account statement PDF ("Kontoauszug") for the cash ledger.

The app offers this PDF for any period. Each booking prints the balance after it, so the reader
takes the sign from the balance chain and refuses a statement with a missing or misread booking.
"""

import re
import subprocess
from collections import Counter
from datetime import date
from decimal import Decimal
from pathlib import Path

MONTHS = {
    name: number
    for number, name in enumerate(
        "Jan Feb März Apr Mai Juni Juli Aug Sept Okt Nov Dez".split(), 1
    )
}
MONTH = "|".join(MONTHS)
MONEY = re.compile(r"(-?\d{1,3}(?:\.\d{3})*,\d\d) €")
DAY = re.compile(rf"\b(\d{{1,2}})\b.*?\b({MONTH})\b.*?\b(20\d\d)\b")
PERIOD = re.compile(
    rf"DATUM +(\d\d) ({MONTH})\b\.? (\d{{4}}) - (\d\d) ({MONTH})\b\.? (\d{{4}})"
)
HEADER = re.compile(r"DATUM +TYP +(BESCHREIBUNG)")
PAGE_FURNITURE = re.compile(
    r"^ *(?:Trade Republic Bank GmbH\b|TRADE REPUBLIC BANK GMBH\b|Brunnenstraße \d|10119 Berlin\b"
    r"|Erstellt am \d{4}|UMSATZÜBERSICHT)|HRB \d+|Umsatzsteuer-ID|Seite +\d+ von"
    r"|^ {60,}[A-ZÄÖÜ][a-zäöüß]+ [A-ZÄÖÜ][a-zäöüß]+$"
)
# The type column overlaps the description column by up to two characters.
TYPE_OVERLAP = 3
# First word of the printed type -> (type for positive cash, type for negative cash).
TYPES = {
    "Handel": ("sell", "buy"),
    "Kartentransaktion": ("card_refund", "card_transaction"),
    "Überweisung": ("transfer_in", "transfer_out"),
    "SEPA-Lastschrift": ("direct_debit_return", "direct_debit"),
    "Ertrag": ("dividend", "dividend"),
    "Zinsen": ("interest", "interest"),
    "Steuern": ("tax", "tax"),
    "Empfehlung": ("bonus", "bonus"),
    "Geschenk": ("gift", "gift"),
}

# An "Ertrag" with this text pays out an expired certificate. It is a sale, not income.
EXPIRED_WARRANT = "Warrant Exercise"


def _money(raw):
    return Decimal(raw.replace(".", "").replace(",", "."))


def _day(day, month, year):
    return date(int(year), MONTHS[month], int(day))


def read_pdf(path):
    """Return the laid-out text. Needs `pdftotext` (poppler, in shell/Brewfile)."""
    result = subprocess.run(
        ["pdftotext", "-layout", str(Path(path).resolve()), "-"],
        capture_output=True,
        text=True,
    )
    if result.returncode:
        raise ValueError("pdftotext cannot read this PDF.")
    return result.stdout


def _blocks(text):
    """Yield the lines of each booking with the start column of its description."""
    column, lines = None, []
    for line in text.replace("\f", "\n\n").split("\n"):
        header = HEADER.search(line)
        if header or not line.strip() or PAGE_FURNITURE.search(line):
            if lines:
                yield column, lines
                lines = []
            if header:
                column = header.start(1)
            continue
        if column is None:
            raise ValueError("Found a booking before the table header.")
        lines.append(line)
    if lines:
        yield column, lines


def _split(column, lines):
    """Separate one booking into its date and type cell, description, amount and balance."""
    left, right, money = [], [], []
    for line in lines:
        found = list(MONEY.finditer(line))
        money += [_money(m.group(1)) for m in found]
        cell = line[: found[0].start()] if found else line
        for word in re.finditer(r"\S+", cell):
            (right if word.start() >= column - TYPE_OVERLAP else left).append(
                word.group()
            )
    if len(money) != 2:
        raise ValueError("Expected one amount and one balance per booking.")
    return " ".join(left), " ".join(right), *money


def _type(left):
    words = re.sub(rf"\b(?:\d+|{MONTH})\b\.?", " ", left)
    joined = words.replace(" ", "")
    for name, kinds in TYPES.items():
        if joined.startswith(name):
            return kinds
    raise ValueError(f"Unknown booking type {words.strip()!r}.")


def parse_statement(text):
    """Return booking fields and the statement summary. Every total must agree."""
    period = PERIOD.search(text)
    summary = re.search(r"(?m)^ *Cashkonto +(.+)$", text)
    start = text.find("UMSATZÜBERSICHT")
    end = text.find("BARMITTELÜBERSICHT")
    totals = [_money(m) for m in MONEY.findall(summary.group(1))] if summary else []
    if not period or len(totals) != 4 or not 0 <= start < end:
        raise ValueError("This is not a Trade Republic account statement.")
    opening, inflow, outflow, closing = totals
    first, last = _day(*period.groups()[:3]), _day(*period.groups()[3:])

    rows, seen, balance = [], Counter(), opening
    moved = {True: Decimal(0), False: Decimal(0)}
    for number, (column, lines) in enumerate(_blocks(text[start:end]), 1):
        try:
            left, description, size, after = _split(column, lines)
            day = DAY.search(left)
            if not day:
                raise ValueError("No booking date.")
            if balance + size != after and balance - size != after:
                raise ValueError("The balance does not follow from the previous one.")
            amount = after - balance
            incoming = amount > 0
            kind = _type(left)[0 if incoming else 1]
            if kind == "dividend" and incoming and EXPIRED_WARRANT in description:
                kind = "sell"
            booked = _day(*day.groups())
            if not first <= booked <= last:
                raise ValueError("The booking lies outside the statement period.")
        except ValueError as exc:
            raise ValueError(f"Booking {number}: {exc}") from None
        moved[incoming] += size
        balance = after
        # The PDF prints no booking ID. Date, amount and balance identify a booking, and
        # they stay the same in a longer statement.
        key = f"{booked}|{amount}|{after}"
        seen[key] += 1
        rows.append(
            {
                "row_number": number,
                "txn_date": booked,
                "payee": description,
                "description": description or kind,
                "amount": amount,
                "currency": "EUR",
                "external_id": f"tr-statement|{key}|{seen[key]}",
                "tx_type": kind,
            }
        )
    if (moved[True], moved[False], balance) != (inflow, outflow, closing):
        raise ValueError("The bookings do not add up to the statement totals.")
    return rows, {
        "period_start": first.isoformat(),
        "period_end": last.isoformat(),
        "opening": opening,
        "closing": closing,
    }
