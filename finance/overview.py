"""One read-only answer to "where do I stand": freshness, cash flow, categories, upcoming charges."""

import calendar
import json
import os
import sys
from collections import defaultdict
from datetime import date, timedelta
from decimal import Decimal

import accounts_file
from cash_checks import recurring_charges
from coverage_report import coverage
from finance_io import parse_date_str, quantize_money
from ledger_store import load_vault_ledger
from summary import summarize_vault_ledger

STALE_DAYS = 35
UPCOMING_DAYS = 30
ZERO = Decimal("0")


def _month_end(day):
    return date(day.year, day.month, calendar.monthrange(day.year, day.month)[1])


def _months_back(day, months):
    """First day of the month `months` before the month of `day`."""
    index = day.year * 12 + day.month - 1 - months
    return date(index // 12, index % 12 + 1, 1)


def windows(as_of, months):
    """The last `months` complete calendar months up to `as_of`, and the window before it."""
    if months < 1:
        raise ValueError("--months must be at least 1.")
    end = (
        as_of
        if as_of == _month_end(as_of)
        else as_of.replace(day=1) - timedelta(days=1)
    )
    start = _months_back(end, months - 1)
    prev_end = start - timedelta(days=1)
    return (start, end), (_months_back(prev_end, months - 1), prev_end)


def _money(value):
    return f"{quantize_money(value):.2f}"


def _pct(part, whole):
    return f"{quantize_money(part / whole * 100):.1f}" if whole else None


def top_level(category):
    parts = category.split(":")
    return parts[1] if parts[0] == "expenses" and len(parts) > 1 else parts[0]


def _by_top_level(report):
    totals = defaultdict(Decimal)
    for entry in report["categories"]:
        totals[top_level(entry["category"])] += Decimal(entry["total"])
    return totals


def _freshness(rows, as_of, closed):
    accounts = coverage(rows)["accounts"] if rows else []
    result = []
    for entry in accounts:
        if entry["account"] in closed:
            continue
        last = date.fromisoformat(entry["last"])
        days = (as_of - last).days
        result.append(
            {
                "account": entry["account"],
                "first": entry["first"],
                "last": entry["last"],
                "days_since": days,
                "rows": entry["rows"],
                "uncategorized": entry["uncategorized"],
                "stale": days > STALE_DAYS,
            }
        )
    return sorted(result, key=lambda a: (-a["days_since"], a["account"]))


def build_overview(rows, *, as_of, months=6, statements=None, closed=frozenset()):
    """`closed` accounts count in the cash flow, but nobody expects new rows from them."""
    rows = [r for r in rows if r.txn_date <= as_of]
    (start, end), (prev_start, prev_end) = windows(as_of, months)
    current = summarize_vault_ledger(
        rows, date_from=start, date_to=end, statements=statements
    )
    previous = summarize_vault_ledger(rows, date_from=prev_start, date_to=prev_end)

    freshness = _freshness(rows, as_of, closed)

    observed = {m["month"]: m for m in current["months"]}
    checks = {m["month"]: m for m in current["coverage"]["months"]}
    month_rows = []
    for index in range(months):
        key = _months_back(end, months - 1 - index).isoformat()[:7]
        m, check = observed.get(key), checks.get(key, {})
        income = Decimal(m["income"]) if m else ZERO
        spending = Decimal(m["living"]) if m else ZERO
        month_rows.append(
            {
                "month": key,
                "rows": m["transactions"] if m else 0,
                "income": _money(income),
                "spending": _money(spending),
                "net": _money(income - spending),
                "savings_rate_pct": m["savings_rate_pct"] if m else None,
                "salary": bool(check.get("salary")),
                "statement_checked": bool(check.get("matched")),
            }
        )
    totals = current["totals"]
    income, spending = Decimal(totals["income"]), Decimal(totals["living"])
    last = month_rows[-1]
    # With one month the window before it is exactly the previous month.
    last_prior = Decimal(
        month_rows[-2]["spending"] if months > 1 else previous["totals"]["living"]
    )

    now, before = _by_top_level(current), _by_top_level(previous)
    spend_total = sum(now.values(), ZERO)
    categories = []
    for name, total in sorted(now.items(), key=lambda kv: (-kv[1], kv[0])):
        prior = before.get(name, ZERO)
        categories.append(
            {
                "category": name,
                "total": _money(total),
                "monthly_avg": _money(total / months),
                "share_pct": _pct(total, spend_total),
                "previous_total": _money(prior),
                "change_pct": _pct(total - prior, prior) if prior > 0 else None,
            }
        )

    upcoming_until = as_of + timedelta(days=UPCOMING_DAYS)
    stale_accounts = {a["account"]: a for a in freshness if a["stale"]}
    upcoming = [
        c
        for c in recurring_charges(rows, as_of)
        if c["next_date"] <= upcoming_until.isoformat()
        and c["account"] not in stale_accounts
        and c["account"] not in closed
    ]
    stale_series = sum(
        len(
            recurring_charges(
                [r for r in rows if r.account == name], date.fromisoformat(a["last"])
            )
        )
        for name, a in stale_accounts.items()
    )

    report = {
        "as_of": as_of.isoformat(),
        "window": {"from": start.isoformat(), "to": end.isoformat(), "months": months},
        "previous_window": {"from": prev_start.isoformat(), "to": prev_end.isoformat()},
        "basis": current["basis"],
        "freshness": freshness,
        "cash_flow": {
            "months": month_rows,
            "months_without_rows": sum(not m["rows"] for m in month_rows),
            "months_statement_checked": sum(m["statement_checked"] for m in month_rows),
            "totals": {
                "income": _money(income),
                "spending": _money(spending),
                "net": _money(income - spending),
                "savings_rate_pct": totals["savings_rate_pct"],
                "savings_rate_verified": current["decision_ready"]
                and totals["savings_rate_pct"] is not None,
            },
        },
        "last_month": {
            "month": last["month"],
            "spending": last["spending"],
            "previous_spending": _money(last_prior),
            "change_pct": _pct(Decimal(last["spending"]) - last_prior, last_prior)
            if last_prior > 0
            else None,
            "statement_checked": last["statement_checked"],
        },
        "categories": categories,
        "uncategorized": current["uncategorized"],
        "unmatched_transfers": len(current["unmatched_transfer_ids"]),
        "upcoming": upcoming,
        "stale_recurring_series": stale_series,
    }
    report["next_actions"] = next_actions(report)
    return report


def _action(kind, title, command, note="", **extra):
    """`title` is the short line, `command` runs as is, `text` joins both for the terminal."""
    text = f"{title}: {command}" + (f" {note}" if note else "")
    return {"kind": kind, **extra, "title": title, "command": command, "text": text}


def next_actions(report):
    actions = []
    window = report["window"]
    for a in report["freshness"]:
        if not a["stale"]:
            continue
        begin = date.fromisoformat(a["last"]) + timedelta(days=1)
        stop = max(date.fromisoformat(window["to"]), begin)
        actions.append(
            _action(
                "import",
                f"Import {a['account']} from {begin} to {stop}",
                f"./finance/finance ledger-import <export.csv> "
                f"--account {a['account']} --period-start {begin} --period-end {stop}",
                account=a["account"],
            )
        )
    uncat = report["uncategorized"]
    if uncat["count"]:
        actions.append(
            _action(
                "categorize",
                f"Categorize {uncat['count']} rows ({uncat['total']} EUR)",
                "./finance/finance recategorize --rules rules.toml",
            )
        )
    if report["unmatched_transfers"]:
        actions.append(
            _action(
                "transfers",
                f"Pair {report['unmatched_transfers']} transfer legs",
                f"./finance/finance summary --from {window['from']} --to {window['to']} --json",
                "(unmatched_transfer_ids)",
            )
        )
    flow = report["cash_flow"]
    unchecked = report["window"]["months"] - flow["months_statement_checked"]
    if unchecked:
        actions.append(
            _action(
                "statements",
                f"Check {unchecked} months against statements",
                "./finance/finance overview --statements statements.csv",
            )
        )
    return actions


# ---------------------------------------------------------------------------
# Text rendering
# ---------------------------------------------------------------------------

STYLES = {
    "bold": "1",
    "dim": "2",
    "red": "31",
    "green": "32",
    "yellow": "33",
    "cyan": "36",
}


class Paint:
    def __init__(self, enabled):
        self.enabled = enabled

    def __call__(self, text, *styles):
        if not self.enabled or not styles:
            return text
        return "\033[" + ";".join(STYLES[s] for s in styles) + "m" + text + "\033[0m"


def use_color(stream=sys.stdout):
    return stream.isatty() and "NO_COLOR" not in os.environ


def table(header, rows, paint, align=None, styles=None):
    """Pad plain cells first, then colour them, so ANSI codes never shift columns."""
    align = align or "l" + "r" * (len(header) - 1)
    widths = [max(len(str(c)) for c in col) for col in zip(header, *rows)]

    def line(cells, row_styles):
        out = []
        for i, (cell, width) in enumerate(zip(cells, widths)):
            text = str(cell).ljust(width) if align[i] == "l" else str(cell).rjust(width)
            out.append(
                paint(text, *(row_styles[i] if row_styles and row_styles[i] else ()))
            )
        return "  " + "  ".join(out).rstrip()

    lines = [line(header, [("bold",)] * len(header))]
    for index, row in enumerate(rows):
        lines.append(line(row, styles[index] if styles else None))
    return lines


def _change(entry):
    if entry["change_pct"] is None:
        return ("new", "yellow") if Decimal(entry["total"]) > 0 else ("–", None)
    value = Decimal(entry["change_pct"])
    if value == 0:
        return ("= 0.0%", None)
    arrow = "▲" if value > 0 else "▼"
    return (f"{arrow} {abs(value):.1f}%", "red" if value > 0 else "green")


def render(report, paint):
    out = []
    window = report["window"]

    def heading(text):
        out.extend(["", paint(text, "bold", "cyan")])

    out.append(
        paint(f"Finance overview as of {report['as_of']}", "bold")
        + paint(
            f"  · window {window['from']} to {window['to']} ({window['months']} months)",
            "dim",
        )
    )
    if report["basis"] != "statement_checked":
        out.append(
            paint(
                "Observed rows only. Figures below are incomplete until statements, "
                "transfers and categories check out.",
                "yellow",
            )
        )

    heading("1. Data freshness")
    rows, styles = [], []
    for a in report["freshness"]:
        state = f"STALE {a['days_since'] // 30} mo" if a["stale"] else "ok"
        rows.append([a["account"], a["last"], f"{a['days_since']} d", a["rows"], state])
        styles.append(
            [
                None,
                None,
                ("red",) if a["stale"] else None,
                None,
                ("red", "bold") if a["stale"] else ("green",),
            ]
        )
    out.extend(
        table(
            ["Account", "Last row", "Age", "Rows", "State"],
            rows,
            paint,
            "lrrrl",
            styles,
        )
    )
    stale = sum(a["stale"] for a in report["freshness"])
    if stale:
        out.append(
            paint(
                f"  {stale} of {len(report['freshness'])} accounts have no rows in the last "
                f"{STALE_DAYS} days. Everything below undercounts them.",
                "red",
            )
        )

    heading("2. Monthly cash flow (EUR, excl. transfers, card repayments, investments)")
    flow = report["cash_flow"]
    rows, styles = [], []
    for m in flow["months"]:
        rate = (
            f"{m['savings_rate_pct']}%" if m["savings_rate_pct"] is not None else "n/a"
        )
        if m["savings_rate_pct"] is not None and not m["statement_checked"]:
            rate += "?"
        if not m["rows"]:
            state = "no rows"
        elif m["statement_checked"]:
            state = "checked" if m["salary"] else "checked, no salary"
        else:
            state = "unchecked" if m["salary"] else "unchecked, no salary"
        net_style = ("red",) if Decimal(m["net"]) < 0 else None
        rows.append(
            [m["month"], m["rows"], m["income"], m["spending"], m["net"], rate, state]
        )
        styles.append(
            [
                None,
                None,
                None,
                None,
                net_style,
                ("yellow",) if rate.endswith("?") else None,
                ("green",)
                if state == "checked"
                else ("red",)
                if state == "no rows"
                else ("yellow",),
            ]
        )
    t = flow["totals"]
    rows.append(
        [
            "Total",
            sum(m["rows"] for m in flow["months"]),
            t["income"],
            t["spending"],
            t["net"],
            "",
            "",
        ]
    )
    styles.append([("bold",)] * 7)
    out.extend(
        table(
            ["Month", "Rows", "Income", "Spending", "Net", "Savings", "Data"],
            rows,
            paint,
            "lrrrrrl",
            styles,
        )
    )
    if t["savings_rate_pct"] is None:
        out.append(
            paint(
                "  Savings rate: n/a. Salary rows are missing in at least one observed month.",
                "yellow",
            )
        )
    elif t["savings_rate_verified"]:
        out.append(f"  Savings rate: {t['savings_rate_pct']}% (statement-checked)")
    else:
        out.append(
            paint(
                f"  Savings rate: {t['savings_rate_pct']}% unverified. Observed rows only.",
                "yellow",
            )
        )
    if flow["months_without_rows"]:
        out.append(
            paint(
                f"  {flow['months_without_rows']} of {window['months']} months have no rows.",
                "red",
            )
        )
    out.append(paint("  ? = month not checked against statements.", "dim"))

    heading(
        f"3. Spending by category (vs {report['previous_window']['from']} to {report['previous_window']['to']})"
    )
    rows, styles = [], []
    for c in report["categories"]:
        change, colour = _change(c)
        share = f"{c['share_pct']}%" if c["share_pct"] is not None else ""
        rows.append([c["category"], c["monthly_avg"], c["total"], share, change])
        styles.append(
            [
                ("yellow",) if c["category"] == "uncategorized" else None,
                None,
                None,
                None,
                (colour,) if colour else None,
            ]
        )
    out.extend(
        table(
            ["Category", "Avg/mo", "Total", "Share", "Change"],
            rows,
            paint,
            "lrrrr",
            styles,
        )
        if rows
        else ["  No spending rows in this window."]
    )
    uncat = report["uncategorized"]
    if uncat["count"]:
        out.append(
            paint(
                f"  To do: {uncat['count']} uncategorized rows, {uncat['total']} EUR.",
                "yellow",
            )
        )

    heading(f"4. Upcoming recurring charges (next {UPCOMING_DAYS} days)")
    if report["upcoming"]:
        rows = [
            [c["next_date"], c["last_eur"], c["description"], c["account"]]
            for c in report["upcoming"]
        ]
        out.extend(table(["Due", "EUR", "Description", "Account"], rows, paint, "lrll"))
        out.append(
            paint(
                "  Candidates from repeated charges, not confirmed obligations.", "dim"
            )
        )
    else:
        out.append("  None found on current accounts.")
    if report["stale_recurring_series"]:
        out.append(
            paint(
                f"  {report['stale_recurring_series']} recurring series sit on stale accounts. "
                "Import them to project the next dates.",
                "yellow",
            )
        )

    heading("5. Next actions")
    if report["next_actions"]:
        for index, action in enumerate(report["next_actions"], 1):
            out.append(f"  {index}. {action['text']}")
    else:
        out.append(paint("  None. Data is fresh, categorized and paired.", "green"))
    return "\n".join(out)


def cmd_overview(args):
    ledger_dir, accounts = accounts_file.paths(args)
    rows = load_vault_ledger(ledger_dir)
    as_of = parse_date_str(args.date_to) if args.date_to else date.today()
    if not rows:
        if args.json:
            print(json.dumps({"as_of": as_of.isoformat(), "freshness": []}, indent=2))
        else:
            print(f"No transactions found in {ledger_dir}.")
        return 0
    report = build_overview(
        rows,
        as_of=as_of,
        months=args.months,
        statements=args.statements,
        closed=accounts_file.closed_ledger_accounts(accounts),
    )
    if args.json:
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color())))
    return 0
