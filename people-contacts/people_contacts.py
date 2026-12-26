#!/usr/bin/env python3
"""Transfer legacy contact details from Sjel to Contacts. Run locally, never through an agent."""

import argparse
import json
import os
import tempfile
import unicodedata
import urllib.error
import urllib.parse
import urllib.request
from pathlib import Path

STATE = Path.home() / ".local/state/sjel/people-contacts"
APP_FILE = Path.home() / ".config/sjel/web-url"
KEYS = ("phones", "emails", "birthday")


class NoRedirect(urllib.request.HTTPRedirectHandler):
    def redirect_request(self, *args):
        return None


def records(edits=None):
    url = urllib.parse.urlsplit(APP_FILE.read_text().strip())
    if url.scheme != "https" or not url.hostname or url.username is not None:
        raise SystemExit("Set the HTTPS address of Sjel in ~/.config/sjel/web-url.")
    req = urllib.request.Request(
        f"https://{url.netloc}/api/records/people",
        data=json.dumps({"edits": edits}).encode() if edits is not None else None,
        method="PATCH" if edits is not None else "GET",
        headers={"X-Sjel": "1", "Content-Type": "application/json"},
    )
    try:
        with urllib.request.build_opener(NoRedirect).open(req, timeout=30) as reply:
            data = json.load(reply)
    except urllib.error.HTTPError as error:
        error.close()
        raise SystemExit(
            f"Sjel returned HTTP {error.code}. Check the app and run a fresh preview."
        ) from None
    if edits is not None:
        return data
    if (
        data.get("kind") != "people"
        or data.get("schema") != 1
        or data.get("editable") is not True
    ):
        raise SystemExit("Expected app-owned people in format 1.")
    return data["records"]


def contact_fields(fields):
    values = {}
    for key in KEYS:
        value = fields.get(key)
        if value in (None, "", []):
            continue
        entries = [value] if key == "birthday" else value
        if not isinstance(entries, list) or not all(
            isinstance(s, str)
            and s.strip()
            and len(s.splitlines()) == 1
            and not s.endswith(("\n", "\r"))
            for s in entries
        ):
            raise SystemExit(f"Unexpected {key} format. Check the records locally.")
        values[key] = value
    return values


def vcard(name, fields):
    def esc(s):
        return s.replace("\\", "\\\\").replace(",", "\\,").replace(";", "\\;")

    parts = name.split()
    family, given = (parts[-1], " ".join(parts[:-1])) if len(parts) > 1 else (name, "")
    out = [
        "BEGIN:VCARD",
        "VERSION:3.0",
        f"FN:{esc(name)}",
        f"N:{esc(family)};{esc(given)};;;",
    ]
    out += [f"TEL;TYPE=CELL:{esc(p)}" for p in fields.get("phones", [])]
    out += [f"EMAIL;TYPE=INTERNET:{esc(e)}" for e in fields.get("emails", [])]
    if "birthday" in fields:
        out.append(f"BDAY:{esc(fields['birthday'])}")
    return "\r\n".join([*out, "END:VCARD"])


def save(name, text):
    with tempfile.NamedTemporaryFile(
        dir=STATE, mode="w", encoding="utf-8", delete=False
    ) as file:
        file.write(text)
    os.replace(file.name, STATE / name)


def export():
    cards, manifest = [], {}
    for person in records():
        values = contact_fields(person["fields"])
        if not values:
            continue
        name = unicodedata.normalize("NFC", person["name"])
        # match.swift removes the last three characters to get the display name.
        key = name + ".md"
        if key in manifest or not name.strip() or "\r" in name or "\n" in name:
            raise SystemExit(
                "Ambiguous or invalid name. Check People before exporting."
            )
        cards.append(vcard(name, values))
        manifest[key] = {"id": person["id"], **values}
    STATE.mkdir(mode=0o700, parents=True, exist_ok=True)
    STATE.chmod(0o700)
    save("people.vcf", "".join(card + "\r\n" for card in cards))
    save("exported.json", json.dumps(manifest, ensure_ascii=False, indent=1))
    print(f"{len(cards)} cards exported.")


def strip(confirm):
    manifest = json.loads((STATE / "exported.json").read_text())
    if any(not entry.get("id") for entry in manifest.values()):
        raise SystemExit(
            "This export predates Sjel records. Export again and verify the import first."
        )
    edits = []
    kept = 0
    for person in records():
        key = unicodedata.normalize("NFC", person["name"]) + ".md"
        done = manifest.get(key, {})
        current = contact_fields(person["fields"])
        drop = [
            k
            for k, v in current.items()
            if done.get("id") == person["id"] and done.get(k) == v
        ]
        kept += len(current) - len(drop)
        if drop:
            edits.append(
                {
                    "id": person["id"],
                    "revision": person["revision"],
                    "values": {"remove_contact_fields": drop},
                }
            )
    print(f"{len(edits)} records selected. Keeping {kept} new or changed fields.")
    if confirm and edits:
        result = records(edits)
        print(f"Changed {result['changed']} records. Undo batch: {result['batch']}")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("command", choices=["export", "strip"])
    parser.add_argument(
        "--confirm",
        action="store_true",
        help="Remove unchanged details after verifying every transfer in Contacts.",
    )
    args = parser.parse_args()
    try:
        if args.command == "export":
            export()
        else:
            strip(args.confirm)
    except (OSError, ValueError, KeyError, TypeError, AttributeError):
        raise SystemExit(
            "Check the app connection, record format and local export. Preview again before confirming."
        ) from None


if __name__ == "__main__":
    main()
