"""Collect new Scalable statements through the signed-in Safari mailbox. Keep PDFs local."""

import fcntl
import getpass
import hashlib
import json
import os
import re
import shutil
import subprocess
import sys
import tempfile
import time
from datetime import date, datetime, timedelta
from pathlib import Path
from uuid import uuid4

from inbox import _content, _filed_already
from ledger_store import default_ledger_dir, records_dir
from price_history import archive

SETTING = Path.home() / ".config/sjel/finance-statements"
MAILBOX = "https://de.scalable.capital/cockpit/mailbox"
DOWNLOADS = Path.home() / "Downloads"
BATCH = 5
MONTHS = "jan feb mär apr mai jun jul aug sep okt nov dez".split()
ISSUERS = {"Scalable Capital": "Scalable", "Baader Bank": "Baader"}
TITLES = {
    "Monatlicher Kontoauszug": "Kontoauszug",
    "Kontoauszug": "Kontoauszug",
    "Rechnungsabschluss": "Rechnungsabschluss",
    "Steuerbescheinigung": "Steuerbescheinigung",
    "Steuerdaten": "Steuerdaten",
    "Steuerausgleichsrechnung": "Steuerausgleichsrechnung",
    "Zinsabrechnung": "Zinsabrechnung",
    "Depotauszug": "Depotauszug",
    "Einlieferung Auslieferung": "Depotübertrag",
    "Einlieferungsbeleg": "Depoteinlieferung",
    "Quellensteuertopfübertrag": "Quellensteuertopfübertrag",
    "Aktienverlusttopfübertrag": "Aktienverlusttopfübertrag",
    "Wertpapierereignisse": "Wertpapierereignisse",
}
ERRORS = (
    OSError,
    ValueError,
    TypeError,
    KeyError,
    AttributeError,
    subprocess.SubprocessError,
)


def enabled(ledger):
    return (
        not os.getenv("SJEL_FINANCE_DATA")
        and not os.getenv("SJEL_VAULT")
        and ledger.resolve() == default_ledger_dir().resolve()
        and SETTING.is_file()
    )


def state_path(ledger):
    return archive(ledger) / "statements.json"


def originals(ledger):
    return records_dir(ledger).glob("[0-9][0-9][0-9][0-9]/Statements/Scalable/*.pdf")


def statement_summary(ledger):
    """Expose dates and counts only. Avoid reading PDF contents on ordinary uploads."""
    status = {}
    state = "off"
    count = 0
    latest = None
    try:
        for path in originals(ledger):
            if path.is_symlink() or not path.is_file():
                continue
            count += 1
            try:
                issued = date.fromisoformat(path.name[:10]).isoformat()
            except ValueError:
                continue
            latest = max(latest or issued, issued)
        if enabled(ledger):
            state = "waiting"
            if state_path(ledger).exists():
                data = json.loads(state_path(ledger).read_text())
                for key in ("attempt", "checked"):
                    if data.get(key):
                        status[key] = date.fromisoformat(data[key]).isoformat()
                state = data["state"]
                if state not in ("saved", "safari", "login", "more", "check"):
                    state = "check"
    except ERRORS:
        state = "check"
    return {
        "count": count,
        "latest": latest,
        "state": state,
        "attempt": status.get("attempt"),
        "checked": status.get("checked"),
    }


def delivery_day(label):
    day, month, year = label.lower().replace(".", "").split()
    if month == "mrz":
        month = "mär"
    return date(int(year), MONTHS.index(month[:3]) + 1, int(day))


def document(row):
    sender, account, title, _ = row
    if sender not in ISSUERS or account not in ("Broker", "Sonstiges"):
        return None
    title = re.sub(r" (?:\(Korrektur\)|\d{4})$", "", title)
    if title.startswith("Steuerdaten Ihres ehemaligen Baader"):
        title = "Steuerdaten"
    if title in TITLES:
        return ISSUERS[sender], TITLES[title]
    if re.search(
        r"auszug|abschluss|bescheinigung|steuerdaten|zinsabrechnung", title, re.I
    ):
        raise ValueError("Check the new mailbox statement type.")
    return None


def recipient_hash(line):
    return hashlib.sha256(" ".join(line.casefold().split()).encode()).hexdigest()


def configure(today):
    if (
        not sys.stdin.isatty()
        or os.getenv("SJEL_FINANCE_DATA")
        or os.getenv("SJEL_VAULT")
    ):
        raise ValueError("Use the default finance folder in your own terminal.")
    if SETTING.exists():
        raise ValueError(
            "Move the existing finance-statements setting before changing it."
        )
    name = getpass.getpass("Recipient as printed on the Scalable statement: ").strip()
    if len(name) < 3 or not any(c.isalpha() for c in name):
        raise ValueError("Check the recipient name.")
    SETTING.parent.mkdir(mode=0o700, parents=True, exist_ok=True)
    with os.fdopen(
        os.open(SETTING, os.O_CREAT | os.O_EXCL | os.O_WRONLY, 0o600), "w"
    ) as out:
        json.dump({"since": today.isoformat(), "recipient": recipient_hash(name)}, out)


def issue_date(text, recipient, delivered, issuer, title):
    # The addressee is in the left column. A statement can have a later delivery date.
    names = {
        recipient_hash(re.split(r"\s{2,}", line.strip())[0])
        for line in text.splitlines()[:25]
        if line.strip()
    }
    company = "Scalable Capital" if issuer == "Scalable" else "Baader Bank"
    if (
        recipient not in names
        or company not in text
        or title.casefold() not in text.casefold()
    ):
        raise ValueError("Check statement recipient, issuer and type.")
    match = re.search(r"\b\d\d\.\d\d\.\d{4}\b", text)
    if not match:
        raise ValueError("Missing issue date.")
    issued = datetime.strptime(match[0], "%d.%m.%Y").date()
    if not 0 <= (delivered - issued).days <= 31:
        raise ValueError("Check statement date.")
    return issued


def file_pdf(ledger, content, issued, issuer, title):
    root = records_dir(ledger)
    folder = root / str(issued.year) / "Statements/Scalable"
    if not folder.resolve().is_relative_to(root.resolve()):
        raise ValueError("Check statement destination.")
    if any(
        _filed_already(existing, content)
        for existing in root.glob("[0-9][0-9][0-9][0-9]/Statements/Scalable")
    ):
        return
    folder.mkdir(mode=0o700, parents=True, exist_ok=True)
    name = f"{issued} {issuer} {title}"
    target = folder / f"{name}.pdf"
    if os.path.lexists(target):
        target = folder / f"{name} {hashlib.sha256(content).hexdigest()[:12]}.pdf"
    # Publish only a complete file and never replace a concurrent import.
    with tempfile.NamedTemporaryFile(dir=folder) as temp:
        temp.write(content)
        temp.flush()
        os.link(temp.name, target)


def downloaded(before, ledger, recipient, delivered, kind):
    until = time.monotonic() + 15
    while time.monotonic() < until:
        candidates = [
            p
            for p in DOWNLOADS.iterdir()
            if p not in before and p.suffix.lower() == ".pdf"
        ]
        if len(candidates) > 1:
            raise ValueError("Ambiguous download.")
        if candidates:
            content = _content(candidates[0])
            if content.startswith(b"%PDF-") and b"%%EOF" in content[-1024:]:
                result = subprocess.run(
                    ["pdftotext", "-layout", "-f", "1", "-l", "1", "-", "-"],
                    input=content,
                    capture_output=True,
                    timeout=8,
                    check=True,
                )
                issued = issue_date(result.stdout.decode(), recipient, delivered, *kind)
                file_pdf(ledger, content, issued, *kind)
                return
        time.sleep(0.35)
    raise ValueError("Check Safari downloads.")


# Read only the visible mailbox columns. Recheck the origin and row on every click.
PAGE = """
(() => {
    if (location.origin !== 'https://de.scalable.capital' ||
        location.pathname.replace(/\\/$/, '') !== '/cockpit/mailbox') return {login: true};
    const lists = [...document.querySelectorAll('[role=list]')];
    const items = lists.filter(el => el.children.length === 8);
    const rows = items.map(el => [2,3,4,5].map(i => el.children[i].innerText.trim()));
    const pane = lists[1]?.firstElementChild;
    const action = ACTION;
    if (action === 'read') return {rows};
    if (action === 'next') {
        if (!pane || pane.scrollHeight <= pane.clientHeight) return {moved: false};
        const before = pane.scrollTop;
        pane.scrollTop += Math.min(300, pane.clientHeight / 2);
        return {moved: pane.scrollTop > before};
    }
    const matches = items.filter((_, i) => JSON.stringify(rows[i]) === JSON.stringify(action));
    if (matches.length !== 1) return {clicked: false};
    const icon = matches[0].querySelector('[data-testid=icon-download]');
    if (!icon) return {clicked: false};
    icon.dispatchEvent(new MouseEvent('click', {bubbles:true, cancelable:true}));
    return {clicked: true};
})()
"""


def collect(ledger, today, start, recipient, status, save, page):
    """Scan newest first. Only advance the watermark after crossing the previous one."""
    done = status.setdefault("done", {})
    boundary = max(
        start,
        date.fromisoformat(status.get("checked", start.isoformat()))
        - timedelta(days=7),
    )
    remaining = BATCH
    previous = None
    until = time.monotonic() + 75
    while time.monotonic() < until:
        result = page("read")
        if result.get("login"):
            return "login"
        rows = result["rows"]
        if not rows or rows == previous:
            time.sleep(0.4)
            continue
        dates = [delivery_day(row[3]) for row in rows]
        if dates != sorted(dates, reverse=True) or dates[0] > today:
            return "check"
        if previous is not None and not any(row in previous for row in rows):
            return "check"
        for row, delivered in zip(rows, dates):
            if delivered < boundary:
                status["checked"] = today.isoformat()
                status["done"] = {
                    key: day for key, day in done.items() if day >= boundary.isoformat()
                }
                return "saved"
            kind = document(row)
            if not kind:
                continue
            key = hashlib.sha256(json.dumps(row).encode()).hexdigest()
            if rows.count(row) != 1:
                return "check"
            if key in done:
                continue
            if remaining == 0:
                return "more"
            before = set(DOWNLOADS.iterdir())
            # Never repeat a click with an unknown outcome after a crash or timeout.
            status["pending"] = key
            save()
            if not page(row).get("clicked"):
                return "check"
            downloaded(before, ledger, recipient, delivered, kind)
            done[key] = delivered.isoformat()
            del status["pending"]
            save()
            remaining -= 1
        if not page("next").get("moved"):
            return "check"
        previous = rows
    return "check"


def mailbox(ledger, today, start, recipient, status, save):
    binary = shutil.which("interceptor") or "/usr/local/bin/interceptor"
    group = "sjel-statements-" + uuid4().hex[:12]

    def run(*args):
        return subprocess.run(
            [binary, "--context", "safari", "--group", group, *args],
            capture_output=True,
            text=True,
            timeout=14,
            check=True,
        ).stdout

    try:
        try:
            opened = run("open", MAILBOX, "--no-reuse", "--tree-format", "compact")
        except (OSError, subprocess.SubprocessError):
            return "safari"
        tab = re.search(r"\bTab: (\d+)", opened)
        if not tab:
            return "check"

        def page(action):
            return json.loads(
                run("eval", "--tab", tab[1], PAGE.replace("ACTION", json.dumps(action)))
            )

        return collect(ledger, today, start, recipient, status, save, page)
    finally:
        try:
            run("group", "close")
        except (OSError, subprocess.SubprocessError):
            pass


def sync_statements(ledger, now, write, *, retry=False):
    if not enabled(ledger):
        return "off"
    path = state_path(ledger)
    today = now.date()
    try:
        path.parent.mkdir(mode=0o700, exist_ok=True, parents=True)
        with (path.parent / ".statements.lock").open("a") as lock:
            fcntl.flock(lock, fcntl.LOCK_EX | fcntl.LOCK_NB)
            status = json.loads(path.read_text()) if path.exists() else {}
            if retry:
                status.pop("pending", None)
            else:
                if status.get("pending"):
                    return "check"
                if (
                    status.get("checked") == today.isoformat()
                    and status.get("state") == "saved"
                ):
                    return "saved"
                if status.get("attempt") == today.isoformat() and status.get(
                    "state"
                ) in ("check", "login"):
                    return status["state"]

            def save():
                write(path, json.dumps(status))

            status.update(attempt=today.isoformat(), state="check")
            save()
            setting = json.loads(SETTING.read_text())
            start = date.fromisoformat(setting["since"])
            recipient = setting["recipient"]
            if start > today or not re.fullmatch("[0-9a-f]{64}", recipient):
                return "check"
            status["state"] = mailbox(ledger, today, start, recipient, status, save)
            save()
            return status["state"]
    except ERRORS:
        return "check"
