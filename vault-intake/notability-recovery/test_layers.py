import base64
from contextlib import redirect_stderr
import io
import json
import os
from pathlib import Path
import plistlib
import re
import stat
import struct
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

from layers import local_output, main, run, select, unpack, verify_layers
from stage import sha


class NotebookLayersTests(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.root = Path(tmp.name).resolve()
        self.notes = self.root / "source"
        self.notes.mkdir()

    def test_resolves_relative_to_named_scope_not_recorded_location(self):
        note = self.notes / "Class.note"
        note.write_bytes(b"fixture")
        row = {
            "branch": "demo",
            "note": note.name,
            "source_path": "/unused/stale.note",
            "sha256": sha(note),
        }
        self.assertEqual(
            select({"notebooks": [row, row]}, {"demo": self.notes}, None), [(row, note)]
        )
        with self.assertRaisesRegex(ValueError, "admitted"):
            select(
                {"notebooks": [dict(row, note="../Class.note")]},
                {"demo": self.notes},
                None,
            )
        outside = self.root / "Elsewhere.note"
        outside.write_bytes(note.read_bytes())
        shortcut = self.notes / "Shortcut.note"
        shortcut.symlink_to(outside)
        with self.assertRaisesRegex(ValueError, "outside"):
            select(
                {"notebooks": [dict(row, note=shortcut.name)]},
                {"demo": self.notes},
                None,
            )
        note.write_bytes(b"changed")
        with self.assertRaisesRegex(ValueError, "changed"):
            select({"notebooks": [row]}, {"demo": self.notes}, None)
        with self.assertRaisesRegex(ValueError, "no notebooks"):
            select({"notebooks": [row]}, {"demo": self.notes}, re.compile(r"^Other"))

    def test_cli_match_accepts_nfc_and_nfd_patterns_for_nfd_path(self):
        note = self.notes / "La\u0308nder.note"
        note.write_bytes(b"fixture")
        row = {"branch": "demo", "note": note.name, "sha256": sha(note)}
        review_dir = self.root / "review"
        review_dir.mkdir()
        manifest = review_dir / "manifest.json"
        manifest.write_text(json.dumps({"notebooks": [row], "assets": []}))
        result = {
            **row,
            "pages": 1,
            "ink_pages": 0,
            "typed_pages": 0,
            "ocr_pages": 0,
            "attachments": 0,
            "review": "notebook/Review.html",
        }
        for i, pattern in enumerate(("^Länder[.]note$", "^La\u0308nder[.]note$")):
            with (
                self.subTest(pattern=pattern),
                patch("layers.shutil.which", return_value=True),
                patch("layers.review_notebook", return_value=result) as review,
            ):
                output = self.root / f"review-{i}"
                self.assertEqual(
                    main(
                        [
                            "--manifest",
                            str(manifest),
                            "--source",
                            f"demo={self.notes}",
                            "--match",
                            pattern,
                            "--renderer",
                            __file__,
                            "--output",
                            str(output),
                        ]
                    ),
                    0,
                )
                self.assertEqual(review.call_args.args[:2], (row, note))

    def test_unpack_only_renderer_inputs(self):
        path = self.notes / "Example.note"
        with ZipFile(path, "w") as archive:
            for member in (
                "Note/Session.plist",
                "Note/Images/image.png",
                "Note/Audio/audio.m4a",
                "Note/Images/../../escaped.png",
                "/absolute.png",
                "Other/metadata.plist",
            ):
                archive.writestr(member, b"synthetic")
            link = ZipInfo("Note/Images/link.png")
            link.create_system = 3
            link.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(link, "image.png")
        bundle = self.root / "input.nbn"
        unpack(path, bundle)
        self.assertEqual(
            {
                p.relative_to(bundle).as_posix()
                for p in bundle.rglob("*")
                if p.is_file()
            },
            {"Session.plist", "Images/image.png"},
        )
        self.assertFalse((self.root / "escaped.png").exists())

    def test_rejects_vault_or_source_as_output(self):
        fake_vault = self.root / "demo vault"
        (fake_vault / ".obsidian").mkdir(parents=True)
        for bad in (fake_vault / "output", self.notes / "output"):
            with self.assertRaisesRegex(ValueError, "outside"):
                local_output(bad, [self.notes], self.root / "review")
        with self.assertRaisesRegex(ValueError, "disagree"):
            verify_layers(None, None, [{"page": 2}])

    @unittest.skipUnless(
        os.environ.get("SJEL_TEST_NOTABILITY_RENDERER"), "set path to patched renderer"
    )
    def test_cli_reconstructs_a_synthetic_notebook(self):
        text = "SMIVERK LAYER FIXTURE"

        def archive(root):
            return plistlib.dumps(
                {"$objects": ["$null", root], "$top": {"root": plistlib.UID(1)}},
                fmt=plistlib.FMT_BINARY,
            )

        spatial = {
            "numcurves": 1,
            "curvespoints": struct.pack("<4f", 100, 150, 180, 180),
            "curvesnumpoints": struct.pack("<i", 2),
            "curvescolors": struct.pack("<I", 0xFF000000),
            "curveswidth": struct.pack("<f", 3),
        }
        session = archive(
            {
                "richText": {
                    "attributedString": {"NS.object.0": text},
                    "Handwriting Overlay": {"SpatialHash": spatial},
                }
            }
        )
        metadata = archive(
            {
                "noteName": "Fixture",
                "noteSubject": "Test",
                "noteCreationDateKey": {"NS.time": 0.0},
                "noteModifiedDateKey": {"NS.time": 0.0},
            }
        )
        review = self.root / "review"
        (review / "originals").mkdir(parents=True)
        pic = review / "originals" / "dot.png"
        pic.write_bytes(
            base64.b64decode(
                "iVBORw0KGgoAAAANSUhEUgAAAAEAAAABCAQAAAC1HAwCAAAAC0lEQVR42mP8/x8AAwMCAO+jRZkAAAAASUVORK5CYII="
            )
        )
        source = self.notes / "Fixture.note"
        with ZipFile(source, "w") as z:
            z.writestr("Fixture/metadata.plist", metadata)
            z.writestr("Fixture/Session.plist", session)
            z.write(pic, "Fixture/Images/dot.png")
        original = sha(source)
        key = {"branch": "demo", "note": source.name}
        manifest = review / "manifest.json"
        manifest.write_text(
            json.dumps(
                {
                    "notebooks": [{**key, "sha256": original}],
                    "assets": [
                        {
                            "original": "originals/dot.png",
                            "sha256": sha(pic),
                            "sources": [{**key, "member": "Images/dot.png"}],
                        }
                    ],
                }
            )
        )
        output = self.root / "output"
        cli = [
            "--manifest",
            str(manifest),
            "--source",
            f"demo={self.notes}",
            "--renderer",
            os.environ["SJEL_TEST_NOTABILITY_RENDERER"],
            "--output",
            str(output),
        ]
        if vision := os.environ.get("SJEL_TEST_NOTABILITY_VISION"):
            cli.extend(("--vision", vision))
        self.assertEqual(main(cli), 0)
        receipt = json.loads((output / "layers.json").read_text())
        (row,) = receipt["notebooks"]
        self.assertEqual(
            (row["pages"], row["typed_pages"], row["ink_pages"], row["attachments"]),
            (1, 1, 1, 1),
        )
        panel = output / row["review"]
        self.assertIn("../../review/originals/dot.png", panel.read_text())
        self.assertIn(text, (panel.parent / "Typed.md").read_text())
        self.assertIn(text.encode(), run("pdftotext", panel.parent / "Layout.pdf", "-"))
        ink = panel.parent / "Ink.pdf"
        self.assertFalse(run("pdftotext", ink, "-").strip())
        pixels = run("pdftoppm", "-r", "36", "-gray", "-singlefile", ink).split(
            b"\n", 3
        )[3]
        self.assertTrue(
            any(pixel < 220 for pixel in pixels), "no visible stroke in the ink PDF"
        )
        if vision:
            self.assertEqual(
                json.loads((panel.parent / "OCR-draft.jsonl").read_text())["page"], 1
            )
        self.assertEqual(sha(source), original)
        receipt_hash = sha(output / "layers.json")
        with redirect_stderr(io.StringIO()) as error, self.assertRaises(SystemExit):
            main(cli)
        self.assertIn("File exists", error.getvalue())
        self.assertEqual(sha(output / "layers.json"), receipt_hash)

        damaged = self.notes / "Damaged.note"
        damaged.write_bytes(b"not a zip archive")
        prospective = json.loads(manifest.read_text())
        prospective["notebooks"].append(
            {**key, "note": damaged.name, "sha256": sha(damaged)}
        )
        manifest.write_text(json.dumps(prospective))
        retry = self.root / "partial-output"
        cli[cli.index("--output") + 1] = str(retry)
        self.assertEqual(main(cli), 1)
        partial = json.loads((retry / "layers.json").read_text())
        self.assertEqual([p["note"] for p in partial["notebooks"]], [source.name])
        self.assertEqual([p["note"] for p in partial["failed"]], [damaged.name])


if __name__ == "__main__":
    unittest.main()
