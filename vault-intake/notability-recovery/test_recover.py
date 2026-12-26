import hashlib
import json
import math
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
from zipfile import ZipFile, ZipInfo

import recover


U = plistlib.UID


def session(top_key="$0", rotation=math.pi):
    objects = [
        "$null",
        {"richText": U(2)},
        {"mediaObjects": U(3), "pageLayoutArray": U(6)},
        {"NS.objects": [U(4)]},
        {
            "contentSnapshot": U(5),
            "rotationDegrees": rotation,
            "documentOrigin": "{0, 10}",
        },
        {"relativePath": "Images/sheet.jpg"},
        {"NS.objects": [U(7)]},
        {
            "NS.key.0": U(8),
            "NS.object.0": "source.pdf",
            "NS.key.1": U(9),
            "NS.object.1": 2,
            "kPageLayoutDocumentPageNumberKey": 5,
        },
        "kPageLayoutPDFFileNameKey",
        "kPageLayoutPDFPageNumberKey",
    ]
    return plistlib.dumps(
        {"$top": {top_key: U(1)}, "$objects": objects}, fmt=plistlib.FMT_BINARY
    )


class RecoveryTest(unittest.TestCase):
    def test_legacy_and_named_top_and_pdf_layout(self):
        for key in ("$0", "root"):
            images, pages = recover.session_metadata(session(key))
            self.assertEqual(
                images["Images/sheet.jpg"][0]["document_origin"], "{0, 10}"
            )
            self.assertEqual(
                recover.angle(images["Images/sheet.jpg"][0]["rotation_raw"]), 180
            )
            self.assertEqual(
                pages["PDFs/source.pdf"], [{"notebook_page": 5, "attachment_page": 2}]
            )

    def test_uncertain_orientation_is_not_guessed(self):
        a = recover.Asset("a", "originals/a.jpg")
        self.assertIsNone(recover.orient(a)[0])
        a.sources.append(
            {"media_placements": [{"rotation_raw": 0}, {"rotation_raw": math.pi}]}
        )
        self.assertIsNone(recover.orient(a)[0])
        self.assertEqual(recover.angle(-math.pi / 2), 270)
        self.assertIsNone(recover.angle(8))
        self.assertIsNone(recover.angle(float("nan")))

    def test_inventory_reuses_identical_originals_and_ignores_unsafe_members(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            out = root / "out"
            (out / "originals").mkdir(parents=True)
            for key in ("a", "b"):
                with ZipFile(root / (key + ".note"), "w") as z:
                    z.writestr("bundle/Session.plist", session())
                    z.writestr("bundle/Images/sheet.jpg", b"fixture image bytes")
                    z.writestr("bundle/PDFs/source.pdf", b"fixture PDF bytes")
                    z.writestr("bundle/Images/../untrusted.jpg", b"unsafe")
                    z.writestr("bundle/Images/Identity/ignored.jpg", b"ignored")
                    symlink = ZipInfo("bundle/Images/link.jpg")
                    symlink.create_system = 3
                    symlink.external_attr = 0o120777 << 16
                    z.writestr(symlink, "unsafe-symlink")
            assets, notes = recover.inventory({"demo": root}, {}, {}, None, out)
            self.assertEqual(len(notes), 2)
            self.assertEqual(len(assets), 2)
            sha = hashlib.sha256(b"fixture image bytes").hexdigest()
            self.assertEqual(
                (out / assets[sha].original).read_bytes(), b"fixture image bytes"
            )
            self.assertEqual(len(assets[sha].sources), 2)
            self.assertEqual(recover.orient(assets[sha])[0], 180)
            self.assertEqual(len(list((out / "originals").iterdir())), 2)

    def test_cli_match_accepts_nfc_and_nfd_patterns_for_nfd_path(self):
        with (
            tempfile.TemporaryDirectory() as d,
            patch.object(recover.shutil, "which", return_value=True),
        ):
            root = Path(d)
            source = root / "source"
            source.mkdir()
            note = source / "La\u0308nder.note"
            with ZipFile(note, "w") as z:
                z.writestr("bundle/Session.plist", session())
            for i, pattern in enumerate(("^Länder[.]note$", "^La\u0308nder[.]note$")):
                with self.subTest(pattern=pattern):
                    output = root / f"review-{i}"
                    with patch(
                        "sys.argv",
                        [
                            "recover.py",
                            "--source",
                            f"demo={source}",
                            "--match",
                            pattern,
                            "--output",
                            str(output),
                        ],
                    ):
                        recover.main()
                    rows = json.loads((output / "manifest.json").read_text())[
                        "notebooks"
                    ]
                    self.assertEqual([row["note"] for row in rows], [note.name])

    def test_pdf_links_require_matching_embedded_bytes(self):
        def poppler(argv, **_):
            if "-list" in argv:
                return b"header\nheader\n6 0 image 20 20 rgb\n6 1 mask 20 20 gray\n17 2 image 20 20 rgb\n"
            prefix = argv[-1]
            for i, data in enumerate((b"asset", b"asset", b"different")):
                (prefix.parent / f"{prefix.name}-{i:03}.jpg").write_bytes(data)
            return b""

        h = hashlib.sha256(b"asset").hexdigest()
        with (
            tempfile.TemporaryDirectory() as d,
            patch.object(recover, "command", side_effect=poppler),
        ):
            self.assertEqual(recover.pdf_image_pages("fixture.pdf", {h}, d), {h: {6}})

    def test_title_and_topic_are_evidence_based(self):
        text = "M1: Schema zu Wolken\nSteigungsregen und Föhnwind\nAufgabe 1: Beschreibe Wasserdampf."
        title = recover.suggested_title(text)
        self.assertEqual(title, "Steigungsregen und Föhnwind")
        topics = recover.compile_topics(
            {"Klima": ["föhnwind", "steigungsregen"], "Agrar": ["landwirtschaft"]}
        )
        self.assertEqual(recover.propose(title, text, topics)[0], "Klima")
        self.assertEqual(
            recover.propose("", "Landwirtschaft", topics)[0], "Needs review"
        )
        self.assertEqual(recover.propose("", "Stub", {})[0], "Needs review")

    def test_searchable_derivative_requires_independently_readable_text(self):
        with tempfile.TemporaryDirectory() as d:
            root = Path(d)
            commands = []

            def fake(argv, **_):
                commands.append(argv)
                return b"only three words" if argv[0] == "pdftotext" else b""

            dest = root / "staged.pdf"
            with patch.object(recover, "command", side_effect=fake):
                with self.assertRaisesRegex(ValueError, "text layer"):
                    recover.build_searchable(
                        root / "transparent.png", 180, root, dest, 60
                    )
            self.assertFalse(dest.exists())
            self.assertIn(
                ["-background", "white", "-alpha", "remove"],
                [commands[0][i : i + 4] for i in range(len(commands[0]))],
            )

    def test_report_escapes_attachment_derived_text(self):
        with tempfile.TemporaryDirectory() as d:
            out = Path(d)
            a = recover.Asset(
                "a",
                "originals/a.jpg",
                title="<script>alert(1)</script>",
                text="Not a tag: <p>",
            )
            a.sources.append(
                {
                    "branch": "Demo",
                    "note": "Example.note",
                    "member": "Images/Example.jpg",
                    "rendered_pdf": None,
                    "exact_render_pages": [],
                    "notability_pdf_pages": [],
                }
            )
            recover.report(out, {"a": a}, [])
            self.assertIn("&lt;script&gt;", (out / "Review.html").read_text())
            self.assertEqual(
                json.loads((out / "manifest.json").read_text())["assets"][0]["sha256"],
                "a",
            )


if __name__ == "__main__":
    unittest.main()
