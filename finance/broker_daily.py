"""One private snapshot per Berlin day. Fill earlier prices without blocking ordinary reports."""

import fcntl
import json
import os
import subprocess
from datetime import datetime, timedelta
from pathlib import Path

import accounts_file
from broker_returns import (
    identity,
    latest_portfolio,
    portfolio_values,
    reading,
    series_id,
)
from broker_statements import configure, sync_statements
from holdings import read_holdings
from ledger_store import records_dir
from networth import latest_snapshot, snapshots
from price_history import (
    BAD_DATA,
    SPANS,
    archive,
    archives,
    filename,
    instruments,
    prices,
)
from scalable import BERLIN, payload
from scalable_fetch import REPO_ROOT, ScError, fetch, run_sc

LOGIN_ERRORS = {"no_session", "session_expired", "invalid_session", "auth_required"}
BATCH = 8
RETRY_DAYS = 7
CLOSED_DAYS = 7  # the exchanges close for up to six days around Christmas


class NoNewPrices(Exception):
    """Every quote is outdated, as on a night, a weekend or a holiday. `last` is the day of the last snapshot."""

    def __init__(self, last):
        super().__init__("No new prices.")
        self.last = last


def write(path, text):
    temp = path.with_suffix(".part")
    with os.fdopen(
        os.open(temp, os.O_CREAT | os.O_WRONLY | os.O_TRUNC, 0o600), "w"
    ) as out:
        out.write(text)
    temp.replace(path)


def fill(folder, history, now, runner, gap):
    """Fetch long histories first, including closed positions. Never substitute the underlying."""
    count = 0
    folders = archives(folder)
    last = {}
    units = {}
    for move in history.values():
        if move.change:
            units[move.isin] = units.get(move.isin, 0) + move.change
            last[move.isin] = max(last.get(move.isin, move.day), move.day)
    for span in SPANS:
        for isin in instruments(history):
            days = {"one_year": 366, "six_months": 184}.get(span)
            if days and not units[isin] and (now.date() - last[isin]).days > days:
                continue
            if count >= BATCH:
                return
            try:
                path = folder / filename(isin, span)
            except ValueError:
                continue
            if path.exists():
                if not gap or span != "six_months":
                    continue
                copies = [f / path.name for f in folders if (f / path.name).is_file()]
                if any(
                    datetime.fromtimestamp(p.stat().st_mtime, BERLIN).date() > gap
                    for p in copies
                ):
                    continue
                path = folder / now.date().isoformat() / path.name
                path.parent.mkdir(mode=0o700, exist_ok=True)
                if path.exists():
                    continue
            retry = (folder / path.name).with_suffix(".retry")
            if (
                retry.exists()
                and now.timestamp() - retry.stat().st_mtime
                < timedelta(days=RETRY_DAYS).total_seconds()
            ):
                continue
            count += 1
            try:
                text = run_sc(
                    "broker",
                    "candlesticks",
                    "--isin",
                    isin,
                    "--timeframe",
                    span,
                    runner=runner,
                )
                if not prices(text, isin, span):
                    raise ValueError("No price history.")
            except ScError as exc:
                if exc.code in LOGIN_ERRORS or "rate_limit" in str(exc.code):
                    raise
                # A delisted security must not block every later instrument.
                write(retry, "")
                if exc.code not in (
                    "broker_chart_data_unavailable",
                    "broker_security_not_found",
                ):
                    raise
                continue
            except BAD_DATA:
                write(retry, "")
                continue
            write(path, text)


def capture(ledger, now, runner):
    today = now.date()
    last = latest_snapshot(ledger)
    if last and last[0] > today:
        raise ValueError("Check the date of the last export.")
    if last and last[0] == today:
        owner, history, _, _ = reading(*last)
        return owner, history

    # Validate outside the list of usable snapshots, in the private data: the folder of the statements syncs.
    # Retain rejected exports for inspection.
    root = records_dir(ledger) / str(today.year) / "Statements" / "Scalable"
    pending = archive(ledger) / "Rejected"
    rejected = max(
        (
            p
            for p in pending.glob(today.isoformat() + "T*")
            if now.timestamp() - p.stat().st_mtime < timedelta(hours=6).total_seconds()
        ),
        default=None,
    )
    candidate = rejected or Path(fetch(pending, now, runner=runner)["path"])
    held = read_holdings([candidate / "holdings.json"], outdated_ok=True)
    # Some old quotes among new ones are a fault. Only old quotes mean that no exchange is open.
    closed = all(h.outdated for h in held)
    owner, history, _, _ = reading(today, candidate, outdated_ok=closed)
    if last:
        previous = payload(
            (last[1] / "broker/balance.json").read_text(), "broker.cash-breakdown"
        )
        if owner != identity(previous):
            raise ValueError("Check the selected broker portfolio.")
    if closed:
        # Never save it: old prices would carry today's date and block a snapshot with new ones.
        if not last or (today - last[0]).days > CLOSED_DAYS:
            raise ValueError("Check why the quotes stay outdated.")
        raise NoNewPrices(last[0])
    if rejected:
        raise ValueError(
            "Check today's rejected export or use scalable-fetch after settlement."
        )
    if latest_snapshot(ledger) != last:
        raise ValueError("Another export finished during the capture.")
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    candidate.rename(root / candidate.name)
    return owner, history


def refresh_portfolio(folder, owner, now, runner):
    series = series_id(owner)
    captured, previous = latest_portfolio(folder, series, now.date())
    if captured == now.date():
        return
    text = run_sc("broker", "chart", "--timeframe", "max", runner=runner)
    rows = portfolio_values(text, series)
    dates = {p["day"] for p in rows}
    if rows[-1]["day"] > now.date().isoformat() or any(
        p["day"] not in dates for p in previous
    ):
        raise ValueError("Check portfolio chart dates and coverage.")
    target = folder / "Portfolio" / now.strftime("%Y-%m-%dT%H%M%S")
    target.mkdir(mode=0o700, parents=True, exist_ok=True)
    if (target / "max.json").exists():
        raise ValueError("Keep the existing portfolio export.")
    write(target / "max.json", text)


def daily(ledger, now, runner=subprocess.run):
    folder = archive(ledger)
    if REPO_ROOT in folder.resolve().parents:
        raise ValueError("Keep the ledger outside the repository.")
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    with (folder / ".lock").open("a") as lock:
        try:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
        except BlockingIOError:
            return {"state": "busy"}
        stage = "snapshot"
        extra = {}
        try:
            owner, history = capture(ledger, now, runner)
            stage = "chart"
            refresh_portfolio(folder, owner, now, runner)
            stage = "prices"
            dates = [d for d, _ in snapshots(ledger)]
            gap = max(
                (
                    b - timedelta(days=1)
                    for a, b in zip(dates, dates[1:])
                    if (b - a).days > 1 and (now.date() - b).days <= 184
                ),
                default=None,
            )
            fill(folder, history, now, runner, gap)
            state = "saved"
        except NoNewPrices as exc:
            state = "waiting"
            extra["last"] = exc.last.isoformat()
        except ScError as exc:
            state = "login" if exc.code in LOGIN_ERRORS else "unavailable"
        except BAD_DATA:
            state = "check"
        status = {
            "day": now.date().isoformat(),
            "state": state,
            "stage": stage,
            **extra,
        }
        write(folder / "daily.json", json.dumps(status))
        return status


def cmd_broker_daily(args):
    ledger, accounts = accounts_file.paths(args)
    _, sources = accounts_file.load(accounts)
    if "scalable" not in sources:
        raise ValueError("Configure a Scalable account before scheduling snapshots.")
    now = datetime.now(BERLIN)
    statements = "off"
    if args.enable_statements or args.retry_statements:
        if args.accounts or args.ledger_dir or args.json:
            raise ValueError("Use the default ledger in an interactive terminal.")
        if args.enable_statements:
            configure(now.date())
            print("The daily job will collect new Scalable statements.")
            return 0
        state = sync_statements(ledger, now, write, retry=True)
        print(f"Scalable statements: {state}")
        return 0 if state == "saved" else 1
    if not args.accounts and not args.ledger_dir:
        statements = sync_statements(ledger, now, write)
    status = daily(ledger, now)
    status["statements"] = statements
    if args.json:
        print(json.dumps(status))
    elif status["state"] == "login":
        print("Run sc login --local-read-only in your terminal.")
    elif status["state"] == "waiting":
        print(
            f"No new prices since the snapshot of {status['last']}. Run it again later."
        )
    else:
        print(f"Daily broker capture: {status['state']}")
    if not args.json and statements != "off":
        print(f"Scalable statements: {statements}")
    return 0 if status["state"] in ("saved", "busy", "waiting") else 1
