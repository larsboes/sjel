"""Locations shared by scan, triage, package maintenance and autopilot."""

import os
from pathlib import Path

DEFAULT_VAULT = Path(
    os.environ.get("SJEL_VAULT")
    or Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
)
SECURITY_PATH = "Areas/Digital/Security"
SECURITY_NOTES = DEFAULT_VAULT / SECURITY_PATH
DASHBOARD_LINK = f"[[{SECURITY_PATH}/Security|Security]]"


def report_folder(setting: Path) -> Path:
    """Keep other vaults isolated. Match SjelPaths.securityReports on the Mac."""
    if not os.environ.get("SJEL_VAULT"):
        try:
            path = setting.read_text(encoding="utf-8").strip()
        except (OSError, UnicodeError):
            path = ""
        if path.startswith("/") and "\n" not in path and "\r" not in path:
            return Path(path)
    return SECURITY_NOTES


DEFAULT_SECURITY_DIR = report_folder(Path.home() / ".config/sjel/security-reports")


def notes_for(reports: Path) -> Path:
    """An explicit output folder stays self-contained, including its verdicts."""
    return SECURITY_NOTES if reports == DEFAULT_SECURITY_DIR else reports


if __name__ == "__main__":
    print(DEFAULT_SECURITY_DIR)
