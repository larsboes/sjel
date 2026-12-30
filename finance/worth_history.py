"""Net worth over time, from the ledger rows, the broker snapshots and the typed values.

It adds nothing that the data does not hold. A total exists only on days when every account has a value.
"""

import json
import sys
from bisect import bisect_right
from datetime import date, timedelta
from decimal import Decimal
from itertools import accumulate

import accounts_file
from ledger_store import load_vault_ledger
from networth import _held_positions, _money, _read_account, snapshots
from overview import STALE_DAYS, Paint, _month_end, table, use_color

ZERO = Decimal(0)
MONTHS = 36
SERIES = {
    "total": accounts_file.KINDS,
    "securities": ("securities",),
    "liquid": ("cash", "savings"),
}


class Account:
    """The known values of one account by day."""

    def __init__(self, entry, days, values, *, starts_at_zero=False):
        self.id, self.name, self.kind = entry["id"], entry["name"], entry["kind"]
        self.days, self.values = days, values
        # Ledger rows cover the time between them. Two snapshots do not.
        self.is_ledger = "ledger" in entry
        self.starts_at_zero = starts_at_zero

    def at(self, day):
        """Return the value and whether it is carried on from an older day. None is unknown."""
        index = bisect_right(self.days, day) - 1
        if index < 0:
            return (ZERO, False) if self.starts_at_zero else (None, False)
        covered = self.is_ledger and index + 1 < len(self.days)
        old = (day - self.days[index]).days > STALE_DAYS
        return self.values[index], old and not covered


def _ledger_account(entry, rows, closed):
    name = entry["ledger"].strip().lower()
    own = sorted((r for r in rows if r.account == name), key=lambda r: r.txn_date)
    if any(row.currency != "EUR" for row in own):
        raise ValueError(f"{entry['id']}: the ledger account has non-EUR rows.")
    sums = {}
    for row, value in zip(own, accumulate(row.amount for row in own)):
        sums[row.txn_date] = value
    # An opening entry says that the account had money before its first row.
    begun = bool(own) and own[0].category.startswith("equity:")
    account = Account(entry, list(sums), list(sums.values()), starts_at_zero=not begun)
    if name in closed and own:
        # Nobody expects new rows, so the last balance stays current.
        account.days.append(date.max)
        account.values.append(account.values[-1])
    return account


def _snapshot_account(entry, ledger_dir, today):
    days, values, unread = [], [], 0
    for day, folder in snapshots(ledger_dir):
        if day > today:
            continue
        try:
            held = _held_positions(folder / "holdings.json", entry["id"])
        except (OSError, ValueError):
            unread += 1
            continue
        value = sum((row["value"] for row in held), ZERO)
        if days and days[-1] == day:
            values[-1] = value
        else:
            days.append(day)
            values.append(value)
    return Account(entry, days, values), unread


def _load(accounts_path, ledger_dir, today):
    config, sources = accounts_file.load(accounts_path)
    closed = accounts_file.closed_ledger_accounts(accounts_path)
    rows = load_vault_ledger(ledger_dir) if "ledger" in sources else []
    rows = [row for row in rows if row.txn_date <= today]
    accounts, notes = [], []
    for entry, source in zip(config["accounts"], sources):
        if source == "ledger":
            account = _ledger_account(entry, rows, closed)
        elif source == "scalable":
            account, unread = _snapshot_account(entry, ledger_dir, today)
            if unread:
                notes.append(f"{entry['name']}: {unread} snapshots are not readable.")
        elif source == "missing":
            account = Account(entry, [], [])
        else:
            value, day, _, _ = _read_account(
                entry, source, accounts_path.parent, ledger_dir, rows
            )
            account = Account(entry, [day], [value])
        # As in `networth`, an account without any data is named but not counted.
        if account.days:
            accounts.append(account)
        else:
            notes.append(f"{entry['name']}: no data, so it is not counted.")
    return accounts, notes


def _days(accounts, today, months):
    """Each month end and the last day with data.

    A salary and a rent move cash within a month, so other days would show a zigzag.
    """
    known = [day for account in accounts for day in account.days if day <= today]
    if not known:
        return []
    first, last = min(known), max(known)
    index = today.year * 12 + today.month - 1 - months
    first = max(first, date(index // 12, index % 12 + 1, 1))
    days = {last}
    day = _month_end(first)
    while day < last:
        days.add(day)
        day = _month_end(day + timedelta(days=1))
    return sorted(days)


def worth_history(accounts_path, ledger_dir, today, months=MONTHS):
    if months < 1:
        raise ValueError("--months must be at least 1.")
    accounts, notes = _load(accounts_path, ledger_dir, today)
    days = _days(accounts, today, months)
    series = []
    for name, kinds in SERIES.items():
        own = [account for account in accounts if account.kind in kinds]
        shown = set(days)
        if days and name == "securities":
            # Prices move every day, so each valuation counts.
            first = days[0].replace(day=1)
            shown |= {d for a in own for d in a.days if first <= d <= days[-1]}
        points = []
        for day in sorted(shown):
            found = [account.at(day) for account in own]
            if not found or any(value is None for value, _ in found):
                continue
            points.append(
                {
                    "date": day.isoformat(),
                    "value_eur": _money(sum((value for value, _ in found), ZERO)),
                    # At least one account has no newer data, so its last value goes on.
                    "carried": any(old for _, old in found),
                }
            )
        series.append({"id": name, "points": points})
    late = [
        account
        for account in accounts
        if days and account.at(days[0])[0] is None and account.days[0] > days[0]
    ]
    total = series[0]["points"]
    return {
        "as_of": today.isoformat(),
        "last": days[-1].isoformat() if days else None,
        "total_from": total[0]["date"] if total else None,
        "series": series,
        # Why the total starts late: the first value of each of these accounts.
        "starts": [
            {"name": account.name, "from": account.days[0].isoformat()}
            for account in sorted(late, key=lambda account: account.days[0])
        ],
        "ends": [
            {"name": account.name, "to": account.days[-1].isoformat()}
            for account in accounts
            if days and account.at(today)[1]
        ],
        "notes": notes,
    }


def render(report, paint):
    if not report["last"]:
        return "No dated values yet."
    by_day = {}
    for entry in report["series"]:
        for point in entry["points"]:
            mark = "*" if point["carried"] else ""
            by_day.setdefault(point["date"], {})[entry["id"]] = (
                point["value_eur"] + mark
            )
    out = [paint(f"Net worth over time, data to {report['last']}", "bold"), ""]
    out += table(
        ["Day", "Net worth", "Securities", "Cash and savings"],
        [
            [day, *(row.get(name, "–") for name in SERIES)]
            for day, row in sorted(by_day.items())
        ],
        paint,
    )
    out += ["", "* An account has no newer data. Its last value goes on."]
    out += [f"{row['name']}: first value {row['from']}" for row in report["starts"]]
    out += [f"{row['name']}: no data after {row['to']}" for row in report["ends"]]
    return "\n".join(out + report["notes"])


def cmd_worth_history(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = worth_history(accounts, ledger_dir, date.today(), args.months)
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
