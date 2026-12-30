"""Read local Scalable exports.

Two sources give cash movements for the ledger: the broker CSV export and a `scalable-fetch` snapshot.
They use different IDs for trades, so one account must keep to one source.
"""

import csv
import json
import re
from collections import Counter
from datetime import date, datetime
from decimal import Decimal
from pathlib import Path
from zoneinfo import ZoneInfo

from finance_io import quantize_money

BROKER_ACCOUNT = "assets:broker:scalable:cash"
OVERNIGHT_ACCOUNT = "assets:broker:scalable:overnight"
CSV_HEADER = (
    "date",
    "time",
    "status",
    "reference",
    "description",
    "assettype",
    "type",
    "isin",
    "shares",
    "price",
    "amount",
    "fee",
    "tax",
    "currency",
)
POSTED_STATUSES = {"executed", "ausgeführt"}
SKIPPED_STATUSES = {
    "cancelled": "cancelled",
    "canceled": "cancelled",
    "rejected": "cancelled",
    "expired": "cancelled",
    "storniert": "cancelled",
    "abgelehnt": "cancelled",
    "abgelaufen": "cancelled",
    "open": "pending",
    "pending": "pending",
    "offen": "pending",
    "ausstehend": "pending",
}
# Category and required sign of the cash movement per CSV type (0 allows both signs).
# An executed row with cash and a type not listed here stops the import.
CASH_TYPES = {
    "deposit": ("transfers:bank", 1),
    "withdrawal": ("transfers:bank", -1),
    "buy": ("transfers:investment", -1),
    "savings plan": ("transfers:investment", -1),
    "sell": ("transfers:investment", 1),
    "distribution": ("income:investments:dividends", 0),
    "interest": ("income:interest", 0),
    "fee": ("expenses:banking:fees", 0),
    "taxes": ("expenses:tax", 0),
    # Snapshot only: money moved between the two Scalable accounts names the other account.
    "to or from overnight": (OVERNIGHT_ACCOUNT, 0),
    "to or from broker": (BROKER_ACCOUNT, 0),
}
TRANSFER_TYPES = {
    kind for kind, (category, _) in CASH_TYPES.items() if category == "transfers:bank"
}
SNAPSHOT_STATUSES = {
    "SETTLED": "posted",
    "FILLED": "posted",
    "CANCELLED": "cancelled",
    "REJECTED": "cancelled",
    "EXPIRED": "cancelled",
    "CREATED": "pending",
    "REQUESTED": "pending",
    "PENDING": "pending",
    "CONFIRMED": "pending",
    "CANCEL_REQUESTED": "pending",
}
SNAPSHOT_CASH_TYPES = {
    "DEPOSIT": "deposit",
    "WITHDRAWAL": "withdrawal",
    "DISTRIBUTION": "distribution",
    "INTEREST": "interest",
    "FEE": "fee",
    "TAX": "taxes",
    "TAX_RETURN": "taxes",
}
# Command, ledger account and type of an internal transfer per snapshot folder.
SNAPSHOT_ACCOUNTS = {
    "broker": ("broker.transactions", BROKER_ACCOUNT, "to or from overnight"),
    "overnight": ("overnight.transactions", OVERNIGHT_ACCOUNT, "to or from broker"),
}
BERLIN = ZoneInfo("Europe/Berlin")
GERMAN_NUMBER = re.compile(r"-?(?:\d{1,3}(?:\.\d{3})+|\d+)(?:,\d+)?")


def _number(raw, label, row):
    if not raw:
        return Decimal(0)
    if not GERMAN_NUMBER.fullmatch(raw):
        raise ValueError(f"Check the {label} at Scalable row {row}.")
    return Decimal(raw.replace(".", "").replace(",", "."))


def is_csv(text):
    first = text.lstrip("\ufeff\r\n").split("\n", 1)[0].strip().lower()
    return first.split(";") == list(CSV_HEADER)


def cash_rows(text):
    """Return executed cash movements as BankRow fields and the count of each skipped kind."""
    lines = text.lstrip("\ufeff\r\n").splitlines()
    if not is_csv(text):
        raise ValueError(
            "Expected the Scalable broker CSV header: " + ";".join(CSV_HEADER)
        )
    rows, skipped, references = [], Counter(), set()
    for number, cells in enumerate(csv.reader(lines[1:], delimiter=";"), 2):
        if not any(cell.strip() for cell in cells):
            continue
        if len(cells) != len(CSV_HEADER):
            raise ValueError(f"Incomplete Scalable row {number}.")
        field = dict(zip(CSV_HEADER, (cell.strip() for cell in cells)))
        reference = field["reference"]
        if not reference or reference in references:
            raise ValueError(f"Missing or repeated reference at Scalable row {number}.")
        references.add(reference)
        status = field["status"].casefold()
        if status in SKIPPED_STATUSES:
            skipped[SKIPPED_STATUSES[status]] += 1
            continue
        if status not in POSTED_STATUSES:
            raise ValueError(
                f"Unknown status {field['status']!r} at Scalable row {number}."
            )
        if not field["amount"] or not field["currency"] or not field["date"]:
            raise ValueError(f"Incomplete Scalable row {number}.")
        cash = quantize_money(
            sum(
                (
                    _number(field[name], name, number)
                    for name in ("amount", "fee", "tax")
                ),
                Decimal(0),
            )
        )
        if not cash:
            skipped["no_cash"] += 1
            continue
        kind = field["type"].casefold()
        if kind not in CASH_TYPES:
            raise ValueError(
                f"Review the cash row of type {field['type']!r} at Scalable row {number}."
            )
        if cash * CASH_TYPES[kind][1] < 0:
            raise ValueError(
                f"Unexpected sign for {field['type']} at Scalable row {number}."
            )
        parts = (field["description"], field["isin"], field["type"])
        rows.append(
            {
                "row_number": number,
                "txn_date": date.fromisoformat(field["date"]),
                "payee": field["description"] or field["type"],
                "description": " · ".join(dict.fromkeys(p for p in parts if p)),
                "amount": cash,
                "currency": field["currency"].upper(),
                "external_id": reference,
                "tx_type": kind,
            }
        )
    return rows, dict(skipped)


def _booking_day(stamp):
    """Cash rows carry a plain day at midnight. Trades carry the execution time in UTC."""
    if stamp[10:].startswith("T00:00:00"):
        return date.fromisoformat(stamp[:10])
    return datetime.fromisoformat(stamp).astimezone(BERLIN).date()


def _snapshot_kind(item, internal):
    if item["type"] == "NON_TRADE_SECURITY_TRANSACTION":
        return None  # swaps and depot transfers move units, not cash
    if item["type"] == "SECURITY_TRANSACTION":
        if (
            item["side"] == "BUY"
            and item["security_transaction_type"] == "SAVINGS_PLAN"
        ):
            return "savings plan"
        return {"BUY": "buy", "SELL": "sell"}[item["side"]]
    if item["type"] != "CASH_TRANSACTION":
        raise KeyError(item["type"])
    kind = item["cash_transaction_type"]
    if kind in ("CASH_TRANSFER_IN", "CASH_TRANSFER_OUT"):
        return internal
    return SNAPSHOT_CASH_TYPES[kind]


def snapshot_rows(folder, *, inspect_page=None):
    """Return cash rows, skip counts and the ledger account of one snapshot account folder.

    `amount` is signed and net of fees and taxes. sc returns fractions of a cent, and the
    account books whole cents: a history from 2022 matched the balance only when each row
    was rounded half-up (checked 2026-12-22).
    """
    folder = Path(folder)
    if folder.name not in SNAPSHOT_ACCOUNTS:
        raise ValueError("Choose the broker or overnight folder inside the snapshot.")
    command, account, internal = SNAPSHOT_ACCOUNTS[folder.name]
    paths = sorted(folder.glob("transactions-*.json"))
    if not paths:
        raise ValueError(f"No transaction pages in {folder.name}.")
    rows, skipped, ids = [], Counter(), set()
    for number, path in enumerate(paths, 1):
        page = payload(path.read_text(encoding="utf-8"), command)
        if inspect_page is not None:
            inspect_page(page)
        items = page["items"]
        if len(items) != page["count"] or bool(page["cursor"]) != (number < len(paths)):
            raise ValueError(f"Incomplete transaction page {path.name}. Fetch again.")
        for item in items:
            where = f"transaction {len(ids) + 1} in {path.name}"
            if not item["id"] or item["id"] in ids:
                raise ValueError(f"Missing or repeated ID at {where}.")
            ids.add(item["id"])
            status = SNAPSHOT_STATUSES.get(item["status"])
            if status is None:
                raise ValueError(f"Unknown status {item['status']!r} at {where}.")
            if status != "posted":
                skipped[status] += 1
                continue
            try:
                kind = _snapshot_kind(item, internal)
            except KeyError as exc:
                raise ValueError(f"Unknown type {exc} at {where}.") from None
            cash = quantize_money(Decimal(item["amount"]))
            if kind is None or not cash:
                skipped["no_cash"] += 1
                continue
            sign = CASH_TYPES[kind][1] * (-1 if item["is_cancellation"] else 1)
            if cash * sign < 0:
                raise ValueError(f"Unexpected sign for {kind} at {where}.")
            title = item["description"] or kind.capitalize()
            parts = (title, item.get("isin") or item.get("related_isin"), kind)
            rows.append(
                {
                    "row_number": len(ids),
                    "txn_date": _booking_day(item["last_event_datetime"]),
                    "payee": title,
                    "description": " · ".join(dict.fromkeys(p for p in parts if p)),
                    "amount": cash,
                    "currency": item["currency"].upper(),
                    "external_id": item["id"],
                    "tx_type": kind,
                }
            )
    return rows, dict(skipped), account


def category(tx_type):
    return CASH_TYPES[tx_type][0]


def payload(text, command):
    data = json.loads(text, parse_float=Decimal)
    if isinstance(data, dict) and ("ok" in data or "command" in data):
        if (
            data.get("ok") is not True
            or data.get("command") != command
            or not isinstance(data.get("data"), dict)
        ):
            raise ValueError(f"Expected a successful {command} JSON export.")
        # sc 1.4.0 wraps broker results once more, beside the account resolution.
        inner = data["data"].get("result")
        return inner if isinstance(inner, dict) else data["data"]
    return data


def review_pages(paths):
    return review_transactions(
        [
            payload(
                Path(path).expanduser().read_text(encoding="utf-8-sig"),
                "broker.transactions",
            )
            for path in paths
        ]
    )


def review_transactions(pages):
    accounts = set()
    ids = set()
    statuses = Counter()
    descriptions = Counter()
    streams = ("broker", "crypto")
    totals = {name: [] for name in streams}
    counts = Counter()
    cursors = {name: set() for name in streams}
    for number, page in enumerate(pages, 1):
        if not isinstance(page, dict):
            raise ValueError("Expected a transaction page.")
        account = (page.get("account_id"), page.get("portfolio_id"))
        if not all(isinstance(key, str) and key.strip() for key in account):
            raise ValueError("Missing account or portfolio ID.")
        accounts.add(account)
        if len(accounts) != 1:
            raise ValueError("Use pages from the same broker portfolio.")
        for name, stream in zip(streams, (page, page.get("crypto"))):
            if not isinstance(stream, dict) or not isinstance(
                stream.get("items"), list
            ):
                raise ValueError(f"Missing {name} collection at page {number}.")
            items = stream["items"]
            if type(stream.get("count")) is not int or len(items) != stream["count"]:
                raise ValueError(f"Check the {name} count on page {number}.")
            total = stream.get("total")
            if total is not None:
                if type(total) is not int or total < 0:
                    raise ValueError(f"Inconsistent {name} total.")
                totals[name].append((total, len(items)))
            cursor = stream.get("cursor")
            if "cursor" not in stream or (
                cursor is not None and (not isinstance(cursor, str) or not cursor)
            ):
                raise ValueError("Missing or invalid pagination information.")
            if cursor is not None and (cursor in cursors[name] or number == len(pages)):
                raise ValueError(
                    f"Repeated or unfinished {name} cursor. Check export order."
                )
            if None in cursors[name] and (items or cursor is not None):
                raise ValueError(f"Unexpected activity after the final {name} page.")
            cursors[name].add(cursor)
            for item in items:
                if (
                    not isinstance(item, dict)
                    or not isinstance(item.get("id"), str)
                    or not item["id"].strip()
                ):
                    raise ValueError("Missing transaction ID.")
                key = (name, item["id"])
                if key in ids:
                    raise ValueError(
                        "Repeated transaction ID. Check overlapping pages."
                    )
                ids.add(key)
                counts[name] += 1
                statuses[str(item.get("status") or "unknown")] += 1
                descriptions[str(item.get("summary_type") or "unknown")] += 1
    # sc 1.4.0 reports the page size as total. Such a total proves nothing about the history.
    checked = {
        name: {total for total, _ in found}
        for name, found in totals.items()
        if found and (len(found) == 1 or any(total != size for total, size in found))
    }
    if any(len(found) != 1 for found in checked.values()):
        raise ValueError("Inconsistent transaction total.")
    if not ids or any(found != {counts[name]} for name, found in checked.items()):
        raise ValueError("No activity or a missing page. Check transaction totals.")
    return {
        "pages": len(pages),
        "broker": counts["broker"],
        "crypto": counts["crypto"],
        "statuses": dict(statuses),
        "summary_types": dict(descriptions),
        "totals_checked": {name: name in checked for name in streams},
        "basis": "activity_only",
    }


def cmd_scalable(args):
    report = review_pages(args.pages)
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        print(
            f"Activity only: {report['broker']} broker, {report['crypto']} crypto. No ledger entries."
        )
        for name, checked in report["totals_checked"].items():
            if not checked:
                print(f"No independent page total for {name}.")
        for status, count in report["statuses"].items():
            print(f"{status}: {count}")
    return 0
