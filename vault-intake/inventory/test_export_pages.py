from hashlib import sha256
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
from unittest.mock import patch

import export_pages


def fixture():
    """Three distinct marks, no fonts or external PDF generator."""
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R >>",
        b"<< /Type /Pages /Count 3 /Kids [3 0 R 5 0 R 7 0 R] >>",
    ]
    for number in range(3):
        command = f"{number * 20} 10 15 20 re f\n".encode()
        objects.append(
            b"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 100 100] /Resources << >> "
            + f"/Contents {4 + 2 * number} 0 R >>".encode()
        )
        objects.append(
            f"<< /Length {len(command)} >>\nstream\n".encode() + command + b"endstream"
        )
    data = b"%PDF-1.4\n"
    xref = f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode()
    for i, body in enumerate(objects, 1):
        xref += f"{len(data):010d} 00000 n \n".encode()
        data += f"{i} 0 obj\n".encode() + body + b"\nendobj\n"
    return (
        data
        + xref
        + f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{len(data)}\n%%EOF\n".encode()
    )


has_poppler = unittest.skipUnless(
    all(
        shutil.which(name)
        for name in ("pdfinfo", "pdfseparate", "pdfunite", "pdftoppm", "pdftotext")
    ),
    "Poppler is required for rendering",
)


class ExportTest(unittest.TestCase):
    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        root = Path(tmp.name).resolve()
        self.source = root / "source.pdf"
        self.source.write_bytes(fixture())
        self.output = root / "staging"
        self.output.mkdir()
        self.plan = {
            "source": str(self.source),
            "sha256": sha256(fixture()).hexdigest(),
            "parts": [{"file": "combined.pdf", "pages": [3, 1]}],
            "held": [2],
        }

    def run_cli(self):
        return subprocess.run(
            [sys.executable, export_pages.__file__, "--output", self.output],
            input=json.dumps(self.plan),
            capture_output=True,
            text=True,
            check=False,
        )

    def test_bad_assignments_and_names_never_start_poppler(self):
        for changes in (
            {"held": [1, 2]},
            {"held": []},
            {"held": [True]},
            {"held": [0]},
            {"parts": [{"file": "../out.pdf", "pages": [1, 3]}]},
            {
                "parts": [
                    {"file": "A.pdf", "pages": [1]},
                    {"file": "a.pdf", "pages": [3]},
                ]
            },
            {"sha256": "0" * 64},
        ):
            with (
                self.subTest(changes=changes),
                patch("export_pages.poppler", side_effect=AssertionError),
            ):
                with self.assertRaises(ValueError):
                    export_pages.export(self.plan | changes, self.output)
        self.assertEqual(list(self.output.iterdir()), [])

    def test_alias_and_protected_paths_blocked(self):
        alias = self.source.with_name("link.pdf")
        alias.symlink_to(self.source)
        self.plan["source"] = str(alias)
        self.assertNotEqual(self.run_cli().returncode, 0)
        self.plan["source"] = str(self.source.parent / "confidential" / "sample.pdf")
        with (
            patch("export_pages.digest", side_effect=AssertionError),
            self.assertRaises(ValueError),
        ):
            export_pages.export(self.plan, self.output)

    @has_poppler
    def test_noncontiguous_cli_and_verified_resume(self):
        result = self.run_cli()
        self.assertEqual(result.returncode, 0, result.stderr)
        receipt = json.loads(result.stdout)
        self.assertFalse(receipt["resumed"])
        self.assertEqual(receipt["held"], [2])
        folder = Path(receipt["folder"])
        target = folder / "combined.pdf"
        self.assertEqual(export_pages.page_count(target), 2)
        for index, page in enumerate([3, 1], 1):
            self.assertEqual(
                export_pages.render(target, index),
                export_pages.render(self.source, page),
            )
        before = target.stat().st_mtime_ns
        self.assertTrue(json.loads(self.run_cli().stdout)["resumed"])
        self.assertEqual(target.stat().st_mtime_ns, before)
        changed = target.read_bytes() + b"\n%extra\n"
        target.write_bytes(changed)
        self.assertNotEqual(self.run_cli().returncode, 0)
        self.assertEqual(target.read_bytes(), changed)
        self.assertEqual(self.source.read_bytes(), fixture())

    @has_poppler
    def test_change_during_export_stops_before_publish(self):
        assemble = export_pages.assemble

        def change_original(*args):
            assemble(*args)
            self.source.write_bytes(fixture() + b"\n%another edit\n")

        with (
            patch("export_pages.assemble", side_effect=change_original),
            self.assertRaisesRegex(ValueError, "Source changed"),
        ):
            export_pages.export(self.plan, self.output)
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertTrue(self.source.read_bytes().endswith(b"%another edit\n"))

    def test_synced_staging_does_not_receive_held_pages(self):
        documents = self.output / "Documents"
        documents.mkdir()
        with (
            patch.object(Path, "home", return_value=self.output),
            self.assertRaisesRegex(ValueError, "staging"),
        ):
            export_pages.export(self.plan, documents)
        self.assertEqual(list(documents.iterdir()), [])

    @has_poppler
    def test_invisible_text_loss_stops_export(self):
        with (
            patch("export_pages.reading", side_effect=[b"original", b""]),
            self.assertRaisesRegex(ValueError, "page text"),
        ):
            export_pages.export(self.plan, self.output)
        self.assertEqual(list(self.output.iterdir()), [])

    @has_poppler
    def test_missing_pages_and_render_mismatch_do_not_publish(self):
        with self.assertRaisesRegex(ValueError, "cover"):
            export_pages.export(
                self.plan | {"parts": [{"file": "one.pdf", "pages": [1]}]}, self.output
            )
        self.plan["parts"].append({"file": "other.pdf", "pages": [2]})
        self.plan["held"] = []
        with (
            patch("export_pages.render", side_effect=[1, 1, 2, 2, 3, 4]),
            self.assertRaisesRegex(ValueError, "differs"),
        ):
            export_pages.export(self.plan, self.output)
        self.assertEqual(list(self.output.iterdir()), [])
        self.assertEqual(self.source.read_bytes(), fixture())
