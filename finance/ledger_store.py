"""Strict yearly CSV storage for local, cooperating writers."""

import csv
import fcntl
import io
import os
import re
import tempfile
from collections import defaultdict
from contextlib import contextmanager, ExitStack
from dataclasses import dataclass
from datetime import date
from decimal import Decimal
from pathlib import Path

LEDGER_CSV_COLUMNS = (
    "date",
    "description",
    "account",
    "amount",
    "currency",
    "category",
    "source_id",
)


@dataclass(frozen=True)
class LedgerRow:
    txn_date: date
    description: str
    account: str
    amount: Decimal
    currency: str
    category: str
    source_id: str


MAIN_VAULT = Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"


def _vault() -> Path:
    override = os.environ.get("SJEL_VAULT")
    return Path(override).expanduser() if override else MAIN_VAULT


def default_ledger_dir() -> Path:
    """The home of the yearly CSV files and the finance settings."""
    override = os.environ.get("SJEL_FINANCE_DATA")
    if override:
        return Path(override).expanduser()
    if _vault().resolve() != MAIN_VAULT.resolve():
        # A test vault must not write into the real ledger.
        raise ValueError("Set SJEL_FINANCE_DATA together with SJEL_VAULT.")
    return Path.home() / "Library/Application Support/Sjel/Finance"


def _is_default(ledger_dir: Path) -> bool:
    try:
        return ledger_dir.resolve() == default_ledger_dir().resolve()
    except ValueError:
        return False


def records_dir(ledger_dir: Path) -> Path:
    """The folder with the original statements. A separate ledger keeps them beside it."""
    if not _is_default(ledger_dir):
        return ledger_dir.parent
    override = os.environ.get("SJEL_DOCUMENTS")
    if override:
        return Path(override).expanduser() / "Finance"
    if os.environ.get("SJEL_FINANCE_DATA"):
        # A test must not read or write the real statements.
        return ledger_dir / "Statements and exports"
    return Path.home() / "Documents/Finance"


def statement_dir(finance: Path, institution: str) -> Path:
    """New copies use the institution folder. The filename carries the period."""
    return finance / "Statements" / institution


def statement_dirs(finance: Path, institution: str):
    """Look in the current folder first, then in earlier year folders."""
    yield statement_dir(finance, institution)
    for year in sorted(finance.glob("[0-9][0-9][0-9][0-9]")):
        yield statement_dir(year, institution)


def note_path(ledger_dir: Path) -> Path:
    """The note with the statement dashboard."""
    main = _is_default(ledger_dir)
    return (_vault() / "Areas/Finance/Ledger" if main else ledger_dir) / "Ledger.md"


def _files(path):
    if path.is_file():
        return [path]
    if not path.exists():
        return []
    return sorted(p for p in path.iterdir() if re.fullmatch(r"[0-9]{4}\.csv", p.name))


def load_vault_ledger(ledger_path: Path) -> list[LedgerRow]:
    rows = []
    ids = set()
    for path in _files(ledger_path):
        if path.is_symlink() or not path.is_file():
            raise ValueError(f"Expected a regular ledger file: {path.name}")
        with path.open(encoding="utf-8-sig", newline="") as stream:
            reader = csv.reader(stream, strict=True)
            if tuple(next(reader, [])) != LEDGER_CSV_COLUMNS:
                raise ValueError(f"Unexpected ledger header in {path.name}")
            for fields in reader:
                where = f"{path.name}:{reader.line_num}"
                if len(fields) != len(LEDGER_CSV_COLUMNS) or not all(
                    v.strip() for v in fields
                ):
                    raise ValueError(f"Incomplete ledger row at {where}")
                day, desc, account, amount, currency, category, source_id = fields
                when = date.fromisoformat(day)
                value = Decimal(amount)
                if (
                    not value.is_finite()
                    or value != value.quantize(Decimal("0.01"))
                    or (path.stem.isdigit() and when.year != int(path.stem))
                ):
                    raise ValueError(f"Invalid year or amount at {where}")
                if source_id in ids or source_id.strip() != source_id:
                    raise ValueError(f"Invalid or repeated source ID at {where}")
                ids.add(source_id)
                rows.append(
                    LedgerRow(
                        when,
                        desc,
                        account.lower(),
                        value,
                        currency.upper(),
                        category.lower(),
                        source_id,
                    )
                )
    return rows


@contextmanager
def _staged(path, content):
    with tempfile.NamedTemporaryFile(dir=path.parent, delete=False) as out:
        tmp = Path(out.name)
        try:
            out.write(content)
            out.flush()
            os.fsync(out.fileno())
            out.close()
            yield tmp
        finally:
            tmp.unlink(missing_ok=True)


def replace_files(changes):
    """Stage every file first. Restore earlier files on a failed rename."""
    with ExitStack() as stack:
        prepared = {}
        for path, (before, after) in changes.items():
            if path.is_symlink():
                raise ValueError(f"Refusing a symbolic link: {path.name}")
            new = stack.enter_context(_staged(path, after))
            backup = (
                stack.enter_context(_staged(path, before))
                if before is not None
                else None
            )
            prepared[path] = new, backup
        written = []
        try:
            for path, (new, _) in prepared.items():
                current = path.read_bytes() if path.exists() else None
                if current != changes[path][0]:
                    raise ValueError(f"{path.name} changed. Preview again.")
                os.replace(new, path)
                written.append(path)
        except BaseException as err:
            for path in reversed(written):
                if path.read_bytes() != changes[path][1]:
                    raise RuntimeError(
                        f"Concurrent edit during rollback: {path.name}"
                    ) from err
                backup = prepared[path][1]
                if backup is None:
                    path.unlink()
                else:
                    os.replace(backup, path)
            raise


def save_years(directory, existing, years):
    """Serialize local writers and reject a stale preview."""
    directory.mkdir(parents=True, exist_ok=True)
    fd = os.open(directory, os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
        changes = {}
        for year, rows in years.items():
            path = directory / f"{year:04d}.csv"
            before = path.read_bytes() if path.exists() else None
            out = io.StringIO(newline="")
            writer = csv.writer(out, lineterminator="\n")
            writer.writerow(LEDGER_CSV_COLUMNS)
            for r in rows:
                writer.writerow(
                    [
                        r.txn_date.isoformat(),
                        r.description,
                        r.account,
                        f"{r.amount:.2f}",
                        r.currency,
                        r.category,
                        r.source_id,
                    ]
                )
            changes[path] = before, out.getvalue().encode()
        if existing != load_vault_ledger(directory):
            raise ValueError("The ledger changed. Preview again.")
        replace_files(changes)
    finally:
        os.close(fd)


def apply_ledger_import(ledger_dir: Path, new_rows, *, existing=None):
    if existing is None:
        existing = load_vault_ledger(ledger_dir)
    ids = {r.source_id for r in existing}
    years = defaultdict(list)
    for row in new_rows:
        if not row.source_id or row.source_id in ids:
            raise ValueError("Missing or repeated source ID. No rows written.")
        ids.add(row.source_id)
        years[row.txn_date.year].append(row)
    counts = {year: len(rows) for year, rows in years.items()}
    for row in existing:
        if row.txn_date.year in years:
            years[row.txn_date.year].append(row)
    for rows in years.values():
        rows.sort(key=lambda r: (r.txn_date, r.source_id))
    if years:
        save_years(ledger_dir, existing, years)
    return counts
