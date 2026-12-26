#!/usr/bin/env python3
"""Run the existing standard-library mail-rules preview."""

from pathlib import Path
import runpy


if __name__ == "__main__":
    rules = Path(__file__).resolve().parent / "src" / "mail_triage" / "rules.py"
    runpy.run_path(str(rules), run_name="__main__")
