# /// script
# requires-python = ">=3.12"
# dependencies = ["fints>=5,<6"]
# ///
"""Fetch booked transactions and balances from a bank over FinTS (read-only).

Run: uv run finance/fints_fetch.py --bank ing --from YYYY-MM-DD --to YYYY-MM-DD --out DIR

The script writes a CSV for `ledger-import --source generic` and a balances.json with the
opening and closing booked balances of the period. It never sends transfers or orders.
Secrets come from the macOS keychain and are never printed, logged or written.
"""

from __future__ import annotations

import argparse
import csv
import json
import os
import re
import subprocess
import sys
import time
from dataclasses import dataclass
from datetime import date, timedelta
from decimal import Decimal
from pathlib import Path
from typing import Any, Callable, Iterable

REPO_ROOT = Path(__file__).resolve().parent.parent
PRODUCT_ID_SERVICE = "sjel-fints-product-id"
PRODUCT_ID_ACCOUNT = "sjel"
CSV_HEADER = ("date", "payee", "description", "amount", "currency")
CENT = Decimal("0.01")
DECOUPLED_MAX_POLLS = 30


@dataclass(frozen=True)
class BankPreset:
    blz: str
    server: str
    ledger_account: str
    history_days: (
        int | None
    )  # days of history the bank serves over FinTS; None if unknown


# Sources: https://www.ing.de/hilfe/log-in/fints/ (server, 90-day history, checked 2026-12-18).
# Scalable Capital is absent: no public FinTS server URL was found (finance/README.md).
BANKS: dict[str, BankPreset] = {
    "ing": BankPreset(
        blz="50010517",
        server="https://fints.ing.de/fints/",
        ledger_account="assets:bank:ing",
        history_days=90,
    ),
}


def keychain_service(bank: str) -> str:
    return f"sjel-fints-{bank}"


def keychain_secret_cmd(service: str, account: str) -> list[str]:
    return ["security", "find-generic-password", "-s", service, "-a", account, "-w"]


def keychain_attrs_cmd(service: str) -> list[str]:
    # Without -w or -g, `security` prints the item's attributes but not the secret.
    return ["security", "find-generic-password", "-s", service]


def parse_keychain_account(attrs_output: str) -> str | None:
    match = re.search(r'"acct"<blob>="([^"]*)"', attrs_output)
    return match.group(1) if match and match.group(1) else None


def run_keychain(
    cmd: list[str], what: str, runner: Callable[..., Any] = subprocess.run
) -> str:
    result = runner(cmd, capture_output=True, text=True, check=False)
    if result.returncode != 0:
        # Do not echo stdout or stderr: they can contain item data.
        raise SystemExit(
            f"Keychain lookup failed for {what} (service {cmd[cmd.index('-s') + 1]})."
        )
    return result.stdout.rstrip("\n")


def parse_iso_date(raw: str) -> date:
    try:
        return date.fromisoformat(raw)
    except ValueError as exc:
        raise argparse.ArgumentTypeError(f"Expected YYYY-MM-DD, got {raw!r}.") from exc


def check_period(start: date, end: date, today: date, history_days: int | None) -> None:
    if start > end:
        raise ValueError(f"--from {start} is after --to {end}.")
    if end > today:
        raise ValueError(f"--to {end} is in the future.")
    if history_days is not None and start < today - timedelta(days=history_days):
        earliest = today - timedelta(days=history_days)
        raise ValueError(
            f"The bank serves {history_days} days of history over FinTS. "
            f"Use --from {earliest} or later. Import older months from the bank's CSV export."
        )


def _as_date(value: Any) -> date | None:
    if value is None:
        return None
    return date(value.year, value.month, value.day)


def _text(value: Any) -> str:
    return " ".join(str(value).split()) if value else ""


def transaction_row(data: dict[str, Any]) -> dict[str, str]:
    """Convert one MT940 or CAMT transaction (python-fints `.data`) into a generic CSV row."""
    booked = _as_date(data.get("entry_date")) or _as_date(data.get("date"))
    if booked is None:
        raise ValueError("Transaction without a booking or value date.")
    amount = data.get("amount")
    if amount is None:
        raise ValueError(f"Transaction on {booked} without an amount.")
    description = _text(data.get("purpose")) or _text(data.get("posting_text"))
    return {
        "date": booked.isoformat(),
        "payee": _text(data.get("applicant_name")),
        "description": description,
        "amount": str(Decimal(amount.amount).quantize(CENT)),
        "currency": str(amount.currency or "").upper(),
    }


def transactions_to_rows(transactions: Iterable[Any]) -> list[dict[str, str]]:
    rows = [transaction_row(t.data) for t in transactions]
    rows.sort(key=lambda row: row["date"])  # stable: keeps bank order within a day
    return rows


def statement_closing(transactions: list[Any]) -> tuple[Decimal, date, str] | None:
    """Return the last MT940 closing balance (:62F:) of the fetched statements, if any."""
    if not transactions:
        return None
    collection = getattr(transactions[0], "transactions", None)
    data = getattr(collection, "data", None) or {}
    balance = data.get("final_closing_balance")
    if balance is None or not getattr(balance, "amount", None):
        return None
    return (
        Decimal(balance.amount.amount),
        _as_date(balance.date),
        str(balance.amount.currency),
    )


def period_balances(
    rows: list[dict[str, str]],
    period_start: date,
    period_end: date,
    today: date,
    statement: tuple[Decimal, date, str] | None,
    current: tuple[Decimal, date, str] | None,
) -> dict[str, Any]:
    """Pick the closing balance and derive the opening balance as closing minus movements."""
    currencies = {row["currency"] for row in rows}
    movement = sum((Decimal(row["amount"]) for row in rows), Decimal("0"))
    # A current balance (HISAL) equals the period close only when nothing can book after --to.
    current_is_close = current is not None and period_end >= today
    closing = closing_source = None
    if statement is not None:
        closing, _, currency = statement
        closing_source = "statement closing balance (MT940 :62F:)"
    elif current_is_close:
        closing, _, currency = current
        closing_source = "current booked balance (HISAL)"
    else:
        currency = next(iter(currencies), None)
    if currencies - {currency}:
        raise ValueError(
            f"Mixed currencies in the export: {sorted(currencies | {currency})}."
        )
    checks = []
    if statement is not None and current_is_close:
        agrees = statement[0] == current[0]
        checks.append(
            {"check": "statement closing equals current balance", "agrees": agrees}
        )
    opening = None if closing is None else (closing - movement).quantize(CENT)
    return {
        "period_start": period_start.isoformat(),
        "period_end": period_end.isoformat(),
        "currency": currency,
        "row_count": len(rows),
        "movement": str(movement.quantize(CENT)),
        "opening_balance": None if opening is None else str(opening),
        "closing_balance": None if closing is None else str(closing.quantize(CENT)),
        "opening_source": None
        if closing is None
        else "closing balance minus booked movements",
        "closing_source": closing_source,
        "checks": checks,
    }


def write_csv(path: Path, rows: list[dict[str, str]]) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", newline="", encoding="utf-8") as handle:
        writer = csv.DictWriter(handle, fieldnames=CSV_HEADER)
        writer.writeheader()
        writer.writerows(rows)


def write_json(path: Path, payload: dict[str, Any]) -> None:
    fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
    with os.fdopen(fd, "w", encoding="utf-8") as handle:
        json.dump(payload, handle, indent=2)
        handle.write("\n")


def ledger_import_command(
    csv_path: Path, account: str, balances: dict[str, Any]
) -> str:
    parts = [
        "./finance/finance ledger-import",
        _shell_quote(str(csv_path)),
        "--source generic",
        f"--account {account}",
        f"--period-start {balances['period_start']}",
        f"--period-end {balances['period_end']}",
    ]
    if balances["opening_balance"] is not None:
        parts += [
            f"--opening-balance {balances['opening_balance']}",
            f"--closing-balance {balances['closing_balance']}",
        ]
    parts.append("--json")
    return " \\\n  ".join(parts)


def _shell_quote(value: str) -> str:
    return (
        value
        if re.fullmatch(r"[\w./@%+=:,-]+", value)
        else "'" + value.replace("'", "'\\''") + "'"
    )


def check_out_dir(out: Path) -> Path:
    resolved = out.expanduser().resolve()
    if resolved == REPO_ROOT or REPO_ROOT in resolved.parents:
        raise ValueError(
            f"--out {out} is inside the Sjel repo. Bank data must stay outside it."
        )
    return resolved


def mask_iban(iban: str) -> str:
    return f"{iban[:4]}…{iban[-4:]}" if iban and len(iban) > 8 else "?"


def resolve_tan(
    client: Any,
    response: Any,
    need_tan_cls: type,
    ask: Callable[[str], str] = input,
    say: Callable[[str], None] = lambda msg: print(msg, file=sys.stderr),
    sleep: Callable[[float], None] = time.sleep,
    max_polls: int = DECOUPLED_MAX_POLLS,
) -> Any:
    """Answer TAN challenges until the bank returns a result.

    Decoupled challenges (app approval) poll `send_tan` after each Enter. Other challenges read the TAN from stdin.
    """
    polls = 0
    while isinstance(response, need_tan_cls):
        say(f"Bank asks for confirmation: {response.challenge or '(no text)'}")
        if response.decoupled:
            polls += 1
            if polls > max_polls:
                raise SystemExit("Approval not confirmed. Run the fetch again.")
            if polls == 1:
                ask("Approve in the bank app, then press Enter: ")
            else:
                sleep(2)
            response = client.send_tan(response, "")
        else:
            tan = ask("TAN: ").strip()
            if not tan:
                raise SystemExit("No TAN entered.")
            response = client.send_tan(response, tan)
    return response


def choose(
    options: list[Any],
    label: Callable[[Any], str],
    what: str,
    ask: Callable[[str], str] = input,
) -> Any:
    if len(options) == 1:
        return options[0]
    for index, option in enumerate(options):
        print(f"{index}: {label(option)}", file=sys.stderr)
    raw = ask(f"Choose a {what} by number: ").strip()
    if not raw.isdigit() or int(raw) >= len(options):
        raise SystemExit(f"No valid {what} chosen.")
    return options[int(raw)]


def bootstrap_tan(client: Any, mechanism: str | None) -> None:
    if not client.get_current_tan_mechanism():
        client.fetch_tan_mechanisms()
        mechanisms = client.get_tan_mechanisms()
        if mechanism:
            if mechanism not in mechanisms:
                raise SystemExit(
                    f"TAN mechanism {mechanism} not offered. Offered: {', '.join(mechanisms)}."
                )
            client.set_tan_mechanism(mechanism)
        elif mechanisms:
            chosen = choose(
                list(mechanisms.items()),
                lambda m: f"{m[0]} {m[1].name}",
                "TAN mechanism",
            )
            client.set_tan_mechanism(chosen[0])
    if client.selected_tan_medium is None and client.is_tan_media_required():
        _, media = client.get_tan_media()
        if not media:
            client.selected_tan_medium = ""
        else:
            client.set_tan_medium(
                choose(media, lambda m: str(m.tan_medium_name), "TAN medium")
            )


def fetch(args: argparse.Namespace, preset: BankPreset, today: date) -> int:
    import logging

    from fints.client import (
        FinTS3PinTanClient,
        NeedTANResponse,
    )  # lazy: tests run without the package

    logging.getLogger("fints").setLevel(logging.WARNING)
    service = keychain_service(args.bank)
    login = args.login or parse_keychain_account(
        run_keychain(keychain_attrs_cmd(service), "the login name")
    )
    if not login:
        raise SystemExit(
            f"No login name. Pass --login or store it as the account of keychain item {service}."
        )
    product_id = run_keychain(
        keychain_secret_cmd(PRODUCT_ID_SERVICE, PRODUCT_ID_ACCOUNT), "the product ID"
    )
    pin = run_keychain(keychain_secret_cmd(service, login), "the PIN")

    client = FinTS3PinTanClient(
        preset.blz, login, pin, preset.server, product_id=product_id
    )
    bootstrap_tan(client, args.tan_mechanism)
    with client:
        if client.init_tan_response:
            client.init_tan_response = resolve_tan(
                client, client.init_tan_response, NeedTANResponse
            )
        accounts = resolve_tan(client, client.get_sepa_accounts(), NeedTANResponse)
        if args.iban:
            accounts = [
                a
                for a in accounts
                if a.iban.replace(" ", "") == args.iban.replace(" ", "")
            ]
            if not accounts:
                raise SystemExit("No account with that IBAN.")
        account = choose(accounts, lambda a: mask_iban(a.iban), "account")
        transactions = resolve_tan(
            client,
            client.get_transactions(account, args.start, args.end),
            NeedTANResponse,
        )
        current = None
        if args.end >= today:
            balance = resolve_tan(client, client.get_balance(account), NeedTANResponse)
            if balance is not None:
                current = (
                    Decimal(balance.amount.amount),
                    _as_date(balance.date),
                    str(balance.amount.currency),
                )

    transactions = list(transactions or [])
    rows = transactions_to_rows(transactions)
    balances = period_balances(
        rows, args.start, args.end, today, statement_closing(transactions), current
    )
    balances["bank"] = args.bank
    balances["account"] = mask_iban(account.iban)

    out = check_out_dir(args.out)
    out.mkdir(mode=0o700, parents=True, exist_ok=True)
    csv_path = out / f"fints-{args.bank}-{args.start}-{args.end}.csv"
    write_csv(csv_path, rows)
    write_json(out / "balances.json", balances)

    print(f"Wrote {len(rows)} rows to {csv_path}")
    print(f"Wrote {out / 'balances.json'}")
    for check in balances["checks"]:
        if not check["agrees"]:
            print(
                f"Warning: {check['check']} failed. Compare with the bank before import.",
                file=sys.stderr,
            )
    if balances["opening_balance"] is None:
        print(
            "No closing balance from the bank. Take both balances from the statement.",
            file=sys.stderr,
        )
    print("Preview the import:")
    print(
        ledger_import_command(csv_path, args.account or preset.ledger_account, balances)
    )
    return 0


def build_parser() -> argparse.ArgumentParser:
    parser = argparse.ArgumentParser(
        description="Fetch booked transactions over FinTS (read-only)."
    )
    parser.add_argument("--bank", required=True, choices=sorted(BANKS))
    parser.add_argument(
        "--from",
        dest="start",
        required=True,
        type=parse_iso_date,
        help="first booking day",
    )
    parser.add_argument(
        "--to", dest="end", required=True, type=parse_iso_date, help="last booking day"
    )
    parser.add_argument(
        "--out", required=True, type=Path, help="output directory outside the repo"
    )
    parser.add_argument(
        "--login", help="online-banking login name (default: keychain item account)"
    )
    parser.add_argument("--iban", help="account to fetch when the login has several")
    parser.add_argument(
        "--account", help="ledger account label for the printed command"
    )
    parser.add_argument(
        "--tan-mechanism", help="security function code, for example 999 or 902"
    )
    return parser


def main(argv: list[str] | None = None) -> int:
    args = build_parser().parse_args(argv)
    preset = BANKS[args.bank]
    today = date.today()
    try:
        check_period(args.start, args.end, today, preset.history_days)
        check_out_dir(args.out)
    except ValueError as exc:
        print(f"Error: {exc}", file=sys.stderr)
        return 2
    return fetch(args, preset, today)


if __name__ == "__main__":
    raise SystemExit(main())
