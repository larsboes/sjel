"""Statement coverage and the managed Markdown section of Ledger.md."""

import calendar
import csv
import re
from collections import defaultdict
from datetime import date
from decimal import Decimal
from pathlib import Path

from ledger_store import note_path, replace_files

START = "<!-- sjel-finance:start -->"
END = "<!-- sjel-finance:end -->"


def _month(day):
    return day.year * 12 + day.month - 1


def _periods(first, last):
    return [
        f"{i // 12:04d}-{i % 12 + 1:02d}"
        for i in range(_month(first), _month(last) + 1)
    ]


def _statements(path):
    statements = {}
    if path:
        with Path(path).open(encoding="utf-8-sig", newline="") as stream:
            reader = csv.reader(stream, strict=True)
            if next(reader, []) != ["month", "account", "opening", "closing", "count"]:
                raise ValueError(
                    "Expected statement columns: month,account,opening,closing,count"
                )
            for month, account, opening, closing, count in reader:
                day = date.fromisoformat(month + "-01")
                key = (month, account.lower())
                if (
                    key in statements
                    or not account.strip()
                    or month != day.isoformat()[:7]
                    or not count.isdecimal()
                ):
                    raise ValueError(f"Invalid statement row {reader.line_num}.")
                a, b = Decimal(opening), Decimal(closing)
                if not all(
                    v.is_finite() and v == v.quantize(Decimal(".01")) for v in (a, b)
                ):
                    raise ValueError(f"Invalid balance at row {reader.line_num}.")
                statements[key] = (a, b, int(count))
    return statements


def coverage(rows, year=None, start=None, end=None, statements=None, account=None):
    if any(r.currency != "EUR" for r in rows):
        raise ValueError("Cash reports require EUR. Do not mix currencies.")
    if statements and (
        (start and start.day != 1)
        or (end and end.day != calendar.monthrange(end.year, end.month)[1])
    ):
        raise ValueError("Check statements for whole calendar months only.")
    source = _statements(statements)
    days = [r.txn_date for r in rows]
    if year:
        start = max(start or date.min, date(year, 1, 1))
        end = min(end or date.max, date(year, 12, 31))
    if not days and not (start and end):
        return {
            "months": [],
            "accounts": [],
            "matched": False,
            "salary_complete": False,
        }
    start = start or min(days)
    end = end or max(days)
    if start > end:
        raise ValueError("The period ends before it starts.")
    months = _periods(start, end)
    grouped = defaultdict(list)
    salaries = set()
    accounts = defaultdict(list)
    for r in rows:
        key = r.txn_date.isoformat()[:7]
        if r.category == "income:salary" and r.amount > 0:
            salaries.add(key)
        accounts[r.account].append(r)
        if not r.category.startswith("equity:"):
            grouped[key, r.account].append(r.amount)
    for month, name in source:
        if month in months and (not account or name == account):
            accounts.setdefault(name, [])

    detail = []
    previous = {}
    for month in months:
        missing, mismatch = [], []
        for name in sorted(accounts):
            statement = source.get((month, name))
            if not statement:
                missing.append(name)
                previous.pop(name, None)
                continue
            opening, closing, count = statement
            values = grouped[month, name]
            if (
                count != len(values)
                or opening + sum(values) != closing
                or previous.get(name, opening) != opening
            ):
                mismatch.append(name)
            previous[name] = closing
        detail.append(
            dict(
                month=month,
                missing=missing,
                mismatch=mismatch,
                salary=month in salaries,
                matched=bool(accounts) and not missing and not mismatch,
            )
        )

    observed = _periods(min(days), max(days)) if days else []
    return {
        "months": detail,
        "accounts": [
            dict(
                account=name,
                first=min((r.txn_date.isoformat() for r in group), default=None),
                last=max((r.txn_date.isoformat() for r in group), default=None),
                rows=len(group),
                uncategorized=sum(r.category.endswith(":uncategorized") for r in group),
            )
            for name, group in sorted(accounts.items())
        ],
        "matched": bool(detail) and all(m["matched"] for m in detail),
        "salary_complete": bool(observed)
        and all(month in salaries for month in observed),
    }


def _label(value):
    return re.sub(r"[^\w: .-]", " ", value)


def dashboard(report):
    check = report["coverage"]
    months = check["months"]
    matched = sum(m["matched"] for m in months)
    issues = [m["month"] for m in months if m["mismatch"]]
    pending = [m["month"] for m in months if m["missing"]]
    lines = ["## Statement coverage", ""]
    if not report["transactions"]:
        return "\n".join(
            lines + ["No transactions in this period. Check the ledger location."]
        )
    lines.append(
        f"**{matched} of {len(months)} months checked against matching statements.** "
        f"{report['transactions']:,} rows in the selected period ({months[0]['month']} to {months[-1]['month']})."
    )
    if issues:
        lines.append(f"Check balances and row counts for {', '.join(issues)}.")
    elif pending:
        cycle = next(
            (m["month"] for m in reversed(months) if m["missing"] and m["salary"]),
            pending[0],
        )
        lines.append(
            f"Start with {cycle}. Compare the bank and card statements. Unchecked months lack balance or count checks."
        )
    else:
        lines.append(
            "Check transfer pairs and unresolved categories before interpreting the totals."
        )
    lines.extend(
        [
            "",
            "| Account | First row | Last row | Rows | Unclassified |",
            "|---|---|---|---:|---:|",
        ]
    )
    for a in check["accounts"]:
        lines.append(
            f"| {_label(a['account'])} | {a['first'] or 'None'} | {a['last'] or 'None'} "
            f"| {a['rows']} | {a['uncategorized']} |"
        )
    lines.extend(
        [
            "",
            "### Monthly checks",
            "",
            "| Month | Rows | Salary row | Statements |",
            "|---|---:|---|---|",
        ]
    )
    values = {m["month"]: m for m in report["months"]}
    for m in reversed(months):
        v = values.get(m["month"], {})
        state = (
            "Mismatch" if m["mismatch"] else "Matched" if m["matched"] else "Unchecked"
        )
        lines.append(
            f"| {m['month']} | {v.get('transactions', 0)} | {'Yes' if m['salary'] else 'No'} | {state} |"
        )
    if report["decision_ready"]:
        lines.extend(
            [
                "",
                "### Recorded cash flow (EUR)",
                "",
                "| Month | Income | Fixed | Other spending | Net savings |",
                "|---|---:|---:|---:|---:|",
            ]
        )
        for v in reversed(report["months"]):
            lines.append(
                f"| {v['month']} | {v['income']} | {v['fixed']} | {v['discretionary']} | {v['net_savings']} |"
            )
    else:
        lines.extend(
            [
                "",
                "Savings and investment capacity are unavailable until coverage and classification checks pass.",
            ]
        )
    return "\n".join(lines)


def update_note(directory, body):
    path = note_path(directory)
    before = path.read_bytes()
    text = before.decode()
    if (
        text.count(START) != 1
        or text.count(END) != 1
        or text.index(START) > text.index(END)
    ):
        raise ValueError("Ledger.md needs one ordered pair of Sjel Finance markers.")
    new = text.split(START)[0] + START + "\n" + body + "\n" + END + text.split(END)[1]
    if new != text:
        replace_files({path: (before, new.encode())})
