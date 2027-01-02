"""Net worth over all accounts, with the age of each figure and the known gaps.

The default output names accounts only. Positions and companies need --detail.
"""

import json
import sys
from datetime import date, datetime
from decimal import ROUND_HALF_UP, Decimal
from pathlib import Path

import accounts_file
from accounts_file import KINDS
from accounts_file import text as _text
from finance_io import eur_amount, quantize_money
from holdings import read_holdings
from ledger_store import load_vault_ledger, records_dir, statement_dirs
from overview import STALE_DAYS, Paint, table, use_color
from sale_plan import _fields, _number

ZERO = Decimal(0)
SNAPSHOT_NAME = "%Y-%m-%dT%H%M%S"  # as scalable-fetch names its folders
SOURCE_LABELS = {
    "ledger": "from imported rows",
    "value_eur": "typed value",
    "positions": "typed positions",
    "holdings": "holdings file",
    "scalable": "Scalable snapshot",
    "missing": "no data",
}


def _money(value):
    return None if value is None else f"{quantize_money(value) + ZERO:.2f}"


def _share(part, whole):
    if not whole:
        return None
    # Adding zero turns -0.0 into 0.0.
    share = (part * 100 / whole).quantize(Decimal("0.1"), rounding=ROUND_HALF_UP)
    return f"{share + ZERO:.1f}"


def _signed(value, label):
    number = _number(value, label, positive=False)
    eur_amount(abs(number), label)
    return number


def snapshots(ledger_dir):
    """Return the date and folder of each scalable-fetch snapshot, oldest first."""
    found = []
    for folder in statement_dirs(records_dir(ledger_dir), "Scalable"):
        for path in folder.glob("*"):
            try:
                found.append((datetime.strptime(path.name, SNAPSHOT_NAME), path))
            except ValueError:
                continue
    return [(taken.date(), path) for taken, path in sorted(found)]


def latest_snapshot(ledger_dir):
    """Return the date and folder of the newest snapshot, or None."""
    return next(reversed(snapshots(ledger_dir)), None)


def _typed_positions(entries, label):
    if not isinstance(entries, list) or not entries:
        raise ValueError(f"{label}: positions must be a nonempty list.")
    rows = []
    for number, entry in enumerate(entries, 1):
        # Errors give the row number, because a name must not reach the output.
        where = f"{label}, position {number}"
        required = {"name", "isin", "value_eur"}
        _fields(entry, required | {"gain_eur"}, required, where)
        gain = entry.get("gain_eur")
        rows.append(
            {
                "name": _text(entry["name"], f"{where}: name"),
                "isin": _text(entry["isin"], f"{where}: isin").upper(),
                "value": eur_amount(
                    _number(entry["value_eur"], f"{where}: value_eur", positive=False),
                    f"{where}: value_eur",
                ),
                "gain": None if gain is None else _signed(gain, f"{where}: gain_eur"),
            }
        )
    return rows


def _held_positions(path, label):
    try:
        held = read_holdings([path], outdated_ok=True)
    except ValueError as exc:
        raise ValueError(f"{label}: check the holdings, EUR only. {exc}") from None
    return [
        {
            "name": h.name,
            "isin": h.isin,
            "value": h.market_value,
            # Zero cost means unknown, as in the portfolio report.
            "gain": h.market_value - h.cost_basis if h.cost_basis else None,
            "outdated": h.outdated,
        }
        for h in held
    ]


def _read_account(entry, source, base, ledger_dir, rows):
    """Return value, date, positions and the reason when there is no data."""
    label, given = entry["id"], entry[source]
    if source == "missing":
        return None, None, [], _text(given, f"{label}: missing")
    if source == "ledger":
        name = _text(given, f"{label}: ledger").lower()
        own = [row for row in rows if row.account == name]
        if not own:
            return None, None, [], "No ledger rows."
        if any(row.currency != "EUR" for row in own):
            raise ValueError(f"{label}: the ledger account has non-EUR rows.")
        total = sum((row.amount for row in own), ZERO)
        return total, max(row.txn_date for row in own), [], None
    if source == "value_eur":
        value = _signed(given, f"{label}: value_eur")
        if value > 0 and entry["kind"] == "debt":
            raise ValueError(f"{label}: enter a debt as a negative value.")
        if value < 0 and entry["kind"] != "debt":
            raise ValueError(f"{label}: only a debt can have a negative value.")
        return value, entry["as_of"], [], None
    if source == "scalable":
        snapshot = latest_snapshot(ledger_dir)
        if not snapshot:
            return None, None, [], "No Scalable snapshot. Run scalable-fetch."
        as_of, folder = snapshot
        held = _held_positions(folder / "holdings.json", label)
    elif source == "holdings":
        as_of = entry["as_of"]
        path = base / Path(_text(given, f"{label}: holdings")).expanduser()
        held = _held_positions(path, label)
    else:
        as_of = entry["as_of"]
        held = _typed_positions(given, label)
    if len({row["isin"] for row in held}) != len(held):
        raise ValueError(f"{label}: duplicate ISIN. Use one row per ISIN and account.")
    return sum((row["value"] for row in held), ZERO), as_of, held, None


def _load_companies(entries):
    """Map each ISIN to its company."""
    if not isinstance(entries, dict):
        raise ValueError("companies must be a table.")
    owners = {}
    for name, isins in entries.items():
        if not isinstance(isins, list):
            raise ValueError("Each company needs a list of ISINs.")
        for isin in isins:
            isin = _text(isin, "Company ISIN").upper()
            if isin in owners:
                raise ValueError("companies: an ISIN appears more than once.")
            owners[isin] = name
    return owners


def _detail(positions, owners, securities):
    positions = sorted(positions, key=lambda row: (-row["value"], row["name"]))
    own_names, groups = {}, {}
    for row in positions:
        isin = row["isin"]
        # Unmapped ISINs stay apart even when two positions share a name.
        mapped = isin in owners
        row["company"] = (
            owners[isin] if mapped else own_names.setdefault(isin, row["name"])
        )
        groups.setdefault((mapped, row["company"] if mapped else isin), []).append(row)
    companies = []
    for rows in groups.values():
        gains = [row["gain"] for row in rows]
        companies.append(
            {
                "name": rows[0]["company"],
                "value": sum((row["value"] for row in rows), ZERO),
                "gain": None if None in gains else sum(gains, ZERO),
                "positions": len(rows),
            }
        )
    companies.sort(key=lambda row: (-row["value"], row["name"]))
    return {
        "companies": [
            {
                "name": row["name"],
                "value_eur": _money(row["value"]),
                "share_pct": _share(row["value"], securities),
                "gain_eur": _money(row["gain"]),
                "positions": row["positions"],
            }
            for row in companies
        ],
        "positions": [
            {
                "name": row["name"],
                "isin": row["isin"],
                "account": row["account"],
                "company": row["company"],
                "value_eur": _money(row["value"]),
                "gain_eur": _money(row["gain"]),
                "share_pct": _share(row["value"], securities),
            }
            for row in positions
        ],
    }


def securities_gaps(report):
    """Why the securities of a report are old or incomplete. Empty when they are neither."""
    own = {row["id"] for row in report["accounts"] if row["kind"] == "securities"}
    return [gap["text"] for gap in report["gaps"] if gap["account"] in own]


def _securities(accounts, positions, value):
    """One line for the history: what the securities are worth and what the held units cost."""
    own = [row for row in accounts if row["kind"] == "securities"]
    known = [row for row in own if row["value_eur"] is not None]
    typed = {row["account"] for row in positions}
    gains = [row["gain"] for row in positions]
    # An account with only a total has no cost, and neither has a position with an unknown one.
    if None in gains or any(row["id"] not in typed for row in known):
        cost = None
    else:
        cost = value - sum(gains, ZERO)
    return {
        "as_of": max((row["as_of"] for row in known), default=None),
        "value_eur": _money(value),
        "cost_eur": _money(cost),
        # Totals of different accounts do not compare.
        "accounts": sorted(row["id"] for row in known),
        "missing": [row["name"] for row in own if row["value_eur"] is None],
    }


def net_worth(accounts_path, ledger_dir, today, detail=False):
    config, sources = accounts_file.load(accounts_path)
    entries = config["accounts"]
    base = accounts_path.parent
    owners = _load_companies(config.get("companies", {}))
    plan = config.get("sale_plan")
    if plan is not None:
        plan = str((base / Path(_text(plan, "sale_plan")).expanduser()).resolve())

    rows = load_vault_ledger(ledger_dir) if "ledger" in sources else []

    accounts, gaps, positions = [], [], []
    by_kind, assets, debts = {}, ZERO, ZERO
    for entry, source in zip(entries, sources):
        value, as_of, held, reason = _read_account(
            entry, source, base, ledger_dir, rows
        )
        days = None if as_of is None else (today - as_of).days
        if days is not None and days < 0:
            raise ValueError(f"{entry['id']}: the data has a future date.")
        notes = []
        if days is not None and days > STALE_DAYS:
            notes.append(f"last data {days} days old")
        if outdated := sum(row.get("outdated", False) for row in held):
            notes.append(f"{outdated} of {len(held)} positions with an outdated quote")
        stale = bool(notes)
        if value is None:
            gaps.append(
                {
                    "account": entry["id"],
                    "reason": "missing",
                    "text": f"{entry['name']}: {reason}",
                }
            )
        else:
            # By sign, so an overdraft is a debt and a card credit is an asset.
            assets += max(value, ZERO)
            debts += min(value, ZERO)
            by_kind[entry["kind"]] = by_kind.get(entry["kind"], ZERO) + value
        if stale:
            gaps.append(
                {
                    "account": entry["id"],
                    "reason": "stale",
                    "text": f"{entry['name']}: {', '.join(notes)}.",
                }
            )
        accounts.append(
            {
                "id": entry["id"],
                "name": entry["name"],
                "kind": entry["kind"],
                "institution": entry.get("institution", "").strip() or None,
                "value_eur": _money(value),
                "as_of": as_of and as_of.isoformat(),
                "days_old": days,
                "source": source,
                "stale": stale,
            }
        )
        positions += [row | {"account": entry["id"]} for row in held]

    report = {
        "as_of": today.isoformat(),
        "complete": not gaps,
        "total_eur": _money(assets + debts),
        "assets_eur": _money(assets),
        "debts_eur": _money(debts),
        "sale_plan": plan,
        "by_kind": [
            {
                "kind": kind,
                "total_eur": _money(by_kind[kind]),
                "share_pct": None if kind == "debt" else _share(by_kind[kind], assets),
            }
            for kind in KINDS
            if kind in by_kind
        ],
        "accounts": accounts,
        "gaps": gaps,
    }
    if detail:
        securities = by_kind.get("securities", ZERO)
        # First, because the detail fills in a company for each position.
        report["securities"] = _securities(accounts, positions, securities)
        report |= _detail(positions, owners, securities)
    return report


def render(report, paint):
    def percent(value):
        return "–" if value is None else f"{value}%"

    out = [
        paint(f"Net worth as of {report['as_of']}", "bold"),
        f"Total {report['total_eur']} EUR | assets {report['assets_eur']}"
        f" | debts {report['debts_eur']}",
    ]
    if not report["complete"]:
        out.append(
            paint(
                "Incomplete. Missing accounts are not in the total. See Gaps.", "yellow"
            )
        )
    out += ["", *table(
        ["Kind", "EUR", "Of assets"],
        [
            [row["kind"], row["total_eur"], percent(row["share_pct"])]
            for row in report["by_kind"]
        ],
        paint,
    )]  # fmt: skip
    out += ["", *table(
        ["Account", "EUR", "Data from", "Days old", "Source"],
        [
            [
                row["name"],
                row["value_eur"] or "unknown",
                row["as_of"] or "–",
                "–" if row["days_old"] is None else row["days_old"],
                SOURCE_LABELS[row["source"]],
            ]
            for row in report["accounts"]
        ],
        paint,
        align="lrrrl",
    )]  # fmt: skip
    if report["gaps"]:
        out += ["", paint("Gaps", "bold")]
        out += [f"  {gap['text']}" for gap in report["gaps"]]
    if "companies" in report:
        out += ["", *table(
            ["Company", "EUR", "Of securities", "Gain", "Positions"],
            [
                [
                    row["name"],
                    row["value_eur"],
                    percent(row["share_pct"]),
                    row["gain_eur"] or "unknown",
                    row["positions"],
                ]
                for row in report["companies"]
            ],
            paint,
        )]  # fmt: skip
        out += ["", *table(
            ["Position", "ISIN", "Account", "EUR", "Of securities", "Gain"],
            [
                [
                    row["name"],
                    row["isin"],
                    row["account"],
                    row["value_eur"],
                    percent(row["share_pct"]),
                    row["gain_eur"] or "unknown",
                ]
                for row in report["positions"]
            ],
            paint,
            align="lllrrr",
        )]  # fmt: skip
        out += [
            "",
            "A derivative counts with its market value, not its leveraged exposure.",
        ]
    return "\n".join(out)


def cmd_networth(args):
    ledger_dir, accounts = accounts_file.paths(args)
    report = net_worth(accounts, ledger_dir, date.today(), args.detail)
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
