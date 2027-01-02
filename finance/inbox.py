"""Take dropped bank files: recognize each one, check it, import it and file a copy.

Every file is checked in memory first, in date order, against the ledger plus the files before it.
Then one recorded change writes all of them. The originals stay where they are.
"""

import csv
import json
import os
import re
import stat
import tempfile
from dataclasses import dataclass, field
from datetime import date
from decimal import Decimal
from pathlib import Path

import accounts_file
import amex_pdf
import changes
import trade_republic_pdf
from finance_io import _read_csv_text
from importers import SOURCE_DEFAULT_ACCOUNTS, detect_bank_source, parse_bank_export
from ledger_import import balance_order, check_import, require_eur_rows
from ledger_store import (
    apply_ledger_import,
    load_vault_ledger,
    records_dir,
    statement_dir,
    statement_dirs,
)
from rules import RulesConfig, load_rules_config

MAX_BYTES = 50 * 1024 * 1024
AMEX = SOURCE_DEFAULT_ACCOUNTS["amex"]
AMEX_PLATINUM = "liabilities:card:amex-platinum"
ING = SOURCE_DEFAULT_ACCOUNTS["ing"]
TRADE_REPUBLIC = SOURCE_DEFAULT_ACCOUNTS["trade-republic"]
# Accounts a dropped file can go to, with the name for an account that accounts.toml does not list.
IMPORT_ACCOUNTS = {
    ING: "ING",
    AMEX: "Amex",
    AMEX_PLATINUM: "Amex Platinum",
    TRADE_REPUBLIC: "Trade Republic cash",
}
INSTITUTIONS = {"ing": "ING", "amex": "Amex", "trade-republic": "Trade Republic"}
# An answer must name an account of the file's own kind.
ACCOUNT_PREFIX = {
    "ing": "assets:bank:",
    "amex": AMEX,
    "trade-republic": TRADE_REPUBLIC,
}
NOT_IMPORTED = {
    "scalable": (
        "Scalable",
        "Sjel fetches Scalable itself. This file is not needed.",
    ),
    "trade-republic": (
        "Trade Republic",
        "Drop the Trade Republic account statement as PDF instead of the CSV.",
    ),
    "generic": (None, "Sjel does not know the layout of this CSV."),
}
OTHER_ING_ACCOUNT = re.compile(r"extra-?konto|tagesgeld|festgeld|spar|depot", re.I)

# The full company name at the head or foot of the first page names the sender. A plain bank name
# also appears in booking texts and fund names.
ISSUERS = {
    "ING": r"ING-DiBa\s+AG|\bING\s+Deutschland\b",
    "Scalable": r"Scalable\s+Capital\s+(?:Bank\s+)?GmbH",
    "Trade Republic": r"Trade\s+Republic\s+Bank\s+GmbH",
    "Amex": r"American\s+Express\s+Europe\s+S\.?\s?A",
}
EDGE_LINES = 12
DOCUMENT_TYPES = {
    r"(?:Jahres)?steuerbescheinigung": "tax certificate",
    r"Verlustbescheinigung": "loss certificate",
    r"Erträgnisaufstellung": "income statement",
    r"(?:Jahres)?depotauszug": "depot statement",
    r"Kosteninformation": "cost report",
    r"Kontoauszug": "account statement",
}
# The first pattern that finds a year decides. Two different years decide nothing.
YEARS = (
    r"\b(?:Kalenderjahr|Steuerjahr|Veranlagungszeitraum|Jahr)\s*:?\s*(20\d\d)\b",
    r"(?:\b(?:per|zum|Stichtag:?|Stand:?|bis(?:\s+zum)?)|-|–)\s*(?:\d\d?\.\d\d?\.)(20\d\d)\b",
)

STATEMENT_KEYS = {"period_start", "period_end", "opening_eur", "closing_eur"}
ANSWER_KEYS = STATEMENT_KEYS | {"account", "accept_matches"}
PARSE_ERRORS = (ValueError, OSError, csv.Error, ArithmeticError)


@dataclass
class Item:
    path: str
    name: str
    institution: str | None = None
    kind: str = "unknown"
    account: str | None = None
    state: str = "unknown"
    message: str = ""
    period: tuple[date, date] | None = None
    new_count: int = 0
    known_count: int = 0
    uncategorized_count: int = 0
    questions: list[str] = field(default_factory=list)
    matches: list[dict] = field(default_factory=list)
    file_to: str | None = None
    # Not part of the report:
    content: bytes = b""
    source: str = ""
    rows: list = field(default_factory=list)
    values: dict = field(default_factory=dict)  # period and balances for the check
    other_account: bool = (
        False  # The ING file names an account that is not the current account.
    )
    statement: amex_pdf.Statement | None = None
    title: str = ""  # What the filed copy is called after its date.
    suffix: str = ""
    new_rows: list = field(default_factory=list)

    def end(self, state, message):
        self.state, self.message = state, message

    def report(self):
        keys = (
            "path name institution kind account state message period new_count known_count"
            " uncategorized_count questions matches file_to"
        ).split()
        values = {key: getattr(self, key) for key in keys}
        if self.period:
            start, end = self.period
            values["period"] = {"from": start.isoformat(), "to": end.isoformat()}
        return values


# --- input -------------------------------------------------------------------------------------


def _day(value, key):
    try:
        return date.fromisoformat(value)
    except (TypeError, ValueError):
        raise ValueError(f"{key} must be a date such as 2026-11-30.") from None


def _answer(raw):
    if not isinstance(raw, dict) or set(raw) - ANSWER_KEYS:
        raise ValueError("An answer has an unknown key.")
    answer = {}
    for key, value in raw.items():
        if value is None:
            continue
        if key == "accept_matches":
            if not isinstance(value, bool):
                raise ValueError("accept_matches must be true or false.")
            answer[key] = value
        elif key == "account":
            answer[key] = accounts_file.text(value, "account").lower()
        elif key.startswith("period_"):
            answer[key] = _day(value, key)
        else:
            if not isinstance(value, str) or not re.fullmatch(
                r"-?\d+(\.\d\d?)?", value, re.ASCII
            ):
                raise ValueError(f"{key} must be an amount such as -12.34.")
            answer[key] = Decimal(value)
    start, end = answer.get("period_start"), answer.get("period_end")
    if start and end and start > end:
        raise ValueError("The period starts after it ends.")
    return answer


def read_input(path):
    """Return the unique dropped paths and the checked answer for each answered path."""
    data = json.loads(Path(path).expanduser().read_text(encoding="utf-8"))
    if not isinstance(data, dict) or set(data) - {"files", "answers"}:
        raise ValueError("The input takes only files and answers.")
    files, answers = data.get("files"), data.get("answers") or {}
    if not isinstance(files, list) or not all(isinstance(f, str) and f for f in files):
        raise ValueError("files must be a list of paths.")
    if not isinstance(answers, dict) or set(answers) - set(files):
        raise ValueError("Each answer must belong to a file in the list.")
    return list(dict.fromkeys(files)), {k: _answer(v) for k, v in answers.items()}


# --- recognition ---------------------------------------------------------------------------------


def _content(path):
    """Return the bytes of a dropped file. Refuse everything that is not a plain, small file."""
    if not path.is_absolute():
        raise ValueError("Supply the full path of this file.")
    try:
        info = path.lstat()
    except FileNotFoundError:
        raise ValueError("This file does not exist.") from None
    if stat.S_ISLNK(info.st_mode):
        raise ValueError("This is a link. Drop the original file.")
    if stat.S_ISDIR(info.st_mode):
        raise ValueError("This is a folder. Drop the files in it.")
    if not stat.S_ISREG(info.st_mode):
        raise ValueError("This is not a regular file.")
    if info.st_size > MAX_BYTES:
        raise ValueError(f"This file is over {MAX_BYTES // 1024**2} MB.")
    return path.read_bytes()


def _single(found):
    return next(iter(found)) if len(found) == 1 else None


def _issuer(text):
    lines = [line for line in text.split("\f")[0].splitlines() if line.strip()]
    for edge in (lines[:EDGE_LINES], lines[-EDGE_LINES:]):
        joined = "\n".join(edge)
        found = {n for n, p in ISSUERS.items() if re.search(p, joined, re.I)}
        if found:
            return _single(found)
    return None


def _document_type(text):
    found = [
        (match.start(), name)
        for pattern, name in DOCUMENT_TYPES.items()
        if (match := re.search(rf"\b{pattern}\b", text, re.I))
    ]
    return min(found)[1] if found else None


def _year(text):
    for pattern in YEARS:
        found = set(re.findall(pattern, text, re.I))
        if found:
            return _single(found)
    return None


def _recognize_document(item, text):
    item.institution = _issuer(text)
    kind, year = _document_type(text), _year(text)
    if not (item.institution and kind and year):
        missing = [
            label
            for label, value in (
                ("bank", item.institution),
                ("document type", kind),
                ("year", year),
            )
            if not value
        ]
        return item.end("unknown", f"Sjel cannot read the {' or '.join(missing)}.")
    item.kind = "statement" if kind == "account statement" else "document"
    item.period = date(int(year), 1, 1), date(int(year), 12, 31)
    item.title = f"{item.institution} {kind}"
    message = f"{item.institution} {kind} for {year}."
    if item.institution == "ING" and item.kind == "statement":
        message += " Drop the ING CSV to import the bookings."
    item.end("file", message)


def _recognize_pdf(item, path):
    try:
        text = trade_republic_pdf.read_pdf(path)
    except FileNotFoundError:
        raise ValueError(
            "Sjel needs pdftotext for PDFs. Install it with: brew install poppler"
        ) from None
    if not text.strip():
        return item.end("unknown", "This PDF holds no text. It may be a scan.")
    if amex_pdf.is_statement(text):
        item.institution, item.kind = "Amex", "statement"
        item.statement = amex_pdf.parse_statement(text)
        item.period = item.statement.start, item.statement.end
        item.title = "Amex statement"
        return item.end("file", "Amex statement. Drop the CSV to import the bookings.")
    if re.search(r"Trade Republic", text, re.I) and "UMSATZÜBERSICHT" in text:
        return _recognize_bookings(item, path, "statement")
    _recognize_document(item, text)


def _recognize_bookings(item, path, kind):
    item.kind = kind
    if kind == "transactions":
        text = _read_csv_text(path)
        source = detect_bank_source(text)
        if source in NOT_IMPORTED:
            item.institution, message = NOT_IMPORTED[source]
            item.kind = kind if item.institution else "unknown"
            return item.end("unknown", message)
        item.institution = INSTITUTIONS[source]
        if source == "ing":
            preamble = re.search(r"(?im)^\"?Konto(?:name)?\"?[;,](.*)$", text)
            item.other_account = bool(
                preamble and OTHER_ING_ACCOUNT.search(preamble.group(1))
            )
    else:
        item.institution = INSTITUTIONS["trade-republic"]
    rows, item.source = parse_bank_export(path)
    require_eur_rows(rows, RulesConfig())
    item.rows = rows
    item.title = item.institution + (
        " transactions" if kind == "transactions" else " account statement"
    )
    if statement := getattr(rows, "statement", None):
        item.values = {
            "period_start": date.fromisoformat(statement["period_start"]),
            "period_end": date.fromisoformat(statement["period_end"]),
            "opening_eur": statement["opening"],
            "closing_eur": statement["closing"],
        }
    elif ordered := balance_order(rows):
        item.values = {
            "period_start": ordered[0].txn_date,
            "period_end": ordered[-1].txn_date,
            "opening_eur": ordered[0].running_balance - ordered[0].amount,
            "closing_eur": ordered[-1].running_balance,
        }


def recognize(raw, scratch):
    """Read one dropped file. The parsers get a private copy, so the checks and the filed copy agree."""
    path = Path(raw)
    item = Item(raw, path.name)
    try:
        item.content = _content(path)
        pdf = item.content.startswith(b"%PDF")
        item.suffix = ".pdf" if pdf else ".csv"
        if not pdf and path.suffix.lower() not in (".csv", ".txt"):
            item.end("unknown", "Sjel reads CSV and PDF files.")
            return item
        copy = scratch / f"file{item.suffix}"
        copy.write_bytes(item.content)
        if pdf:
            _recognize_pdf(item, copy)
        else:
            _recognize_bookings(item, copy, "transactions")
    except PARSE_ERRORS as exc:
        item.end("failed", _sentence(exc))
    return item


def _sentence(exc):
    if isinstance(exc, OSError):
        return f"Sjel cannot read this file: {exc.strerror or 'unknown error'}."
    return str(exc) or "Sjel cannot read this file."


# --- checks ----------------------------------------------------------------------------------------


def _fits(item, statement):
    first, last = _span(item)
    return (
        statement.start <= first
        and last <= statement.end
        and statement.opening + sum(r.amount for r in item.rows) == statement.closing
    )


def _span(item):
    days = [r.txn_date for r in item.rows]
    return min(days), max(days)


def pair_amex(items):
    """Give each Amex CSV the balances of the one dropped statement that belongs to it."""
    exports = [i for i in items if i.source == "amex" and i.rows]
    statements = {i.statement for i in items if i.statement}
    for item in exports:
        first, last = _span(item)
        covering = {s for s in statements if s.start <= first and last <= s.end}
        fitting = {s for s in covering if _fits(item, s)}
        # A statement that fits another export says nothing about this one.
        free = {s for s in covering if not any(_fits(other, s) for other in exports)}
        if found := _single(fitting or free):
            item.statement = found
            item.values = {
                "period_start": found.start,
                "period_end": found.end,
                "opening_eur": found.opening,
                "closing_eur": found.closing,
            }


def _find_account(item, known, listed, existing, config):
    """Return the account that the evidence proves, or None. Evidence that disagrees proves nothing."""
    if item.source == "trade-republic":
        return TRADE_REPUBLIC
    candidates = {a for a in known if a.startswith(ACCOUNT_PREFIX[item.source])}
    if item.source == "ing":
        # accounts.toml names the ING accounts. Without it, only a ledger with no other bank is clear.
        own = listed.get("ing")
        candidates = own or candidates or {ING}
        if (
            (own or candidates == {ING})
            and len(candidates) == 1
            and not item.other_account
        ):
            return _single(candidates)
    found = set()
    if item.statement and item.statement.platinum and _fits(item, item.statement):
        found.add(AMEX_PLATINUM)
    start, opening = item.values.get("period_start"), item.values.get("opening_eur")
    for account in candidates:
        check = check_import(item.rows, item.source, account, existing, config, apply=False)  # fmt: skip
        before = [r for r in existing if r.account == account and start and r.txn_date < start]  # fmt: skip
        # The same bank references, or a statement that continues the balance of the account.
        if check.duplicate_id or (
            opening and before and sum(r.amount for r in before) == opening
        ):
            found.add(account)
    return _single(found)


def _plural(count, noun):
    return f"{count} {noun}" + ("" if count == 1 else "s")


def _missing(item):
    values = item.values
    questions = [] if item.account else ["account"]
    if not {"period_start", "period_end"} <= values.keys():
        questions.append("period")
    if not {"opening_eur", "closing_eur"} <= values.keys():
        questions.append("balances")
    return questions


ASK = {
    "account": "Which account is this?",
    "period": "Which dates does the statement cover?",
    "balances": "Which balances does the statement show before and after?",
    "matches": "Some bookings may be in the ledger already. Are these the same?",
}


def _ask(item, questions):
    item.questions = questions
    message = " ".join(ASK[q] for q in questions)
    if "balances" in questions and item.source == "amex":
        message += (
            " Enter card debt as a negative amount, or drop the statement PDF too."
        )
    item.end("needs", message)


def _failure(check):
    message = check.problems[0]
    if check.balance_check and not check.balance_check["matched"]:
        message += f" The difference is {check.balance_check['difference']} EUR."
    return message


def _before(account, existing, start, opening):
    """Return the IDs from before the period when they add up to the opening balance.

    Then the ledger is complete up to there, and no booking of the period can be one of those rows.
    """
    rows = [r for r in existing if r.account == account and r.txn_date < start]
    if not rows or sum(r.amount for r in rows) != opening:
        return set()
    return {r.source_id for r in rows}


def check_item(item, answer, names, listed, closed, existing, config):
    """Check one file with bookings against the ledger rows. Set its state and its new rows."""
    item.values |= {k: v for k, v in answer.items() if k in STATEMENT_KEYS}
    account = answer.get("account") or _find_account(
        item, set(names) | closed, listed, existing, config
    )
    if account and not account.startswith(ACCOUNT_PREFIX[item.source]):
        raise ValueError(f"{item.institution} bookings do not belong to this account.")
    if account and account not in names and account not in closed:
        raise ValueError("Choose an account from the list.")
    item.account = account
    item.new_count = len(item.rows)
    questions = _missing(item)
    item.period = _span(item)
    if "period" not in questions:
        item.period = item.values["period_start"], item.values["period_end"]
        if item.period[0] > item.period[1]:
            raise ValueError("The period starts after it ends.")
    if not account:
        return _ask(item, questions)

    def run(**options):
        values = {} if "period" in questions else {
            "period_start": item.period[0].isoformat(),
            "period_end": item.period[1].isoformat(),
        }  # fmt: skip
        if "balances" not in questions:
            values["opening_balance"] = item.values["opening_eur"]
            values["closing_balance"] = item.values["closing_eur"]
        return check_import(
            item.rows, item.source, account, existing, config, **values, **options
        )

    check = run(apply=False)
    distinct, proven = {}, set()
    if check.review and not questions:
        proven = _before(account, existing, item.period[0], item.values["opening_eur"])
        distinct = {
            i.ledger_row.source_id: "new"
            for i in check.review
            if set(i.candidates) <= proven
        }
        if distinct:
            check = run(apply=False, decisions=distinct)
    item.new_count = len(check.new)
    item.known_count = len(check.duplicate_id) + len(check.duplicate_exact)
    item.uncategorized_count = len(check.uncategorized)
    balance = check.balance_check
    if balance and not balance["matched"]:
        message = _failure(check)
        if item.statement:
            message += " The dropped statement may belong to another card."
        return item.end("failed", message)
    paired = set(check.suggested) == {i.ledger_row.source_id for i in check.review}
    if not check.new and paired:  # Nothing to write, so nothing to confirm.
        item.known_count += len(check.review)
        return item.end("known", "The ledger already has every booking of this file.")
    if account in closed:
        raise ValueError(
            "This account is closed in accounts.toml. Nothing was imported."
        )
    if check.problems:
        return item.end("failed", _failure(check))
    if check.review:
        if not paired:
            raise ValueError(
                f"{_plural(len(check.review), 'booking')} may be in the ledger already, but Sjel"
                " cannot pair them all. Compare them with finance ledger-import."
            )
        # With a proven opening balance, the check of the projected ledger also proves the closing
        # balance. The pairs have equal dates and amounts, so an answer could not change the result.
        proven = proven and not run(decisions=distinct | check.suggested).problems
        if not proven and not answer.get("accept_matches"):
            by_id = {r.source_id: r for r in existing}
            item.matches = [
                {
                    "date": i.row.txn_date.isoformat(),
                    "amount_eur": f"{i.row.amount:.2f}",
                    "incoming": i.ledger_row.description,
                    "existing": by_id[
                        check.suggested[i.ledger_row.source_id]
                    ].description,
                }
                for i in check.review
            ]
            questions.append("matches")
    if questions:
        return _ask(item, questions)

    check = run(decisions=distinct | check.suggested)
    item.new_count = len(check.new)
    item.known_count = len(check.duplicate_id) + len(check.duplicate_exact)
    item.uncategorized_count = len(check.uncategorized)
    if check.problems:
        return item.end("failed", _failure(check))
    if not check.new:
        return item.end("known", "The ledger already has every booking of this file.")
    item.new_rows = [i.ledger_row for i in check.new]
    message = f"{_plural(len(check.new), 'new booking')}."
    if gaps := check.continuity["gaps"]:
        spans = ", ".join(gap.removeprefix("missing ").replace("..", " to ") for gap in gaps)  # fmt: skip
        message += (
            f" The ledger has no bookings for {spans}. A statement may be missing."
        )
    item.end("ready", message)


# --- filing ---------------------------------------------------------------------------------------


def _month_name(item):
    start, end = item.period
    if (start.month, start.day, end.month, end.day) == (1, 1, 12, 31):
        years = dict.fromkeys((start.year, end.year))
        return " to ".join(str(year) for year in years)
    return " to ".join(dict.fromkeys((f"{start:%Y-%m}", f"{end:%Y-%m}")))


def _filed_already(finance, institution, content):
    """Return the first matching statement across both layouts."""
    for folder in statement_dirs(finance, institution):
        if not folder.is_dir():
            continue
        for path in sorted(folder.iterdir()):
            if (
                path.is_file()
                and not path.is_symlink()
                and path.stat().st_size == len(content)
                and path.read_bytes() == content
            ):
                return path
    return None


def choose_copy(item, finance, planned):
    """Set where the copy goes. Add it to `planned` when the folder does not hold it yet."""
    title = item.title
    if item.account == AMEX_PLATINUM:
        title = title.replace("Amex", IMPORT_ACCOUNTS[AMEX_PLATINUM], 1)
    folder = statement_dir(finance, item.institution)
    target = _filed_already(finance, item.institution, item.content) or next(
        (p for p, c in planned.items() if p.parent == folder and c == item.content),
        None,
    )
    held = target is not None
    number = 1
    while target is None:
        extra = f" {number}" if number > 1 else ""
        path = folder / f"{_month_name(item)} {title}{extra}{item.suffix}"
        if path not in planned and not os.path.lexists(path):
            target = path
            planned[path] = item.content
        number += 1
    item.file_to = f"Documents/Finance/{target.relative_to(finance).as_posix()}"
    if held and item.state == "file":
        item.end("known", "Documents already has this file.")


def _write(ledger_dir, existing, new_rows, planned, count):
    years = sorted({row.txn_date.year for row in new_rows})
    paths = [ledger_dir / f"{year:04d}.csv" for year in years] + list(planned)
    if not paths:
        return None
    label = f"Import of {_plural(count, 'file')} with {_plural(len(new_rows), 'new booking')}"
    with changes.recorded("import", label, paths) as change:
        if new_rows:
            apply_ledger_import(ledger_dir, new_rows, existing=existing)
        for path, content in planned.items():
            path.parent.mkdir(parents=True, exist_ok=True)
            with path.open("xb") as out:
                out.write(content)
    return change["id"]


# --- command --------------------------------------------------------------------------------------


def _account_names(accounts, existing, closed):
    """Return the open accounts that a file can go to with their names, and the accounts of each bank."""
    entries = []
    if accounts.is_file():
        config, _ = accounts_file.load(accounts)
        entries = [e for e in config["accounts"] if "ledger" in e]
    listed = {e["ledger"].lower(): e["name"] for e in entries}
    banks = {}
    for entry in entries:
        bank = entry.get("institution", "").strip().casefold()
        banks.setdefault(bank, set()).add(entry["ledger"].lower())
    prefixes = tuple(ACCOUNT_PREFIX.values())
    used = {r.account for r in existing} | set(listed)
    names = IMPORT_ACCOUNTS | {a: a for a in used if a.startswith(prefixes)}
    if ING not in used and any(a.startswith(ACCOUNT_PREFIX["ing"]) for a in used):
        del names[ING]  # The ledger has another name for the bank account.
    return {
        a: listed.get(a) or IMPORT_ACCOUNTS.get(a, name)
        for a, name in sorted(names.items())
        if a not in closed
    }, banks


def inbox(files, answers, ledger_dir, accounts, *, apply=False):
    if ledger_dir.is_file():
        raise ValueError("Use a directory for the yearly ledger.")
    existing = load_vault_ledger(ledger_dir)
    closed = accounts_file.closed_ledger_accounts(accounts)
    names, listed = _account_names(accounts, existing, closed)
    rules = ledger_dir / "rules.toml"
    config = load_rules_config(rules) if rules.is_file() else RulesConfig()

    with tempfile.TemporaryDirectory() as scratch:
        items = [recognize(raw, Path(scratch)) for raw in files]
    pair_amex(items)
    pool = list(existing)
    for item in sorted((i for i in items if i.rows), key=_span):
        try:
            check_item(
                item, answers.get(item.path, {}), names, listed, closed, pool, config
            )
            pool += item.new_rows
        except PARSE_ERRORS as exc:
            item.end("failed", _sentence(exc))
    for (
        item
    ) in items:  # A statement belongs to the card of the export it was paired with.
        if item.statement and not item.rows:
            cards = {
                i.account for i in items if i.rows and i.statement == item.statement
            }
            item.account = _single(cards)
            if cards:
                item.message = "Amex statement. Sjel checks the dropped CSV with it."

    planned = {}
    todo = [i for i in items if i.state in ("ready", "file")]
    for item in todo:
        choose_copy(item, records_dir(ledger_dir), planned)
    change_id = None
    if apply:
        done = [i for i in todo if i.state in ("ready", "file")]
        change_id = _write(
            ledger_dir, existing, pool[len(existing) :], planned, len(done)
        )
        for item in done:
            item.state = "imported" if item.state == "ready" else "filed"
    return {
        "accounts": [{"id": a, "name": name} for a, name in names.items()],
        "files": [item.report() for item in items],
        "change_id": change_id,
    }


def cmd_inbox(args):
    ledger_dir, accounts = accounts_file.paths(args)
    files, answers = read_input(args.input)
    report = inbox(files, answers, ledger_dir, accounts, apply=args.apply)
    if getattr(args, "json", False):
        print(json.dumps(report, indent=2, ensure_ascii=False))
        return 0
    for entry in report["files"]:
        print(f"[{entry['state']}] {entry['name']}: {entry['message']}")
        if entry["file_to"]:
            print(f"  copy: {entry['file_to']}")
    if report["change_id"]:
        print(f"Change: {report['change_id']}")
    return 0


def add_parser(sub, parents):
    p = sub.add_parser(
        "inbox",
        parents=parents,
        help="Recognize, check, import and file dropped bank CSVs and PDFs",
    )
    p.add_argument(
        "--input", required=True, help="JSON file with the dropped paths and answers"
    )
    p.add_argument(
        "--apply",
        action="store_true",
        help="Import each file that passes every check and file a copy in Documents",
    )
    p.add_argument(
        "--ledger-dir",
        help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
    )
    p.add_argument(
        "--accounts",
        help="Accounts file (default: accounts.toml in the ledger directory)",
    )
