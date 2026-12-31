"""Reconcile broker cash and positions locally. The web receives only aggregates in EUR cents."""

import csv
import hashlib
import json
from collections import Counter, defaultdict
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from statistics import median

import accounts_file
import scalable
from broker_statements import statement_summary
from finance_io import quantize_money
from holdings import read_holdings
from importers import SOURCE_DEFAULT_ACCOUNTS
from ledger_store import load_vault_ledger
from networth import snapshots
from overview import STALE_DAYS
from price_history import BAD_DATA, Movement, archive, daily_status, reconstruct

BUCKETS = {
    "income:investments:dividends": "dividends",
    "income:interest": "interest",
    "expenses:banking:fees": "fees",
    "expenses:tax": "taxes",
    "transfers:investment": "trades",
}
FIELDS = (
    "deposits",
    "withdrawals",
    "moved_in",
    "moved_out",
    *BUCKETS.values(),
    "other",
)


def cents(value):
    return int(quantize_money(Decimal(value)) * 100)


def totals(rows):
    result = dict.fromkeys(FIELDS, 0)
    for _, category, amount, kind in rows:
        if category == "transfers:bank" or category.startswith("assets:bank:"):
            # A reversed deposit reduces deposits. Its sign alone would imply a withdrawal.
            incoming = kind == "deposit" if kind else amount > 0
            result["deposits" if incoming else "withdrawals"] += (
                amount if incoming else -amount
            )
        elif category in (scalable.OVERNIGHT_ACCOUNT, scalable.BROKER_ACCOUNT):
            result["moved_in" if amount > 0 else "moved_out"] += abs(amount)
        else:
            result[BUCKETS.get(category, "other")] += amount
    return result


def activity(label, rows):
    groups = defaultdict(list)
    for row in rows:
        groups[row[0].isoformat()[:7]].append(row)
    return {
        "source": label,
        "months": [
            {"month": month, **totals(groups[month])} for month in sorted(groups)
        ],
    }


def identity(data):
    pair = data["account_id"], data["portfolio_id"]
    if not all(isinstance(part, str) and part.strip() for part in pair):
        raise ValueError("Missing broker identity.")
    return pair


def series_id(owner):
    return hashlib.sha256(json.dumps(owner).encode()).hexdigest()


def movements(pages, held, day, owner):
    """Match the posted unit history with every open and closed position."""
    units = Counter()
    history = {}
    transfers = defaultdict(list)
    swaps = Counter()
    for page in pages:
        if identity(page) != owner:
            raise ValueError("Another portfolio.")
        for item in page["items"]:
            if scalable.SNAPSHOT_STATUSES[item["status"]] != "posted":
                continue
            booked = scalable._booking_day(item["last_event_datetime"])
            if item["currency"] != "EUR" or booked > day:
                raise ValueError("Check booking dates and currency.")
            side = item.get("side") or item.get("non_trade_security_transaction_type")
            quantity = Decimal(str(item.get("quantity") or 0))
            isin = item.get("isin")
            history[item["id"]] = Movement(
                booked,
                item["type"],
                side,
                item.get("cash_transaction_type"),
                isin,
                quantity,
                cents(item["amount"]),
                item["is_cancellation"],
            )
            if item["type"] == "CASH_TRANSACTION":
                continue
            if (
                not isin
                or quantity <= 0
                or side
                not in {
                    "BUY",
                    "SELL",
                    "SWAP_IN",
                    "SWAP_OUT",
                    "TRANSFER_IN",
                    "TRANSFER_OUT",
                }
            ):
                raise ValueError("Unknown securities movement.")
            delta = history[item["id"]].change
            sign = 1 if delta > 0 else -1
            units[isin] += delta
            if side.startswith("TRANSFER_"):
                transfers[isin, quantity].append((booked, sign, item.get("custodian")))
            if side.startswith("SWAP_"):
                swaps[booked] += sign
    positions = {h.isin: h.shares for h in held}
    if len(positions) != len(held):
        raise ValueError("Use one row per security and account.")
    units.subtract(positions)
    if any(units.values()):
        raise ValueError("The transactions do not explain all held units.")
    # Equal opposite quantities at two custodians suggest a migration. Never use
    # the cash-looking amount on the delivery as a price or a cash movement.
    paired = 0
    for legs in transfers.values():
        if len(legs) != 2:
            continue
        out, incoming = sorted(legs)
        if (
            out[1] == -1
            and incoming[1] == 1
            and 0 <= (incoming[0] - out[0]).days <= 1
            and out[2]
            and incoming[2]
            and out[2] != incoming[2]
        ):
            paired += 1
    unmatched = sum(map(len, transfers.values())) - 2 * paired
    return history, paired, unmatched + sum(abs(n) for n in swaps.values())


def net_funding(flows):
    return (
        flows["deposits"]
        - flows["withdrawals"]
        + flows["moved_in"]
        - flows["moved_out"]
    )


def reading(day, folder, *, outdated_ok=False):
    broker = folder / "broker"
    cash = scalable.payload(
        (broker / "balance.json").read_text(encoding="utf-8"), "broker.cash-breakdown"
    )
    owner = identity(cash)
    file = folder / "holdings.json"
    data = scalable.payload(file.read_text(encoding="utf-8"), "broker.holdings")
    if identity(data) != owner:
        raise ValueError("Holdings and cash belong to different portfolios.")
    held = read_holdings([file], outdated_ok=outdated_ok)
    pages = []
    raw, skipped, _ = scalable.snapshot_rows(broker, inspect_page=pages.append)
    if scalable.review_transactions(pages)["crypto"]:
        raise ValueError("Crypto activity needs separate valuations.")
    if skipped.get("pending"):
        raise ValueError("Wait for pending transactions to settle.")
    history, pairs, unresolved = movements(pages, held, day, owner)
    rows = [
        (
            r["txn_date"],
            scalable.category(r["tx_type"]),
            cents(r["amount"]),
            r["tx_type"],
        )
        for r in raw
    ]
    balance = cents(cash["cash_balance"])
    if sum(r[2] for r in rows) != balance:
        raise ValueError("Broker cash does not reconcile.")
    securities = cents(sum((h.market_value for h in held), Decimal(0)))
    flows = totals(rows)
    net = net_funding(flows)
    point = {
        "day": day.isoformat(),
        "series": series_id(owner),
        "since": min((r[0] for r in rows), default=day).isoformat(),
        "cash": balance,
        "securities": securities,
        "gain": None if unresolved else securities + balance - net,
        "pairs": pairs,
        "unresolved": unresolved,
        **flows,
    }
    return owner, history, point, rows


def continuous(previous, owner, history):
    if not previous or previous[0] != owner:
        return False
    old = previous[1]
    if any(history.get(key) != row for key, row in old.items()):
        return False
    # A transfer may be unpriced. Resume after it with a new opening valuation.
    return not any(
        row.kind == "NON_TRADE_SECURITY_TRANSACTION" or row.day < previous[2]
        for key, row in history.items()
        if key not in old
    )


def broker_returns(accounts, ledger, today):
    config, sources = accounts_file.load(accounts)
    aliases = [
        entry["id"]
        for entry, source in zip(config["accounts"], sources)
        if source == "scalable"
    ]
    ledger_rows = load_vault_ledger(ledger)
    books, points = [], []
    rejected = []
    previous = None
    latest_rows = None
    # Net worth also uses the last export on each broker day.
    folders = dict(snapshots(ledger)) if aliases else {}
    for day, folder in sorted(folders.items()):
        if day > today:
            continue
        try:
            owner, history, point, rows = reading(day, folder)
        except BAD_DATA:
            rejected.append(day.isoformat())
            continue
        point["continuous"] = continuous(previous, owner, history)
        previous = owner, history, day
        points.append(point)
        latest_rows = rows
    last = points[-1] if points else None
    if latest_rows is not None:
        books.append(activity("Scalable broker", latest_rows))
    for source, label in (
        ("scalable", "Scalable ledger"),
        ("scalable-overnight", "Scalable overnight ledger"),
        ("trade-republic", "Trade Republic ledger"),
    ):
        after = last["day"] if source == "scalable" and last else None
        if after:
            label = "Scalable ledger after " + after
        rows = [
            r
            for r in ledger_rows
            if r.account == SOURCE_DEFAULT_ACCOUNTS[source]
            and r.txn_date <= today
            and (not after or r.txn_date.isoformat() > after)
        ]
        if not rows:
            continue
        if any(r.currency != "EUR" for r in rows):
            raise ValueError("Broker activity requires EUR.")
        books.append(
            activity(
                label, [(r.txn_date, r.category, cents(r.amount), None) for r in rows]
            )
        )
    ready = bool(
        last
        and last["day"] == max(folders).isoformat()
        and (today - date.fromisoformat(last["day"])).days <= STALE_DAYS
    )
    estimates = None
    portfolio = []
    reconciliation = None
    if previous and latest_rows is not None and last:
        folder = archive(ledger)
        _, chart = latest_portfolio(folder, last["series"], today)
        portfolio = [{"day": p["day"], "broker": p["broker"]} for p in chart]
        reconciliation = reconcile_funding(
            folder, chart, latest_rows, last, previous[1], today
        )
        # Reconstruct independently, including days with an earlier intraday snapshot.
        chart_days = {p["day"] for p in portfolio}
        excluded = {
            date.fromisoformat(p["day"])
            for p in points
            if p["series"] == last["series"] and p["day"] not in chart_days
        }
        estimates = reconstruct(ledger, previous[1], latest_rows, previous[2], excluded)
    return {
        "portfolio": portfolio,
        "reconciliation": reconciliation,
        "statements": statement_summary(ledger) if aliases else None,
        "estimates": estimates,
        "daily": daily_status(ledger) if aliases else None,
        "account": aliases[0] if aliases else None,
        "ready": ready,
        "rejected_days": rejected,
        "points": points,
        "books": books,
    }


def portfolio_values(text, series):
    """Decode only the daily valuations for the same broker login and portfolio."""
    raw = json.loads(text, parse_float=Decimal)
    try:
        envelope = raw["data"]
        chart = envelope["result"]
        if (
            raw["ok"] is not True
            or raw["command"] != "broker.chart"
            or chart["target"] != "portfolio"
            or chart["timeframe"] != "max"
            or chart["point_count"] != len(chart["data_points"])
            or not chart["data_points"]
            or series_id(identity(envelope)) != series
        ):
            raise ValueError("Check broker portfolio and chart coverage.")
        rows = []
        for point in chart["data_points"]:
            stamp = datetime.fromisoformat(point["timestamp_utc"])
            day = stamp.astimezone(scalable.BERLIN).date().isoformat()
            if stamp.tzinfo is None or rows and rows[-1]["day"] >= day:
                raise ValueError("Expected distinct increasing dates.")
            if isinstance(point["valuation"], bool):
                raise ValueError("Invalid portfolio valuation.")
            value = cents(point["valuation"])
            row = {"day": day, "broker": value}
            absolute = point.get("absolute_return")
            if absolute is not None and not isinstance(absolute, bool):
                try:
                    row["implied"] = value - cents(absolute)
                except BAD_DATA:
                    pass
            rows.append(row)
    except BAD_DATA as exc:
        raise ValueError(
            "Use the matching Scalable portfolio chart with timeframe max."
        ) from exc
    return rows


def latest_portfolio(folder, series, today):
    paths = sorted(
        (folder / "Portfolio").glob("????-??-??T??????/max.json"), reverse=True
    )
    for path in paths:
        try:
            captured = datetime.strptime(path.parent.name, "%Y-%m-%dT%H%M%S").date()
            if captured > today:
                continue
            values = portfolio_values(path.read_text(encoding="utf-8"), series)
            if values[-1]["day"] <= captured.isoformat():
                return captured, values
        except BAD_DATA:
            continue
    return None, []


def reviewed_changes(folder, series, today):
    """Only accept a review beside a matching full portfolio export."""
    for path in sorted(
        (folder / "Portfolio").glob("????-??-??T??????/Funding with statements.csv"),
        reverse=True,
    ):
        try:
            captured = datetime.strptime(path.parent.name, "%Y-%m-%dT%H%M%S").date()
            if captured > today:
                continue
            chart = portfolio_values(path.with_name("max.json").read_text(), series)
            days = {p["day"] for p in chart if "implied" in p}
            evidence = {}
            with path.open(encoding="utf-8-sig", newline="") as stream:
                for row in csv.DictReader(stream):
                    day = row["day"]
                    change = cents(row["change_in_funding_gap_eur"])
                    taxes = cents(row["distribution_tax_eur"]) + cents(
                        row["sale_tax_eur"]
                    )
                    refunds = cents(row["refunds_eur"])
                    interest = cents(row["reconstructed_interest_deduction_eur"])
                    remaining = cents(row["unexplained_after_estimates_eur"])
                    if (
                        day not in days
                        or day in evidence
                        or change != taxes - refunds + interest + remaining
                    ):
                        raise ValueError("Check the funding review.")
                    evidence[day] = (change, taxes, refunds, interest)
            return captured.isoformat(), evidence
        except (*BAD_DATA, csv.Error):
            continue
    return None, {}


def reconcile_funding(folder, chart, rows, last, history, today):
    """Compare cumulative posted flows with the broker's implied funding. Never post an adjustment."""
    readings = [p for p in chart if p["day"] <= last["day"]]
    if not readings or any("implied" not in p for p in readings):
        return None
    reviewed, evidence = reviewed_changes(folder, last["series"], today)
    transfers = {
        m.day.isoformat()
        for m in history.values()
        if m.side == "TRANSFER_OUT" and not m.cancelled
    }
    flows = Counter()
    for row in rows:
        flows[row[0].isoformat()] += net_funding(totals([row]))
    pending = sorted(flows.items(), reverse=True)
    posted = gap = 0
    changes = []
    for point in readings:
        day = point["day"]
        while pending and pending[-1][0] <= day:
            posted += pending.pop()[1]
        previous = gap
        gap = posted - point["implied"]
        change = gap - previous
        if not change:
            continue
        known, taxes, refunds, interest = evidence.get(day, (None, 0, 0, 0))
        if known != change:
            taxes = refunds = interest = 0
        changes.append(
            {
                "day": day,
                "change": change,
                "gap": gap,
                "taxes": taxes,
                "refunds": refunds,
                "interest": interest,
                "reviewed": known == change,
                "transfer": day in transfers,
                "remaining": change - taxes + refunds - interest,
            }
        )
    return {
        "through": readings[-1]["day"],
        "reviewed": reviewed,
        "posted": posted,
        "implied": readings[-1]["implied"],
        "changes": changes,
    }


def compare_history(report, path):
    """Compare only independently reconstructed dates with the broker's longest series."""
    if not report["points"]:
        raise ValueError("No reconciled snapshot for comparison.")
    rows = portfolio_values(
        Path(path).expanduser().read_text(encoding="utf-8"),
        report["points"][-1]["series"],
    )
    estimates = {p["day"]: p for p in report["estimates"]["values"]}
    for row in rows:
        row.pop("implied", None)
        point = estimates.get(row["day"])
        estimate = point["securities"] + point["cash"] if point else None
        row["estimate"] = estimate
        row["difference"] = None if estimate is None else estimate - row["broker"]
        for field in ("possible_basis", "verified_adjustments"):
            if point and field in point:
                row[field] = point[field]
    differences = [abs(p["difference"]) for p in rows if p["difference"] is not None]
    return {
        "days": rows,
        "matched": len(differences),
        "median_absolute_cents": median(differences) if differences else None,
    }


def cmd_broker_returns(args):
    ledger, accounts = accounts_file.paths(args)
    report = broker_returns(accounts, ledger, date.today())
    if args.compare:
        comparison = compare_history(report, args.compare)
        if args.json:
            print(json.dumps(comparison))
        else:
            print(
                f"Matched {comparison['matched']} of {len(comparison['days'])} broker dates."
            )
            if comparison["matched"]:
                print(
                    f"Median absolute difference: {comparison['median_absolute_cents'] / 100:.2f} EUR"
                )
        return 0
    if args.json:
        print(json.dumps(report))
        return 0
    for book in report["books"]:
        print(book["source"])
        for row in book["months"]:
            print(
                f"{row['month']} | deposits {row['deposits'] / 100:.2f} EUR"
                f" | withdrawals {row['withdrawals'] / 100:.2f} EUR"
            )
    for point in report["points"]:
        gain = point["gain"]
        value = "unavailable" if gain is None else f"{gain / 100:.2f} EUR"
        if point["pairs"]:
            print(f"Assumed internal securities transfers: {point['pairs']}")
        print(f"{point['day']} | estimated gain since {point['since']}: {value}")
    if estimates := report["estimates"]:
        print(f"Reconstructed dates: {len(estimates['values'])}")
        print(
            f"Price coverage: {estimates['priced']}/{estimates['instruments']} securities"
        )
        print(f"Months without valuations: {len(estimates['missing_months'])}")
    print(f"Skipped snapshots: {len(report['rejected_days'])}")
    return 0
