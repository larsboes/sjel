"""The income tax returns of each year: how far they are, which documents are missing and until when they can be filed.

tax-returns.toml holds the years. This tool never decides if a return is required, and never calculates a tax.
"""

import json
import sys
import tomllib
from datetime import date, timedelta
from pathlib import Path

import accounts_file
from accounts_file import tables, text
from overview import Paint, table, use_color
from sale_plan import _fields

FILE = "tax-returns.toml"
# Must it be filed (§ 46 (2) EStG)? Only the owner or an adviser can say.
DUTIES = ("required", "voluntary", "unknown")
STATES = ("check", "collecting", "ready", "filed", "assessed")
OPEN = ("check", "collecting", "ready")
DOCUMENT_STATES = ("missing", "requested", "have")


def workday(day):
    """§ 108 (3) AO: a deadline on a weekend or holiday moves to the next working day.

    Of the holidays, only 1 January can follow the two deadlines below in every state.
    """
    while day.weekday() > 4 or (day.month, day.day) == (1, 1):
        day += timedelta(days=1)
    return day


def required_by(year):
    """§ 149 (2) AO: seven months after the year. With an adviser, or when the office asks earlier, it differs."""
    return workday(date(year + 1, 7, 31))


def voluntary_until(year):
    """§§ 169 (2), 170 (1) AO: four years after the end of the year."""
    return workday(date(year + 4, 12, 31))


def _one_of(entry, key, allowed, label):
    if entry[key] not in allowed:
        raise ValueError(f"{label}: {key} must be one of {', '.join(allowed)}.")
    return entry[key]


def _documents(entries, label):
    documents = []
    for number, entry in enumerate(tables(entries, f"{label}: documents"), 1):
        own = f"{label}, document {number}"
        _fields(entry, {"name", "from", "state"}, {"name", "state"}, own)
        documents.append(
            {
                "name": text(entry["name"], f"{own}: name"),
                "from": text(entry["from"], f"{own}: from")
                if "from" in entry
                else None,
                "state": _one_of(entry, "state", DOCUMENT_STATES, own),
            }
        )
    return documents


def _deadline(year, duty, state, today):
    """The date that counts now. An unknown duty counts as required, because that date comes first."""
    if state not in OPEN:
        return None, None
    day = voluntary_until(year) if duty == "voluntary" else required_by(year)
    return day.isoformat(), (day - today).days


def tax_returns(path, today):
    path = Path(path)
    config = tomllib.loads(path.read_text("utf-8")) if path.is_file() else {}
    _fields(config, {"returns"}, set(), path.name)
    returns, years = [], set()
    needed = {"year", "duty", "state"}
    for number, entry in enumerate(tables(config.get("returns", []), "returns"), 1):
        label = f"Return {number}"
        _fields(entry, needed | {"next", "filed_on", "documents"}, needed, label)
        year = entry["year"]
        if type(year) is not int or not 2000 <= year <= today.year:
            raise ValueError(f"{label}: year must be from 2000 to this year.")
        label = str(year)
        if year in years:
            raise ValueError(f"{year}: duplicate year.")
        years.add(year)
        duty = _one_of(entry, "duty", DUTIES, label)
        state = _one_of(entry, "state", STATES, label)
        filed = entry.get("filed_on")
        if filed is not None and (type(filed) is not date or filed > today):
            raise ValueError(f"{label}: filed_on must be a date that has passed.")
        if state in OPEN and filed is not None:
            raise ValueError(f"{label}: filed_on needs the state filed or assessed.")
        documents = _documents(entry.get("documents", []), label)
        due, days_left = _deadline(year, duty, state, today)
        returns.append(
            {
                "year": year,
                "duty": duty,
                "state": state,
                "next": text(entry["next"], f"{label}: next")
                if "next" in entry
                else None,
                "filed_on": filed and filed.isoformat(),
                "due": due,
                "days_left": days_left,
                "voluntary_until": voluntary_until(year).isoformat(),
                "documents": documents,
                "missing": sum(item["state"] != "have" for item in documents),
            }
        )
    returns.sort(key=lambda row: (row["state"] not in OPEN, row["year"]))
    return {"as_of": today.isoformat(), "returns": returns}


def _when(row):
    if row["due"] is None:
        return f"filed {row['filed_on']}" if row["filed_on"] else "–"
    condition = "if required, " if row["duty"] == "unknown" else ""
    if row["days_left"] < 0:
        return f"{condition}was due {row['due']}"
    return f"{condition}until {row['due']} ({row['days_left']} days)"


def render(report, paint):
    if not report["returns"]:
        return f"No tax returns. Add the years to {FILE} beside the accounts file."
    out = [paint(f"Tax returns as of {report['as_of']}", "bold"), ""]
    out += table(
        ["Year", "State", "Required", "Deadline", "Documents open"],
        [
            [
                str(row["year"]),
                row["state"],
                {"required": "yes", "voluntary": "no"}.get(row["duty"], "unknown"),
                _when(row),
                f"{row['missing']} of {len(row['documents'])}",
            ]
            for row in report["returns"]
        ],
        paint,
    )
    for row in report["returns"]:
        lines = [f"  Next: {row['next']}"] if row["next"] else []
        lines += [
            f"  {item['state']}: {item['name']}"
            + (f" ({item['from']})" if item["from"] else "")
            for item in row["documents"]
            if item["state"] != "have"
        ]
        if lines:
            out += ["", paint(str(row["year"]), "bold"), *lines]
    return "\n".join(out)


def cmd_tax_returns(args):
    _, accounts = accounts_file.paths(args)
    path = Path(args.file).expanduser() if args.file else accounts.parent / FILE
    report = tax_returns(path, date.today())
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
    else:
        print(render(report, Paint(use_color(sys.stdout))))
    return 0
