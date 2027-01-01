"""Every person, place and trip here is invented."""

import contextlib
import io
import json
import os
import re
import stat
import subprocess
import sys
import tempfile
import unittest
from pathlib import Path
from unittest import mock

import records_export

SAMPLE = Path(__file__).parent / "sample.json"
LAMP = "00000000-0000-4000-8000-000000000001"
DAY = "Atlas/Events/Trips/Lumen Bay/Days/2030-05-0"
NOTES = {
    "Atlas/Items/Items.md": "---\ntype: moc\n---\n",
    "Atlas/Items/Prüflampe.md": f"""---
type: item
categories:
  - "[[Items]]"
sjel_id: {LAMP}
status: owned
price_eur: 19.99
quantity: 2
purchased_at: 2030-01-02
quick_dry: true
sku: 0042
brand:
tags: []
trips:
  - "[[Lumen Bay]]"
cover: [[lamp.jpg]]
---
# Prüflampe

A gift from [[Mira Example|Mira]].

![[lamp.jpg]]
""",
    "Atlas/Items/Assets/lamp.jpg": "",
    "Atlas/Places/Harbour Museum.md": """---
type: place
kind: museum
coordinates: ["10.5", "-20.25"]
trips: ["[[Lumen Bay]]"]
---
Closed on Monday.
""",
    "Atlas/Places/Pier Hotel.md": """---
type: place
kind: hotel
trips: ["[[Lumen Bay]]"]
---
""",
    "Atlas/Places/Old Lighthouse.md": """---
type: place
kind: sight
trips: ["[[Atlas/Events/Trips/Lumen Bay/Lumen Bay|Lumen Bay]]"]
---
""",
    "Atlas/People/Mira Example.md": """---
type: person
summary: ""
relation: friend
last_contact: 2030-02
---
# Mira Example

## Gift ideas

- A better [[Prüflampe]]
""",
    "Atlas/Events/Trips/Lumen Bay/Lumen Bay.md": """---
type: event
kind: trip
title: Lumen Bay in May
date_start: 2030-05-01
date_end: 2030-05-03
people:
  - "[[Mira Example]]"
status: planned
---
| Stay |
|---|
| [[Pier Hotel\\|Hotel]] |
""",
    DAY + "1 Lumen Bay - Harbour.md": """---
type: note
day: 1
date: 2030-05-01
summary: Arrival
---
- **10:30** · [[Harbour Museum]]
- **13:00** · [[Old Lighthouse|Lighthouse]], then [[harbour museum]] again
- **20:00** · [[Pier Hotel]]

![[Old Lighthouse]] · [[Lumen Bay|Trip]]
""",
    DAY + "2 Lumen Bay.md": "---\ntype: note\nday: 2\n---\nFree day. [[Lumen Bay]]\n",
}


class RecordsExportTests(unittest.TestCase):
    def setUp(self):
        temp = tempfile.TemporaryDirectory()
        self.addCleanup(temp.cleanup)
        self.home = Path(temp.name).resolve()
        self.vault = self.home / "vault"
        for path, text in NOTES.items():
            self.write(path, text)
        self.out = self.home / "bundle.json"
        self.details = self.home / "details.json"

    def write(self, path, text):
        file = self.vault / path
        file.parent.mkdir(parents=True, exist_ok=True)
        file.write_text(text, encoding="utf-8")
        return file

    def run_tool(self, *arguments):
        output = io.StringIO()
        with (
            mock.patch.dict(os.environ, {"SJEL_VAULT": str(self.vault)}),
            mock.patch.object(sys, "argv", ["records-export", *map(str, arguments)]),
            mock.patch.object(records_export, "CLOUD", self.home / "cloud"),
            # The setting lasts for the whole test process.
            mock.patch.object(records_export, "forbid_downloads"),
            contextlib.redirect_stdout(output),
            contextlib.redirect_stderr(output),
        ):
            code = records_export.main()
        return code, output.getvalue()

    def bundle(self):
        return records_export.load(self.vault)[1]

    def problems(self):
        vault = records_export.load(self.vault)[0]
        return sorted((p["type"], Path(p["source"]).stem) for p in vault.problems)

    def fields(self, properties):
        self.write("Atlas/Items/Test.md", f"---\ntype: item\n{properties}\n---\n")
        records = {record["name"]: record for record in self.bundle()["items"]}
        return records["Test"]["fields"]

    def test_the_sample_is_the_export_of_these_notes(self):
        bundle = self.bundle() | {"generated": "2030-01-01T00:00:00+00:00"}
        if os.environ.get("WRITE_SAMPLE"):
            SAMPLE.write_text(records_export.dump(bundle), encoding="utf-8")
        self.assertEqual(records_export.dump(bundle), SAMPLE.read_text("utf-8"))

    def test_the_whole_note_is_in_the_bundle(self):
        lamp = self.bundle()["items"][0]
        self.assertEqual(lamp["id"], LAMP)
        self.assertEqual(lamp["source"], "Atlas/Items/Prüflampe.md")
        self.assertEqual(len(lamp["fields"]), 13)
        self.assertEqual(
            lamp["text"], NOTES["Atlas/Items/Prüflampe.md"].split("\n---\n")[1]
        )

    def test_values_keep_what_obsidian_shows(self):
        fields = self.fields(
            "time: 10:30\nanswer: yes\ncode: 0042\ncid: 12345678901234567890\n"
            "price: 19.90\nday: 2030-01-02\nat: 2030-01-02T10:00\nempty:\n"
            "link: [[A|b]]\nlist: [1, two, null]\nmap: {a: 1}\ntext: '5'"
        )
        fields.pop("type")
        self.assertEqual(
            fields,
            {
                "time": "10:30",
                "answer": "yes",
                "code": "0042",
                "cid": "12345678901234567890",
                "price": 19.9,
                "day": "2030-01-02",
                "at": "2030-01-02T10:00",
                "empty": None,
                "link": "[[A|b]]",
                "list": [1, "two", None],
                "map": {"a": 1},
                "text": "5",
            },
        )

    def test_a_comment_in_the_properties_is_named(self):
        self.fields('color: "#fff" # lost\nurl: a#b')
        self.assertIn(("yaml_comment", "Test"), self.problems())
        self.fields('color: "#fff"\nurl: a#b\nnote: |\n  # kept')
        self.assertNotIn(("yaml_comment", "Test"), self.problems())

    def test_days_and_stops_follow_the_trip_plan(self):
        (trip,) = self.bundle()["trips"]
        names = {place["id"]: place["name"] for place in self.bundle()["places"]}
        first, second = trip["days"]
        self.assertEqual(trip["name"], "Lumen Bay in May")
        self.assertEqual(first["title"], "Harbour")
        # In order, once, and without the hotel.
        self.assertEqual(
            [names[id] for id in first["stops"]], ["Harbour Museum", "Old Lighthouse"]
        )
        self.assertEqual((second["date"], second["title"]), ("2030-05-02", None))
        # The link sits in a table, where Obsidian escapes the `|`.
        self.assertEqual(names[trip["links"][1]["id"]], "Pier Hotel")

    def test_wrong_days_are_named(self):
        self.write(DAY + "9 X.md", "---\nday: 9\n---\n[[Lumen Bay]]")
        self.write(DAY + "3 X.md", "---\nday: 3\n---\nNo trip")
        self.write(DAY + "2 X.md", "---\nday: 2\n---\n[[Lumen Bay]]")
        self.write("Atlas/Events/Trips/Bad.md", "---\ntype: event\n---\n")
        found = self.problems()
        for problem in (
            ("day_outside_trip", "2030-05-09 X"),
            ("day_without_trip", "2030-05-03 X"),
            ("day_repeated", "2030-05-02 X"),
            ("trip_dates", "Bad"),
        ):
            self.assertIn(problem, found)

    def test_links_are_never_guessed(self):
        self.write("Archive/Mira Example.md", "")
        self.write(
            "Atlas/Items/Links.md",
            "---\ntype: item\n---\n[[Mira Example]] [[Nobody]] [[#Heading]] `[[Code]]` "
            "[[Atlas/People/Mira Example#Gift ideas|M]] [[Items]] [x](../Other.md)",
        )
        records = {record["name"]: record for record in self.bundle()["items"]}
        links = records["Links"]["links"]
        self.assertEqual(
            [link.get("problem") for link in links], ["ambiguous", "unresolved", None]
        )
        self.assertEqual([bool(link["id"]) for link in links], [False, False, True])
        self.assertEqual(links[0]["text"], "[[Mira Example]]")
        self.assertIn(("other_link", "Links"), self.problems())

    def test_an_id_from_the_path_is_stable(self):
        first = self.bundle()["people"][0]["id"]
        self.assertEqual(first, self.bundle()["people"][0]["id"])
        self.write("Atlas/People/Mira Example.md", "---\ntype: person\n---\nNew\n")
        self.assertEqual(first, self.bundle()["people"][0]["id"])

    def test_the_same_vault_gives_the_same_bytes(self):
        texts = []
        for name in ("a.json", "b.json"):
            code, _ = self.run_tool("export", "--out", self.home / name)
            self.assertEqual(code, 0)
            text = (self.home / name).read_text("utf-8")
            texts.append(re.sub(r'"generated": "[^"]+"', "", text))
        self.assertEqual(*texts)

    def test_preview_writes_nothing(self):
        def state():
            return {
                str(path): (
                    path.stat().st_mtime_ns,
                    path.is_file() and path.read_bytes(),
                )
                for path in self.home.rglob("*")
            }

        before = state()
        self.assertEqual(self.run_tool("preview")[0], 0)
        self.assertEqual(state(), before)

    def test_an_error_stops_the_export(self):
        cases = {
            "not_downloaded": ("Atlas/People/.Secretname.md.icloud", ""),
            "bad_frontmatter": ("Atlas/People/Secretname.md", "---\ntype: [\n---\n"),
            "duplicate_id": (
                "Atlas/People/Secretname.md",
                f"---\ntype: person\nsjel_id: {LAMP}\n---\n",
            ),
            "bad_id": (
                "Atlas/People/Secretname.md",
                "---\ntype: person\nsjel_id: 5\n---\n",
            ),
        }
        cases["bad_frontmatter twice"] = (
            "Atlas/People/Secretname.md",
            "---\ntype: person\nrole: a\nrole: b\n---\n",
        )
        cases["bad_frontmatter none"] = ("Atlas/People/Secretname.md", "Only text\n")
        for name, (path, text) in cases.items():
            with self.subTest(name):
                file = self.write(path, text)
                code, output = self.run_tool("export", "--out", self.out)
                self.assertEqual(code, 1)
                self.assertIn(f"error {name.split()[0]}, people: 1", output)
                self.assertFalse(self.out.exists())
                self.assertNotIn("Secretname", output)
                file.unlink()

    def test_a_note_that_is_not_downloaded_is_not_read(self):
        with (
            mock.patch.object(records_export, "is_dataless", return_value=True),
            mock.patch.object(Path, "read_bytes", side_effect=AssertionError),
        ):
            code, output = self.run_tool("preview")
        self.assertEqual(code, 1)
        self.assertIn("error not_downloaded, people: 1", output)

    def test_an_unreadable_note_or_folder_is_an_error(self):
        self.write("Atlas/People/Latin.md", "").write_bytes(b"---\nname: \xff\n---\n")
        self.assertIn(("unreadable", "Latin"), self.problems())
        os.rename(self.vault / "Atlas/Places", self.vault / "Gone")
        self.assertIn(("unreadable", "Places"), self.problems())

    def test_the_inbox_is_never_listed(self):
        self.write("Inbox/Private/Hidden.md", "")
        self.write("Resources/Inbox/Private/Hidden.md", "")
        listed = []
        real = os.scandir

        def spy(path):
            listed.append(str(path))
            return real(path)

        with mock.patch.object(os, "scandir", spy):
            vault, _ = records_export.load(self.vault)
        self.assertTrue(any(path.endswith("Resources") for path in listed))
        self.assertFalse([path for path in listed if "Inbox" in path])
        self.assertNotIn("hidden.md", vault.files)

    def test_the_bundle_is_private_and_replaces_nothing(self):
        self.assertEqual(self.run_tool("export", "--out", self.out)[0], 0)
        self.assertEqual(stat.S_IMODE(self.out.stat().st_mode), 0o600)
        before = self.out.read_bytes()
        code, output = self.run_tool("export", "--out", self.out)
        self.assertEqual(code, 2)
        self.assertIn("exists already", output)
        self.assertEqual(self.out.read_bytes(), before)

    def test_the_bundle_stays_out_of_shared_folders(self):
        (self.home / "repo/sub").mkdir(parents=True)
        subprocess.run(["git", "init", "-q", self.home / "repo"], check=True)
        (self.home / "cloud/x").mkdir(parents=True)
        (self.home / "link").symlink_to(self.vault / "Atlas")
        for folder, reason in {
            "vault/Atlas": "vault",
            "link": "vault",
            "repo/sub": "Git",
            "cloud/x": "iCloud",
            "missing": "does not exist",
        }.items():
            for option in ("--out", "--details"):
                with self.subTest(folder=folder, option=option):
                    target = self.home / folder / "b.json"
                    other = [] if option == "--out" else ["--out", self.out]
                    code, output = self.run_tool("export", option, target, *other)
                    self.assertEqual(code, 2)
                    self.assertIn(reason, output)
                    self.assertFalse(target.exists() or self.out.exists())

    def test_compare_counts_each_kind_of_change(self):
        self.run_tool("export", "--out", self.out)
        self.assertEqual(self.run_tool("compare", self.out)[0], 0)
        museum = self.vault / "Atlas/Places/Harbour Museum.md"
        museum.write_text(museum.read_text().replace("museum", "gallery"))
        (self.vault / "Atlas/Places/Old Lighthouse.md").unlink()
        self.write("Atlas/Items/New.md", "---\ntype: item\n---\n")
        people = self.vault / "Atlas/People"
        (people / "Mira Example.md").rename(people / "Mira Sample.md")
        code, output = self.run_tool("compare", self.out, "--details", self.details)
        self.assertEqual(code, 1)
        for line in ("items: 1 added", "people: 1 renamed", "places: 1 removed"):
            self.assertIn(line, output)
        self.assertNotIn("Mira", output)
        changes = json.loads(self.details.read_text())["changes"]
        self.assertIn(
            {
                "kind": "places",
                "source": "Atlas/Places/Harbour Museum.md",
                "change": "changed",
                "parts": ["fields.kind"],
            },
            changes,
        )
        self.assertEqual(stat.S_IMODE(self.details.stat().st_mode), 0o600)

    def test_only_trips_leaves_everything_else_in_the_vault(self):
        self.write("Atlas/Places/Unused.md", "---\ntype: place\n---\n")
        self.write(
            "Atlas/Places/Near.md",
            '---\ntype: place\ntrips: ["[[Lumen Bay]]"]\n---\n',
        )
        whole = self.bundle()
        code, output = self.run_tool("export", "--only", "trips", "--out", self.out)
        self.assertEqual(code, 0)
        bundle = json.loads(self.out.read_text())
        self.assertEqual((bundle["items"], bundle["people"]), ([], []))
        self.assertEqual(bundle["trips"], whole["trips"])
        # The hotel is in no day, but the trip links to it.
        self.assertEqual(
            [place["name"] for place in bundle["places"]],
            ["Harbour Museum", "Old Lighthouse", "Pier Hotel"],
        )
        self.assertIn("bundle: 1 trips, 2 days, 2 stops, 3 places", output)
        self.assertIn("not in the bundle: 1 places", output)
        self.assertEqual(self.run_tool("compare", self.out, "--only", "trips")[0], 0)

    def test_only_one_kind_leaves_everything_else_in_the_vault(self):
        whole = self.bundle()
        kinds = ("items", "places", "people", "trips")
        for only in ("items", "places", "people"):
            with self.subTest(only):
                self.out.unlink(missing_ok=True)
                code, output = self.run_tool(
                    "export", "--only", only, "--out", self.out
                )
                self.assertEqual(code, 0)
                bundle = json.loads(self.out.read_text())
                self.assertTrue(whole[only])
                expected = {kind: whole[kind] if kind == only else [] for kind in kinds}
                self.assertEqual({kind: bundle[kind] for kind in kinds}, expected)
                sizes = ", ".join(f"{len(expected[kind])} {kind}" for kind in kinds)
                self.assertIn(f"bundle: {sizes}", output)
                self.assertEqual(
                    self.run_tool("compare", self.out, "--only", only)[0], 0
                )

    def test_only_trips_names_a_missing_place(self):
        day = DAY + "3 Lumen Bay.md"
        cases = {
            "gone": "[[Atlas/Places/Secretname]]",
            "gone with a name": "[[Atlas/Places/Secretname.md|Bar]]",
            "another type": "[[Typeless]]",
            "two notes": "[[Twin]]",
        }
        self.write("Atlas/Places/Typeless.md", "---\ntype: note\n---\n")
        for folder in ("Atlas/Places", "Archive"):
            self.write(f"{folder}/Twin.md", "---\ntype: place\n---\n")
        for name, link in cases.items():
            with self.subTest(name):
                self.write(day, f"---\nday: 3\n---\n[[Lumen Bay]] {link}\n")
                arguments = ("export", "--out", self.out)
                code, output = self.run_tool(*arguments, "--only", "trips")
                self.assertEqual(code, 1)
                self.assertIn("error place_missing, days: 1", output)
                self.assertNotIn("Secretname", output)
                self.assertFalse(self.out.exists())
                # Without the filter it stays a warning.
                self.assertEqual(self.run_tool("preview")[0], 0)
        self.write("Atlas/Places/Places.md", "---\ntype: moc\n---\n")
        self.write("Atlas/Places/map.jpg", "")
        self.write(day, "---\nday: 3\n---\n[[Lumen Bay]] [[Places]] ![[map.jpg]]\n")
        self.assertEqual(self.run_tool("preview", "--only", "trips")[0], 0)

    def test_only_trips_counts_unresolved_links_that_could_be_a_place(self):
        day = DAY + "3 Lumen Bay.md"
        for links, answer in {
            "": "no, 0 of 0",
            "![[Gone]] [[ticket.pdf]] [[Projects/Gone]]": "no, 0 of 3",
            "[[Secretname]] [[Secretname two.md#Menu|Bar]] [[ticket.pdf]]": "yes, 2 of 3",
        }.items():
            with self.subTest(answer):
                self.write(
                    day,
                    f"---\nday: 3\npeople: '{'[[Nobody]]' if links else ''}'\n---\n[[Lumen Bay]] {links}\n",
                )
                if links:
                    count, total = answer.split(" of ")
                    answer = f"{count} of {int(total) + 1}"
                output = self.run_tool("preview", "--only", "trips")[1]
                self.assertIn(
                    f"could an unresolved link be a missing place: {answer}\n", output
                )
                self.assertNotIn("Secretname", output)

    def test_a_missing_download_is_not_a_removal(self):
        self.run_tool("export", "--out", self.out)
        people = self.vault / "Atlas/People"
        (people / "Mira Example.md").rename(people / ".Mira Example.md.icloud")
        code, output = self.run_tool("compare", self.out)
        self.assertEqual(code, 1)
        self.assertIn("error not_downloaded, people: 1", output)
        self.assertNotIn("removed", output)

    def test_output_and_failures_hold_no_names(self):
        self.write("Atlas/People/Extra.md", "---\ntype: person\n---\n[[Nobody Known]]")
        _, output = self.run_tool("preview")
        for name in ("Mira", "Extra", "Nobody", "Lumen", "Prüflampe"):
            self.assertNotIn(name, output)
        with mock.patch.object(records_export, "load", side_effect=ValueError("Mira")):
            code, output = self.run_tool("preview")
        self.assertEqual((code, output), (2, "records-export: failed (ValueError)\n"))
        self.out.write_text('{"schema_version": 2}')
        self.assertEqual(self.run_tool("compare", self.out)[0], 2)


if __name__ == "__main__":
    unittest.main()
