# Notability recovery

Recover original attachments and reconstruct separate ink, typed text and layout from admitted legacy Notability `.note` backups. Recover bytes before OCRing a flattened export. The recovery commands write local review output, not filed vault notes; the separate staging command never moves or replaces originals.

## Run

The script uses the Python standard library with `uv`; there are no Python project dependencies. It calls ImageMagick (`magick`), local Xberg with Tesseract language data, and Poppler (`pdftotext`, plus `pdfimages` when matching rendered notebooks). `--searchable` also uses Vault Intake’s existing OCRmyPDF installation with its PDFium rasterizer. See [Vault Intake](../README.md) for the OCRmyPDF setup.

From this directory, set `NOTE_ROOT` and optionally `PDF_ROOT` to explicit, matching branch folders:

```sh
uv run --offline --script recover.py \
  --source "School=$NOTE_ROOT" \
  --rendered "School=$PDF_ROOT" \
  --topics geography-de.json --searchable \
  --output "$HOME/Downloads/Notability review"
```

`--source` can be repeated with distinct branch labels. The output must not already exist; choose a local review destination outside the vault and repository. Omit `--rendered` when no notebook exports are available, use `--flat-rendered LABEL=DIR` for a few exports that were moved out of the matching hierarchy, or use `--match REGEX` to pilot on one notebook. Do not point this at an unreviewed mixed-access backup. The tool skips blocked paths and zip symlinks, but the caller still owns scope and data classification.

Both recovery and layer reconstruction match the regex and relative path in Unicode NFC; the
recorded filenames are unchanged.

By default, recognition uses German. Pass `--language` for English, French or Spanish material.

## Review

- **`Review.html`** groups suggestions by topic and links each attachment, its preview, and any verifiable notebook page. OCR snippets are evidence for review, not authoritative transcriptions. A topic rule is a regex list in the optional JSON file; a weak or tied score stays in review.
- **`originals/`** holds one byte-identical copy per SHA-256, including assets no longer attached to a page. An unplaced asset is not automatically filing material. Use the layer review below for pen strokes, drawings and typed text outside attachments.
- **`manifest.json`** records source paths, notebook and asset hashes, original member names, detected rotations, PDF attachment layout entries, OCR text, and warnings. An `exact_render_pages` match means Poppler recovered identical image bytes on that exported page. A re-encoded image may not match even if it appears there. Attachment pages read from the Notability layout are labeled separately.
- **`searchable/`** contains proposed single-asset worksheet PDFs. The pipeline applies EXIF orientation and an agreed saved right-angle turn; conflicting or missing placement does not qualify for automatic export. The copied page preserves the full image without auto-cropping. OCRmyPDF adds a text layer in the selected language and Poppler checks it before publication. Originals that are already PDFs are retained as-is. No multi-page group is merged or filed automatically.

Use this alongside PDF Workbench for subsequent document grouping and filing, not as a replacement for it. A search hit alone is not evidence for a document boundary, and thumbnails are not preservation copies.

## Reconstruct notebook layers

Run `layers.py` against an existing attachment manifest and the same explicit `--source LABEL=DIR`
mappings. You can point a label at a different copy of the backup; the relative path and SHA-256
must match. Start with `--match` for one known notebook. Choose a new private local output
directory outside the sources, review bundle, repository and vault. Leave the original in place.

The renderer is [lh/notability-to-pdf](https://github.com/lh/notability-to-pdf), pinned at
`909da21d9d041860646312d3ee0ba696531b4318`. Build in a **separate scratch checkout**, not in Sjel
or a personal working tree. The [patch](notebook-layers.patch) adds an ink-only export and a
page-layer JSON sidecar. Upstream is MIT-licensed; see [renderer-LICENSE](renderer-LICENSE).
Set `RENDERER` to a new checkout path and run from this directory:

```sh
git clone https://github.com/lh/notability-to-pdf.git "$RENDERER" &&
git -C "$RENDERER" checkout --detach 909da21d9d041860646312d3ee0ba696531b4318 &&
git -C "$RENDERER" apply "$PWD/notebook-layers.patch" &&
swift build --package-path "$RENDERER" -c release --product notability-convert
```

On macOS with Poppler installed, run:

```sh
uv run --offline --script layers.py \
  --manifest "$REVIEW/manifest.json" --source "School=$NOTE_ROOT" \
  --match 'Sample[.]note$' --renderer "$RENDERER/.build/release/notability-convert" \
  --output "$OUTPUT"
```

- Open the output's `Review.html` for page links to `Layout.pdf`, `Ink.pdf`, `Typed.md`
  and byte-verified original attachments. The companion `layers.json` identifies the
  input, renderer, page counts and failures. A failed notebook does not get a reading entry.
  The command exits nonzero on a notebook failure; keep the output as a receipt and retry into a
  fresh directory, not over it.
- Optional handwriting search: compile `swiftc -O recognize.swift -o "$WORK/recognize"`
  into an existing scratch directory, then pass `--vision "$WORK/recognize"`. It uses Apple
  Vision (German and English), not a service. OCR drafts remain local and unchecked; an OCR
  miss or timeout does not invalidate the recovered ink. Without Vision, the typed and ink
  layers are still exported.
- PDF page counts must agree with the sidecar, and the ink-only PDF must contain neither
  embedded text nor images. These checks do not prove layout fidelity to native Notability.
  Compare renders and text for reading-equivalent variants without treating them as
  byte-identical. Visually compare pages or transcriptions before filing.

## Audit image overlap in reconstructed PDFs

Use `audit-overlap.py` to find substantial, separately embedded images drawn at overlapping
positions, for example a portrait placed over a page scan in `Layout.pdf`. The audit never
modifies, rotates, copies or files a PDF. It does not choose which image to keep or change.

From this directory on macOS, with the Xcode tools, `uv` and Poppler (`pdfinfo`, `pdfimages`)
already available, set `PDF_ROOT` to a deliberately scoped local input directory and `WORK`
to an existing private local directory outside the inputs, vault and repository. Use real
non-symlink paths. Name each admitted PDF relative to the root; nothing is discovered by walking
folders. Use stable, locally available inputs, not an actively updated or mixed-access export.

```sh
swiftc -O image-placements.swift -o "$WORK/image-placements" &&
PYTHONDONTWRITEBYTECODE=1 uv run --offline --script audit-overlap.py \
  --scanner "$WORK/image-placements" --root "$PDF_ROOT" \
  --pdf 'Subject/Notebook/Layout.pdf' --pdf 'Subject/Another Notebook/Layout.pdf' \
  --output "$WORK/overlap.json"
```

The new report is owner-only and never overwrites an existing file. Keep it private: it contains
input paths. Blocked directories, placeholders and symlinks are not opened. A checked file
is opened read-only and the same descriptor is passed to the parsers via stdin, without reopening
it by pathname or copying it to scratch. The audit checks for source changes before retaining evidence.
The exit code is `0` for a completed batch (including zero pairs), `1` for any blocked or incompletely
inspected PDF with a report, and `2` for invalid setup such as an existing output file.

- JSON schema `1` records the root, `criteria`, batch counts and every requested input. Each input
  has a status, a `pair_count` (including zero), and every physical page number known to the
  parsers; `page_count: null` means the number could not be established. Incomplete pages may
  include usable but partial evidence. Zero pairs on an incomplete input is **not** a clean result.
- `images` lists image draws in scan order, with page-local draw and embedded-object IDs, XObject
  resource paths, pixel dimensions, transformed corners (`quad`), and `[left, top, right, bottom]`
  boxes. Positions use display-oriented PDF user-space units, from the top left of the rotated
  crop box. `bounded_bbox` applies the page bounds and the ancestor Form bounding boxes; a
  missing box means that the draw does not intersect those bounds. A pair references two draw
  IDs on the same page and gives the intersection box plus area fractions of the page and of
  each draw's bounded box. `smaller_bbox_covered` distinguishes full bounding-box containment
  of the smaller draw from a partial intersection. It does not establish full pixel coverage.
- Quartz scans image placement transforms, including rotated images and nested Form XObjects,
  without exporting images. Poppler independently checks page counts and the image inventory
  (draw counts and pixel dimensions per page). Soft and explicit masks and stencil images are
  counted separately, not paired. Same-object redraws, side-by-side scans and small marks do
  not qualify. A separately drawn page-sized raster background can qualify; a vector background
  is not an embedded image. The report lists the exact page-relative thresholds it used.
- Bounding boxes and draw order are candidates for review, not proof of what is visible or
  hidden. The audit does not resolve arbitrary clipping paths, transparency, vector overpainting
  or annotations. Unsupported inline geometry, encountered optional-content visibility and
  disagreement with the independent listing are reported as incomplete inspection. Poppler
  agreement does not guarantee visibility or complete coverage of constructs neither parser
  enumerates. A flattened image cannot expose two separately placed originals.

Open the source PDF directly at the reported page. For a separate, optional one-page preview of
an admitted source, choose an unused prefix under `WORK` and render only the page in question:

```sh
PAGE=1
(umask 077; pdftoppm -cropbox -f "$PAGE" -l "$PAGE" -singlefile -scale-to 1200 -png \
  "$PDF_ROOT/Subject/Notebook/Layout.pdf" "$WORK/specimen-$PAGE")
```

The PNG shows the rendered composite, not independently recovered image content.

## Stage PDF variants

After reviewing the scope, preview subject-based staging in the vault. Provide one `--group`
per admitted subject. By default this command does not write vault files; add `--apply` only
when the staging plan is approved:

```sh
uv run --offline --script stage.py --vault "$VAULT" \
  --group "Schule/Erdkunde=$REVIEW/manifest.json" \
  --receipt "$HOME/Downloads/notability-stage-plan.json"
```

The staging command copies original PDFs and PDF derivatives whose text layer still passes
verification to a new `Resources/Inbox/Documents/Notability Recovery/` folder. It deduplicates
by bytes and source asset, links existing PDFs by hash, and creates subject indexes. Review
images, obvious redirects and access-sensitive records are not imported. A notebook without
an eligible attachment is recorded in the index; its notebook content is not reconstructed
by this tool. The receipt stays outside the vault. Do not apply to an existing stage.

## Check

```sh
PYTHONDONTWRITEBYTECODE=1 uv run --offline --no-project python -m unittest -v
```

The tests use synthetic keyed archives, mocked output for recovery, and generated PDFs for the
image audit on macOS with the Xcode tools and Poppler. To test the real layer pipeline without
personal material, set
`SJEL_TEST_NOTABILITY_RENDERER="$RENDERER/.build/release/notability-convert"` for the command above.
Set `SJEL_TEST_NOTABILITY_VISION` to the compiled helper to include handwriting OCR. The test
checks visible ink, typed text, the attachment link, unchanged source bytes and refusal to
overwrite. To verify `recover.py --searchable` for a real batch, pilot one admitted notebook and
inspect its original and independently extracted PDF text before promoting a copy.
