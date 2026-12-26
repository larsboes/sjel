import json
import os
from pathlib import Path
import shutil
import stat
import subprocess
import sys
from tempfile import TemporaryDirectory
import unittest
import zlib

HERE = Path(__file__).resolve().parent


def stream(dictionary, content):
    return (
        f"<< {dictionary} /Length {len(content)} >>\nstream\n".encode()
        + content
        + b"\nendstream"
    )


def image(width, height, byte, *, gray=False, extra=""):
    space = "/DeviceGray" if gray else "/DeviceRGB"
    data = zlib.compress(bytes([byte]) * width * height * (1 if gray else 3))
    return stream(
        f"/Type /XObject /Subtype /Image /Width {width} /Height {height} "
        f"/ColorSpace {space} /BitsPerComponent 8 /Filter /FlateDecode {extra}",
        data,
    )


BASE = b"q 600 0 0 800 0 0 cm /Base Do Q\n"
PORTRAIT = b"q 300 0 0 480 180 160 cm /Portrait Do Q\n"


def notebook(path, pages, *, optional=False):
    def refs(ids):
        return " ".join(f"{i} 0 R" for i in ids)

    resources = "<< /XObject << /Base 3 0 R /Portrait 4 0 R /Imported 7 0 R /Stamp 5 0 R /Stencil 8 0 R >> "
    if optional:
        resources += "/Properties << /Layer 10 0 R >> "
    resources += ">>"
    ids = list(range(11, 11 + len(pages) * 2, 2))
    objects = [
        b"<< /Type /Catalog /Pages 2 0 R"
        + (
            b" /OCProperties << /OCGs [10 0 R] /D << /OFF [10 0 R] >> >>"
            if optional
            else b""
        )
        + b" >>",
        f"<< /Type /Pages /Count {len(pages)} /Kids [{refs(ids)}] /Resources {resources} >>".encode(),
        image(64, 80, 110),
        image(48, 77, 55, extra="/SMask 6 0 R"),
        image(8, 8, 25, extra="/Mask 8 0 R"),
        image(48, 77, 255, gray=True),
        stream(
            "/Type /XObject /Subtype /Form /BBox [0 0 350 400] /Matrix [2 0 0 1 0 50] "
            "/Resources << /XObject << /Child 9 0 R >> >>",
            b"/Child Do",
        ),
        stream(
            "/Type /XObject /Subtype /Image /Width 8 /Height 8 /ImageMask true /BitsPerComponent 1",
            b"\xff" * 8,
        ),
        stream(
            "/Type /XObject /Subtype /Form /BBox [0 0 350 600] "
            "/Resources << /XObject << /Portrait 4 0 R >> >>",
            b"q 0 400 -200 0 250 70 cm /Portrait Do Q",
        ),
        b"<< /Type /OCG /Name (Synthetic layer) >>",
    ]
    for number, (content, attributes) in zip(ids, pages):
        objects += [
            f"<< /Type /Page /Parent 2 0 R /MediaBox [0 0 600 800] "
            f"/Contents {number + 1} 0 R {attributes} >>".encode(),
            stream("", content),
        ]
    pdf = bytearray(b"%PDF-1.5\n")
    offsets = []
    for n, object_bytes in enumerate(objects, 1):
        offsets.append(len(pdf))
        pdf.extend(f"{n} 0 obj\n".encode() + object_bytes + b"\nendobj\n")
    start = len(pdf)
    pdf.extend(f"xref\n0 {len(objects) + 1}\n0000000000 65535 f \n".encode())
    for offset in offsets:
        pdf.extend(f"{offset:010d} 00000 n \n".encode())
    pdf.extend(
        f"trailer\n<< /Size {len(objects) + 1} /Root 1 0 R >>\nstartxref\n{start}\n%%EOF\n".encode()
    )
    path.write_bytes(pdf)


@unittest.skipUnless(
    sys.platform == "darwin"
    and all(shutil.which(p) for p in ("swiftc", "pdfimages", "pdfinfo")),
    "requires Xcode tools and Poppler",
)
class OverlapAuditTests(unittest.TestCase):
    @classmethod
    def setUpClass(cls):
        tmp = TemporaryDirectory()
        cls.addClassCleanup(tmp.cleanup)
        cls.scanner = Path(tmp.name).resolve() / "image-placements"
        subprocess.run(
            ["swiftc", "-O", HERE / "image-placements.swift", "-o", cls.scanner],
            check=True,
            timeout=120,
        )

    def setUp(self):
        tmp = TemporaryDirectory()
        self.addCleanup(tmp.cleanup)
        self.work = Path(tmp.name).resolve()
        self.root = self.work / "inputs"
        self.root.mkdir()
        self.report = self.work / "audit.json"

    def run_audit(self, *files, code=0, output=None, root=None, scanner=None):
        output = output or self.report
        cmd = [
            sys.executable,
            HERE / "audit-overlap.py",
            "--scanner",
            scanner or self.scanner,
            "--root",
            root or self.root,
            "--output",
            output,
        ]
        for file in files:
            cmd += ["--pdf", file]
        result = subprocess.run(cmd, capture_output=True, text=True, timeout=120)
        self.assertEqual(
            result.returncode,
            code,
            result.stdout
            + result.stderr
            + (output.read_text() if output.is_file() else ""),
        )
        return json.loads(output.read_text()) if code != 2 else None

    def test_substantial_overlap_and_controls(self):
        pdf = self.root / "notebook.pdf"
        notebook(
            pdf,
            [
                (BASE + PORTRAIT, ""),
                (
                    b"q 280 0 0 650 0 0 cm /Base Do Q q 280 0 0 650 320 0 cm /Portrait Do Q",
                    "",
                ),
                (BASE + b"q 50 0 0 50 500 5 cm /Stamp Do Q", ""),
                # Crop offsets, page rotation, nested forms, form matrix and a quarter-turned image.
                (
                    BASE
                    + b"q 1 0 0 1 150 40 cm /Imported Do Q q 400 0 0 600 5 5 cm /Stencil Do Q",
                    "/CropBox [50 100 550 700] /Rotate 90",
                ),
                (
                    b"1 1 1 rg 0 0 600 800 re f",
                    "",
                ),  # a vector background is not a raster image
                (
                    BASE + b"q 300 0 0 480 180 160 cm /Base Do Q",
                    "",
                ),  # same stream, two placements
                (
                    b"q 400 0 0 700 0 0 cm /Base Do Q q 350 0 0 600 250 100 cm /Portrait Do Q",
                    "",
                ),
            ],
        )
        clean = self.root / "clean.pdf"
        notebook(clean, [(BASE, ""), (b"", "")])
        before = pdf.read_bytes(), clean.read_bytes()
        report = self.run_audit(pdf.name, clean.name)
        self.assertEqual(
            report["counts"],
            dict(inputs=2, incomplete_inputs=0, pages=9, complete_pages=9, pairs=3),
        )
        row, zero = report["inputs"]
        self.assertEqual(row["input"], pdf.name)
        self.assertEqual(zero["pair_count"], 0)
        self.assertEqual(zero["status"], "complete")
        self.assertEqual([len(p["pairs"]) for p in row["pages"]], [1, 0, 0, 1, 0, 0, 1])
        a, b, c, rotated, vector, repeated, partial = row["pages"]
        self.assertEqual([p["substantial_draw_count"] for p in (a, b, c)], [2, 2, 1])
        self.assertEqual(
            [i["bbox"] for i in a["images"]], [[0, 0, 600, 800], [180, 160, 480, 640]]
        )
        self.assertEqual(a["pairs"][0]["draws"], [1, 2])
        self.assertEqual(a["pairs"][0]["draw_fractions"], [0.3, 1])
        self.assertTrue(a["pairs"][0]["smaller_bbox_covered"])
        self.assertFalse(partial["pairs"][0]["smaller_bbox_covered"])
        self.assertEqual(a["poppler_counts"], dict(image=2, smask=1, stencil=0, mask=0))
        self.assertEqual(c["poppler_counts"], dict(image=2, smask=0, stencil=0, mask=1))
        self.assertEqual(rotated["size"], [600, 500])
        image_draw = rotated["images"][1]
        self.assertEqual(image_draw["resource_path"], ["Imported", "Child", "Portrait"])
        self.assertEqual(
            image_draw["quad"], [[60, 600], [460, 600], [460, 200], [60, 200]]
        )
        self.assertEqual(image_draw["bounded_bbox"], [60, 200, 390, 500])
        self.assertEqual(rotated["poppler_counts"]["stencil"], 1)
        self.assertEqual(vector["images"], [])
        self.assertEqual([i["object"] for i in repeated["images"]], [1, 1])
        self.assertEqual((pdf.read_bytes(), clean.read_bytes()), before)
        self.assertEqual(stat.S_IMODE(self.report.stat().st_mode), 0o600)

    def test_missing_and_partial_geometry_do_not_pass_as_zero(self):
        notebook(self.root / "missing.pdf", [(BASE + b"/Missing Do", ""), (BASE, "")])
        notebook(
            self.root / "inline.pdf",
            [(BASE + b"BI /W 1 /H 1 /CS /RGB /BPC 8 ID \x00\x00\x00 EI", "")],
        )
        (self.root / "broken.pdf").write_bytes(b"%PDF-1.5\nnot a PDF")
        report = self.run_audit("missing.pdf", "inline.pdf", "broken.pdf", code=1)
        missing, inline, broken = report["inputs"]
        self.assertEqual([r["status"] for r in report["inputs"]], ["incomplete"] * 3)
        self.assertEqual(missing["page_count"], 2)
        self.assertIn(
            "missing or malformed XObject draw", missing["pages"][0]["errors"]
        )
        self.assertEqual(inline["pages"][0]["poppler_counts"]["image"], 2)
        self.assertIn(
            "image or stencil records disagree with pdfimages",
            inline["pages"][0]["errors"],
        )
        self.assertIsNone(broken["page_count"])
        self.assertTrue(broken["errors"])

    def test_absent_geometry_backend_keeps_known_pages(self):
        notebook(self.root / "clean.pdf", [(BASE, ""), (b"", "")])
        result = self.run_audit("clean.pdf", scanner=self.work / "not-built", code=1)[
            "inputs"
        ][0]
        self.assertEqual(result["page_count"], 2)
        self.assertEqual(
            [p["status"] for p in result["pages"]], ["incomplete", "incomplete"]
        )
        self.assertEqual(
            [p["poppler_counts"]["image"] for p in result["pages"]], [1, 0]
        )

    def test_optional_content_visibility_disagrees_explicitly(self):
        notebook(
            self.root / "layers.pdf",
            [(BASE + b"/OC /Layer BDC\n" + PORTRAIT + b"EMC", "")],
            optional=True,
        )
        row = self.run_audit("layers.pdf", code=1)["inputs"][0]["pages"][0]
        self.assertEqual(row["poppler_counts"]["image"], 1)
        self.assertEqual(len(row["images"]), 2)
        self.assertEqual(row["status"], "incomplete")
        self.assertIn("optional-content visibility is not evaluated", row["errors"])
        self.assertEqual(len(row["pairs"]), 1)

    def test_scope_and_write_gates(self):
        vault = self.work / "vault"
        (vault / ".obsidian").mkdir(parents=True)
        (self.root / "credentials").mkdir()
        os.symlink(vault, self.root / "linked")
        (self.root / "alias.pdf").symlink_to(vault / "x.pdf")
        (self.root / "not-requested.pdf").write_bytes(b"%PDF- not requested")
        report = self.run_audit(
            "linked/x.pdf",
            "credentials/never.pdf",
            "alias.pdf",
            "../outside.pdf",
            code=1,
        )
        self.assertEqual([r["status"] for r in report["inputs"]], ["blocked"] * 4)
        saved = self.report.read_bytes()
        for dest in (self.report, self.root / "audit.json", vault / "audit.json"):
            self.run_audit("not-requested.pdf", output=dest, code=2)
        self.run_audit(
            "not-requested.pdf",
            output=self.work / "other.json",
            root=self.root / "linked",
            code=2,
        )
        self.assertEqual(self.report.read_bytes(), saved)
        self.assertFalse((self.root / "audit.json").exists())
        self.assertFalse((vault / "audit.json").exists())


if __name__ == "__main__":
    unittest.main()
