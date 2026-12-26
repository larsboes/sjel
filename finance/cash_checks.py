"""Read-only ledger checks. Repeated charges are leads, not confirmed obligations."""

import calendar
from collections import defaultdict
from datetime import date

# Days between the two legs of one transfer, for import matching and the summary check.
TRANSFER_WINDOW_DAYS = 5


def _shift(day, months):
    year, month = divmod(day.year * 12 + day.month - 1 + months, 12)
    last = calendar.monthrange(year, month + 1)[1]
    return date(year, month + 1, min(day.day, last))


def recurring_charges(rows, through):
    groups = defaultdict(list)
    for row in rows:
        if row.amount < 0 and row.category.startswith("expenses:"):
            name = " ".join(row.description.casefold().split())
            groups[row.account, name, row.category].append(row)
    candidates = []
    for charges in groups.values():
        if len(charges) < 3:
            continue
        charges.sort(key=lambda r: r.txn_date)
        first, prior, last = charges[-3:]
        if first.amount != prior.amount:
            continue
        for months in (1, 3, 12):
            if any(
                abs((_shift(first.txn_date, i * months) - r.txn_date).days) > 4
                for i, r in enumerate((prior, last), 1)
            ):
                continue
            due = _shift(last.txn_date, months)
            if due > through:
                candidates.append(
                    {
                        "account": last.account,
                        "description": last.description,
                        "category": last.category,
                        "interval_months": months,
                        "next_date": due.isoformat(),
                        "last_eur": f"{-last.amount:.2f}",
                        "change_eur": f"{prior.amount - last.amount:.2f}",
                    }
                )
            break
    return sorted(candidates, key=lambda row: row["next_date"])


def unmatched_transfers(rows, window_days):
    """Require a uniquely reciprocal leg and explicit evidence of a shared route."""
    by_amount = defaultdict(list)
    for row in rows:
        by_amount[row.amount].append(row)
    candidates = {}
    for row in rows:
        candidates[row.source_id] = [
            other.source_id
            for other in by_amount[-row.amount]
            if row.account != other.account
            and row.currency == other.currency
            and abs((row.txn_date - other.txn_date).days) <= window_days
            and (
                row.category == other.account
                or other.category == row.account
                or row.category == other.category == "transfers:card-repayment"
            )
        ]
    return [
        key
        for key, matches in candidates.items()
        if len(matches) != 1 or candidates[matches[0]] != [key]
    ]
