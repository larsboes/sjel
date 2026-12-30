"""Where each account gets its data, how old that is, and the next step."""

import json
import sys
from datetime import date

import accounts_file
from inbox import AMEX, ING, TRADE_REPUBLIC
from ledger_store import load_vault_ledger
from networth import net_worth
from overview import STALE_DAYS, Paint, _freshness, table, use_color

FETCH = "./finance/finance scalable-fetch"
DROP, FETCHED, EDIT, COMMAND, FILE = "add_file", "fetch", "edit", "command", "file"
# By the start of the ledger account: how the rows arrive, and what the owner does next.
LEDGER = {
    ING: (DROP, "Bank CSV", "Export the bookings as CSV in online banking and add the file."),
    AMEX: (DROP, "Card CSV and PDF", "Export the finished cycle as CSV and add it together with its PDF statement."),
    TRADE_REPUBLIC: (DROP, "Statement PDF", "Export the account statement as PDF in the app and add the file."),
    "assets:broker:scalable": (FETCHED, "Scalable", "Fetch it. The command then prints the import of the cash bookings."),
}  # fmt: skip
OTHER_LEDGER = (COMMAND, "Bank export", "Import a new export of this account.")
TYPED = {
    "value_eur": (EDIT, "Typed value", "Type the value of today."),
    "positions": (FILE, "Typed positions", "Update the positions in accounts.toml."),
    "holdings": (FILE, "Holdings file", "Export the holdings again and update the date in accounts.toml."),
    "scalable": (FETCHED, "Scalable", "Fetch a new snapshot."),
}  # fmt: skip


def _ledger_step(account):
    return next(
        (step for start, step in LEDGER.items() if account.startswith(start)),
        OTHER_LEDGER,
    )


def _command(action, account):
    if action == FETCHED:
        return FETCH
    if action == COMMAND:
        return f"./finance/finance ledger-import <export> --account {account}"
    return None


def _row(entry, state, step, account=None):
    action, how, words = step
    due = state in ("stale", "missing")
    return entry | {
        "how": how,
        "state": state,
        "next": {"action": action, "text": words, "command": _command(action, account)}
        if due
        else None,
    }


def sources(accounts_path, ledger_dir, today):
    config, kinds = accounts_file.load(accounts_path)
    closed = accounts_file.closed_ledger_accounts(accounts_path)
    worth = net_worth(accounts_path, ledger_dir, today)
    rows, listed = [], set()
    for entry, kind, row in zip(config["accounts"], kinds, worth["accounts"]):
        found = {key: row[key] for key in ("id", "name", "institution", "as_of", "days_old")}  # fmt: skip
        account = entry["ledger"].strip().lower() if kind == "ledger" else None
        listed.add(account)
        state = "missing" if row["value_eur"] is None else "stale" if row["stale"] else "current"  # fmt: skip
        if account in closed:
            continue
        if kind == "missing":
            step = ("none", "No source", entry["missing"].strip())
        else:
            step = _ledger_step(account) if account else TYPED[kind]
        rows.append(_row(found, state, step, account))
    ledger = [row for row in load_vault_ledger(ledger_dir) if row.txn_date <= today]
    for row in _freshness(ledger, today, closed | listed):
        account = row["account"]
        found = {"id": account, "name": account, "institution": None}
        found |= {"as_of": row["last"], "days_old": row["days_since"]}
        state = "stale" if row["stale"] else "current"
        rows.append(_row(found, state, _ledger_step(account), account))
    order = {"missing": 0, "stale": 1, "current": 2}
    # Within a state, the oldest data first.
    rows.sort(key=lambda row: (order[row["state"]], -(row["days_old"] or 0)))
    return {"as_of": today.isoformat(), "stale_after_days": STALE_DAYS, "sources": rows}


def render(report, paint):
    out = [paint(f"Data sources as of {report['as_of']}", "bold"), ""]
    out += table(
        ["Source", "How", "Data to", "Days old", "State"],
        [
            [
                row["name"],
                row["how"],
                row["as_of"] or "–",
                "–" if row["days_old"] is None else row["days_old"],
                row["state"],
            ]
            for row in report["sources"]
        ],
        paint,
        align="llrrl",
    )
    steps = [row for row in report["sources"] if row["next"]]
    if steps:
        out += ["", paint("Next", "bold")]
    for row in steps:
        out.append(f"  {row['name']}: {row['next']['text']}")
        if row["next"]["command"]:
            out.append(f"    {row['next']['command']}")
    return "\n".join(out)


def cmd_sources(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = sources(accounts, ledger_dir, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
