"""Changes that an agent proposes and the owner accepts or rejects.

A proposal is a JSON file in `proposals` beside the ledger. It holds the operations of `edit apply`,
a reason, and the version of each file that the agent read. `accept` runs the operations through
`edit`, so the copy and the undo are the same as for a change by hand.
"""

import hashlib
import json
import re
import secrets
import sys
from datetime import date, datetime
from pathlib import Path

import accounts_file
import changes
from accounts_file import text
from edit import prepare
from guide import guide_file
from networth import net_worth
from policy import FILE as POLICY_FILE
from sale_plan import _fields

FORMAT = 1
FOLDER = "proposals"
GIVEN = {"reason", "by", "read", "changes"}
STORED = GIVEN | {"format", "at"}
NAME = re.compile(r"[A-Za-z0-9-]{1,64}")
MAX_BYTES = 256 * 1024
MAX_CHANGES = 100
NONE = "none"  # the version of a file that does not exist
CHANGED = (
    "{} changed after the agent read it. Reject this proposal and ask for a new one."
)


class Files:
    """The finance files that a proposal can read, by name."""

    def __init__(self, ledger_dir, accounts_path, guide_path):
        self.ledger_dir, self.accounts, self.guide = ledger_dir, accounts_path, guide_path  # fmt: skip
        self.folder = ledger_dir / FOLDER
        self.paths = {
            path.name: path
            for path in sorted(ledger_dir.glob("[0-9][0-9][0-9][0-9].csv"))
        }
        self.paths |= {
            "rules.toml": ledger_dir / "rules.toml",
            "accounts.toml": accounts_path,
            "guide.toml": guide_path,
            POLICY_FILE: accounts_path.parent / POLICY_FILE,
        }

    def version(self, name):
        content = changes._bytes(self.paths[name])
        return NONE if content is None else hashlib.sha256(content).hexdigest()[:16]

    def versions(self):
        return {name: self.version(name) for name in self.paths}

    def changed(self, read):
        """Return the first file that is not in the version that the agent read."""
        for name, version in read.items():
            if name not in self.paths or self.version(name) != version:
                return name
        return None

    def path(self, proposal_id):
        if not isinstance(proposal_id, str) or not NAME.fullmatch(proposal_id):
            raise ValueError("This is not the ID of a proposal.")
        path = self.folder / f"{proposal_id}.json"
        if path.is_symlink() or not path.is_file():
            raise ValueError("There is no such proposal. It may be accepted or rejected already.")  # fmt: skip
        return path


def _line(value, label, limit):
    value = text(value, label)
    if not value.replace("\n", " ").isprintable() or len(value) > limit:
        raise ValueError(f"{label} must be plain text of at most {limit} characters.")
    return value


def _check(data, fields):
    _fields(data, fields, fields, "Proposal")
    _line(data["reason"], "reason", 600)
    _line(data["by"], "by", 60)
    read = data["read"]
    if (
        not isinstance(read, dict)
        or not read
        or not all(isinstance(version, str) for version in read.values())
    ):
        raise ValueError("read must map each file you read to its version.")
    if isinstance(data["changes"], list) and len(data["changes"]) > MAX_CHANGES:
        raise ValueError(f"Propose at most {MAX_CHANGES} changes at once.")
    return data


def _json(content):
    if len(content) > MAX_BYTES:
        raise ValueError("The proposal file is too large.")
    try:
        return json.loads(content)
    except ValueError:
        raise ValueError("The proposal file is not valid JSON.") from None


def _prepare(data, files, today):
    """Run the changes in memory, on exactly the versions that the agent read."""
    if name := files.changed(data["read"]):
        raise ValueError(CHANGED.format(name))
    batch = prepare(data["changes"], files.ledger_dir, files.accounts, files.guide, today)  # fmt: skip
    for path in batch.touched():
        if path.name not in data["read"]:
            raise ValueError(f"The change also touches {path.name}. Read it and add its version to read.")  # fmt: skip
    # The batch read the files after the first check.
    if name := files.changed(data["read"]):
        raise ValueError(CHANGED.format(name))
    return batch


def _holdings(files, today):
    try:
        found = net_worth(files.accounts, files.ledger_dir, today, detail=True)
    except (OSError, ValueError, ArithmeticError):
        return None
    return {row["isin"]: row["name"] for row in found["positions"]}


def _preview(batch, files, today):
    rows = [dict(row) for row in batch.preview]
    if any("isin" in row for row in rows):
        names = _holdings(files, today)
        for row in rows:
            if isin := row.pop("isin", None):
                held = names is None or isin in names
                name = (names or {}).get(isin, isin)
                row["label"] = f"{name}{'' if held else ' (not held)'}: {row['label'].lower()}"  # fmt: skip
    return rows


def describe(proposal_id, files, today):
    """Return what the owner needs to decide. A proposal that no longer fits has no preview."""
    content = files.path(proposal_id).read_bytes()
    report = {
        "id": proposal_id,
        "seen": hashlib.sha256(content).hexdigest(),
        "state": "broken",
        "title": "Unreadable proposal",
        "reason": None,
        "by": None,
        "at": None,
        "problem": None,
        "preview": [],
    }
    try:
        data = _check(_json(content), STORED)
        if data["format"] != FORMAT:
            raise ValueError("This proposal has a format that Sjel does not know.")
        report |= {key: data[key] for key in ("reason", "by", "at")}
        report["title"] = "Proposed change"
        if name := files.changed(data["read"]):
            return report | {"state": "outdated", "problem": CHANGED.format(name)}
        batch = _prepare(data, files, today)
        return report | {
            "state": "waiting",
            "title": batch.summary(),
            "preview": _preview(batch, files, today),
        }
    except (ValueError, ArithmeticError) as exc:
        return report | {"problem": str(exc)}


def listing(files, today):
    """The oldest proposal first."""
    paths = sorted(files.folder.glob("*.json")) if files.folder.is_dir() else []
    return {
        "proposals": [
            describe(path.stem, files, today)
            for path in paths
            if NAME.fullmatch(path.stem) and path.is_file() and not path.is_symlink()
        ]
    }


def propose(data, files, today):
    """Check a proposal and keep it for the owner. It changes no finance file."""
    batch = _prepare(_check(data, GIVEN), files, today)
    if not batch.touched():
        raise ValueError("The files already hold these values.")
    now = datetime.now().astimezone()
    stored = {"format": FORMAT, "at": now.isoformat(timespec="seconds"), **data}
    proposal_id = f"{now:%Y-%m-%dT%H%M%S}-{secrets.token_hex(3)}"
    files.folder.mkdir(mode=0o700, exist_ok=True)
    path = files.folder / f"{proposal_id}.json"
    part = path.with_suffix(".part")
    part.write_text(json.dumps(stored, ensure_ascii=False, indent=1), encoding="utf-8")
    part.replace(path)
    return describe(proposal_id, files, today)


def _seen(path, seen):
    content = path.read_bytes()
    if seen != hashlib.sha256(content).hexdigest():
        raise ValueError("The proposal changed after you saw it. Look at it again.")
    return content


def accept(proposal_id, seen, files, today):
    """Save the change through `edit` and use the proposal up. `edit undo` brings both back."""
    path = files.path(proposal_id)
    data = _check(_json(_seen(path, seen)), STORED)
    if data["format"] != FORMAT:
        raise ValueError("This proposal has a format that Sjel does not know.")
    return _prepare(data, files, today).write("proposal", path)


def reject(proposal_id, files):
    path = files.path(proposal_id)
    with changes.recorded("proposal", "Reject a proposal", [path]) as change:
        path.unlink()
    return {"change_id": change["id"]}


# --- Command -------------------------------------------------------------------------------


def add_parser(sub, parents):
    p_propose = sub.add_parser(
        "propose",
        parents=parents,
        help="Propose a change for the owner to accept. Changes no finance file",
    )
    p_propose.add_argument(
        "--input",
        required=True,
        help="JSON file with by, reason, read and changes",
    )
    parser = sub.add_parser(
        "proposals", help="List, preview, accept or reject the proposed changes"
    )
    actions = parser.add_subparsers(dest="proposals_command", required=True)
    p_list = actions.add_parser(
        "list", parents=parents, help="List the proposals with their preview"
    )
    p_versions = actions.add_parser(
        "versions",
        parents=parents,
        help="Print the version of each finance file. Do this before you read them",
    )
    p_accept = actions.add_parser(
        "accept",
        parents=parents,
        help="Save a proposed change. Only the owner does this, never an agent",
    )
    p_reject = actions.add_parser(
        "reject", parents=parents, help="Remove a proposal. edit undo brings it back"
    )
    for command in (p_accept, p_reject):
        command.add_argument("proposal_id", help="ID from proposals list")
    p_accept.add_argument(
        "--seen",
        help="The `seen` value of the preview that the owner saw (default: ask in the terminal)",
    )
    for command in (p_propose, p_list, p_versions, p_accept, p_reject):
        command.add_argument(
            "--ledger-dir",
            help="Ledger directory holding YYYY.csv (default: $SJEL_FINANCE_DATA, else the Sjel data folder)",
        )
        command.add_argument(
            "--accounts",
            help="Accounts file (default: accounts.toml in the ledger directory)",
        )
        command.add_argument(
            "--guide", help="Rules file (default: guide.toml beside the accounts file)"
        )


def _files(args):
    ledger_dir, accounts = accounts_file.paths(args)
    return Files(ledger_dir, accounts, guide_file(args, accounts))


def _text(entry):
    def side(row, key):
        return "none" if row[key] is None else row[key]

    lines = [f"{entry['id']}  {entry['title']}"]
    if entry["by"]:
        lines.append(f"  {entry['by']}: {entry['reason']}")
    for row in entry["preview"]:
        count = f" ({row['count']} payments)" if row.get("count", 1) > 1 else ""
        lines.append(f"  {row['label']}: {side(row, 'before')} -> {side(row, 'after')}{count}")  # fmt: skip
    if entry["problem"]:
        lines.append(f"  {entry['problem']}")
    return "\n".join(lines)


def _ask(entry):
    """The owner decides at the terminal, after the preview."""
    if not (sys.stdin.isatty() and sys.stdout.isatty()):
        raise ValueError("Only the owner accepts a proposal, in Sjel or in a terminal.")
    print(_text(entry))
    if entry["state"] != "waiting":
        raise ValueError("This proposal cannot be accepted.")
    if input("Save this change? [y/N] ").strip().lower() != "y":
        raise ValueError("Nothing was saved.")
    return entry["seen"]


def _print(args, report, words):
    as_json = getattr(args, "json", False)
    print(json.dumps(report, indent=2, ensure_ascii=False) if as_json else words)
    return 0


def cmd_propose(args):
    files = _files(args)
    path = Path(args.input).expanduser()
    report = propose(_json(path.read_bytes()), files, date.today())
    return _print(args, report, "Waiting for the owner:\n" + _text(report))


def cmd_proposals(args):
    files, today = _files(args), date.today()
    if args.proposals_command == "list":
        report = listing(files, today)
        found = "\n".join(_text(entry) for entry in report["proposals"])
        return _print(args, report, found or "No proposals.")
    if args.proposals_command == "versions":
        report = files.versions()
        words = "\n".join(f"{version:16}  {name}" for name, version in report.items())
        return _print(args, report, words)
    if args.proposals_command == "reject":
        report = reject(args.proposal_id, files)
        return _print(args, report, f"Rejected. Change: {report['change_id']}")
    seen = args.seen or _ask(describe(args.proposal_id, files, today))
    report = accept(args.proposal_id, seen, files, today)
    return _print(args, report, f"Saved. Change: {report['change_id']}")
