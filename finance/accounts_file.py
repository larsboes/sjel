"""The accounts file (accounts.toml): location, known keys and the checks on each account.

networth, tax-year, risk, plan and overview read it. Each command checks the entries that only it uses.
"""

import tomllib
from datetime import date
from decimal import Decimal
from pathlib import Path

from ledger_store import default_ledger_dir
from sale_plan import _fields

TOP = {
    "sale_plan",
    "accounts",
    "companies",
    "allowance_eur",
    "funds",
    "closed_ledger_accounts",
    "tax",
    "derivatives",
    "instruments",
}
KINDS = ("cash", "savings", "securities", "debt")
SOURCES = {"ledger", "value_eur", "positions", "holdings", "scalable", "missing"}
DATED = {"value_eur", "positions", "holdings"}  # the file needs as_of for these
POSITION_SOURCES = {"positions", "holdings", "scalable"}
SHARED_ONCE = {"ledger", "holdings", "scalable"}  # a second use would count twice


def paths(args):
    """Return the ledger directory and the accounts file for the CLI arguments."""
    ledger_dir = (
        Path(args.ledger_dir).expanduser() if args.ledger_dir else default_ledger_dir()
    ).resolve()
    accounts = (
        Path(args.accounts).expanduser()
        if args.accounts
        else ledger_dir / "accounts.toml"
    )
    return ledger_dir, accounts.resolve()


def text(value, label):
    if not isinstance(value, str) or not value.strip():
        raise ValueError(f"{label} must be nonempty text.")
    return value.strip()


def text_list(value, label):
    if not isinstance(value, list):
        raise ValueError(f"{label} must be a list.")
    return [text(item, f"{label}: each entry") for item in value]


def tables(value, label):
    if not isinstance(value, list):
        raise ValueError(f"{label} must be a list of tables.")
    return value


def past_date(value, label, today):
    if type(value) is not date:
        raise ValueError(f"{label}: as_of must be a date.")
    if value > today:
        raise ValueError(f"{label}: as_of is a future date.")
    return value


def _check_account(entry, number):
    """Return the source key of one account."""
    label = f"Account {number}"
    _fields(
        entry,
        {"id", "name", "kind", "as_of", "institution"} | SOURCES,
        {"id", "name", "kind"},
        label,
    )
    label = text(entry["id"], f"{label}: id")
    text(entry["name"], f"{label}: name")
    if "institution" in entry:
        text(entry["institution"], f"{label}: institution")
    if entry["kind"] not in KINDS:
        raise ValueError(f"{label}: kind must be one of {', '.join(KINDS)}.")
    given = SOURCES & set(entry)
    if len(given) != 1:
        raise ValueError(
            f"{label}: supply exactly one of {', '.join(sorted(SOURCES))}."
        )
    source = given.pop()
    if source in POSITION_SOURCES and entry["kind"] != "securities":
        raise ValueError(f"{label}: {source} needs kind securities.")
    if source in DATED and type(entry.get("as_of")) is not date:
        raise ValueError(f"{label}: {source} needs as_of as a date.")
    if source not in DATED and "as_of" in entry:
        raise ValueError(f"{label}: {source} sets its own date. Remove as_of.")
    if source == "scalable" and entry["scalable"] != "latest":
        raise ValueError(f'{label}: scalable must be "latest".')
    return source


def _read(path):
    config = tomllib.loads(path.read_text(encoding="utf-8"), parse_float=Decimal)
    _fields(config, TOP, set(), "Accounts")
    return config


def load(path):
    """Return the file and the source key of each account."""
    config = _read(path)
    entries = config.get("accounts")
    if not isinstance(entries, list) or not entries:
        raise ValueError("Supply at least one [[accounts]] entry.")
    sources = [_check_account(entry, n) for n, entry in enumerate(entries, 1)]
    ids, used = set(), set()
    for entry, source in zip(entries, sources):
        if entry["id"] in ids:
            raise ValueError(f"{entry['id']}: duplicate account id.")
        ids.add(entry["id"])
        if source in SHARED_ONCE:
            key = source, text(entry[source], f"{entry['id']}: {source}").lower()
            if key in used:
                raise ValueError(f"{entry['id']}: another account uses this source.")
            used.add(key)
    return config, sources


def closed_ledger_accounts(path):
    """Return the ledger accounts that get no new rows. A missing file has none."""
    if not path.is_file():
        return set()
    names = _read(path).get("closed_ledger_accounts", [])
    return {name.lower() for name in text_list(names, "closed_ledger_accounts")}
