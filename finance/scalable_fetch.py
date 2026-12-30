"""Save Scalable Capital snapshots with the official `sc` CLI.

Run: ./finance/finance scalable-fetch

Writes holdings, cash and transaction pages as private JSON files. Prints counts and totals only.
Calls only read commands, so it works with a read-only and a full session.
"""

import json
import os
import shlex
import shutil
import subprocess
import tempfile
from datetime import datetime
from decimal import Decimal
from pathlib import Path

from finance_io import quantize_money
from holdings import load_holdings_file
from ledger_store import default_ledger_dir, records_dir
from scalable import payload, snapshot_rows

REPO_ROOT = Path(__file__).resolve().parent.parent
LOGIN = "sc login"
PAGE_SIZE = "100"
MAX_PAGES = 500


class ScError(ValueError):
    def __init__(self, code, message):
        super().__init__(message)
        self.code = code


def run_sc(*args, runner=subprocess.run):
    """Return the raw JSON text of one `sc` command. Errors name the command, not its data."""
    try:
        result = runner(
            ["sc", *args, "--json"], capture_output=True, text=True, timeout=120
        )
    except subprocess.TimeoutExpired:
        raise ValueError(f"`sc {' '.join(args[:2])}` timed out. Try again.") from None
    if result.returncode:
        try:
            code = json.loads(result.stdout)["error"]["code"]
        except (ValueError, KeyError, TypeError):
            code = "no error code"
        raise ScError(
            code,
            f"`sc {' '.join(args[:2])}` failed (exit {result.returncode}, {code}). "
            f"If the session ended, run `{LOGIN}` in your own terminal.",
        )
    return result.stdout


def transaction_pages(account, runner):
    """Follow the cursors of one account ("broker" or "overnight") to the last page."""
    pages, seen, cursors = [], set(), {}
    while len(pages) < MAX_PAGES:
        flags = [part for pair in cursors.items() for part in pair]
        text = run_sc(
            account, "transactions", "--page-size", PAGE_SIZE, *flags, runner=runner
        )
        pages.append(text)
        page = payload(text, f"{account}.transactions")
        found = {
            "--cursor": page.get("cursor"),
            "--crypto-cursor": (page.get("crypto") or {}).get("cursor"),
        }
        cursors = {flag: cursor for flag, cursor in found.items() if cursor}
        if not cursors:
            return pages
        key = tuple(sorted(cursors.items()))
        if key in seen:
            raise ValueError("Scalable repeated a page cursor.")
        seen.add(key)
    raise ValueError(f"More than {MAX_PAGES} transaction pages.")


def check_account(folder, balance):
    """Compare the full history with the balance."""
    rows, skipped, account = snapshot_rows(folder)
    total = sum((row["amount"] for row in rows), Decimal(0))
    first = min((row["txn_date"] for row in rows), default=None)
    return {
        "account": account,
        "balance": None if balance is None else str(quantize_money(Decimal(balance))),
        "history_total": str(total),
        "matched": balance is not None and total == quantize_money(Decimal(balance)),
        "rows": len(rows),
        "skipped": skipped,
        "first": first and first.isoformat(),
    }


def default_out(now):
    return records_dir(default_ledger_dir()) / str(now.year) / "Statements" / "Scalable"


def fetch(out, now, runner=subprocess.run):
    out = Path(out).expanduser().resolve()
    if out == REPO_ROOT or REPO_ROOT in out.parents:
        raise ValueError(
            "--out is inside the Sjel repo. Broker data must stay outside."
        )
    target = out / now.strftime("%Y-%m-%dT%H%M%S")
    warnings = []
    texts = {
        "holdings.json": run_sc("broker", "holdings", runner=runner),
        "broker/balance.json": run_sc("broker", "cash-breakdown", runner=runner),
    }
    cash = payload(texts["broker/balance.json"], "broker.cash-breakdown")
    balances = {"broker": cash.get("cash_balance")}
    try:
        texts["overnight/balance.json"] = run_sc("overnight", runner=runner)
        saved = payload(texts["overnight/balance.json"], "overnight")
        balances["overnight"] = saved.get("balance")
    except ValueError as exc:
        # An owner without an overnight account still gets the broker snapshot.
        warnings.append(f"Overnight: {exc}")
    for account in balances:
        for number, text in enumerate(transaction_pages(account, runner), 1):
            texts[f"{account}/transactions-{number:03}.json"] = text

    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    # Rename at the end, so an interrupted run leaves no partial snapshot.
    staged = Path(tempfile.mkdtemp(prefix=".scalable-", dir=out))
    try:
        for name, text in texts.items():
            path = staged / name
            path.parent.mkdir(mode=0o700, exist_ok=True)
            with open(os.open(path, os.O_WRONLY | os.O_CREAT, 0o600), "w") as f:
                f.write(text)
        report = {
            "as_of": now.isoformat(timespec="seconds"),
            "path": str(target),
            "accounts": {},
            "positions": None,
            "market_value": None,
            "warnings": warnings,
        }
        # Keep the raw snapshot when a check fails: the warning says what to resolve.
        for account, balance in balances.items():
            label = account.capitalize()
            try:
                checked = check_account(staged / account, balance)
                report["accounts"][account] = checked
                if not checked["matched"]:
                    warnings.append(f"{label}: the history does not match the balance.")
            except ValueError as exc:
                warnings.append(f"{label}: {exc}")
        try:
            held = load_holdings_file(staged / "holdings.json")
            report["positions"] = len(held)
            report["market_value"] = str(
                sum((h.market_value for h in held), Decimal(0))
            )
        except ValueError as exc:
            warnings.append(f"Holdings: {exc}")
        staged.rename(target)
    except BaseException:
        shutil.rmtree(staged, ignore_errors=True)
        raise
    return report


def import_command(report, name):
    item = report["accounts"][name]
    folder = shlex.quote(f"{report['path']}/{name}")
    return (
        f"./finance/finance ledger-import {folder}"
        f" --period-start {item['first']} --period-end {report['as_of'][:10]}"
        f" --opening-balance 0 --closing-balance {item['balance']}"
    )


def cmd_scalable_fetch(args):
    now = datetime.now().astimezone()
    report = fetch(args.out or default_out(now), now)
    if args.json:
        print(json.dumps(report, indent=2))
        return 1 if report["warnings"] else 0
    print(f"Saved {report['path']}")
    print(f"Positions: {report['positions']}, value {report['market_value']} EUR")
    for name, item in report["accounts"].items():
        state = "matches" if item["matched"] else "does not match"
        print(
            f"{name.capitalize()}: {item['balance']} EUR, {item['rows']} cash rows, history {state}"
        )
        if item["matched"] and item["rows"]:
            print(f"  Preview: {import_command(report, name)}")
    for warning in report["warnings"]:
        print(f"Check: {warning}")
    return 1 if report["warnings"] else 0
