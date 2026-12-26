"""Locations shared by scan, triage, package maintenance and autopilot."""

import os
from pathlib import Path

DEFAULT_VAULT = Path(
    os.environ.get("SJEL_VAULT")
    or Path.home() / "Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault"
)
SECURITY_PATH = "Areas/Digital/Security"
DEFAULT_SECURITY_DIR = DEFAULT_VAULT / SECURITY_PATH
DASHBOARD_LINK = f"[[{SECURITY_PATH}/Security|Security]]"
