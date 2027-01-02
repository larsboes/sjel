# Vault intake

## Read one PDF as Markdown

Run from the repository root on macOS. Choose one admitted, locally available PDF.
The [reader](Sources/VaultIntakeKit/PDFReading.swift) prints a reading copy, not a filing
decision. It does not change the PDF, create a note or run the Document Review export.

```sh
swift build -c release --package-path vault-intake --product vault-read
reader="$PWD/vault-intake/.build/release/vault-read"
"$reader" "/absolute/path/to/input.pdf"
```

For both formats in one pass, save private output outside the vault. Never redirect output
to the source path. A shell truncates the destination before starting the reader.

```sh
out=$(mktemp -d) || exit 1
"$reader" --json "$pdf" > "$out/reading.json" &&
  jq -er '.markdown' "$out/reading.json" > "$out/reading.md"
```

Set `pdf` to the input path first. Check the exit code before using either file.
Treat the output as sensitive: it contains the local file URL and document text.
The reader does not manage retention of files saved by the caller.

| Command after `vault-read` | Behavior |
|---|---|
| `PDF` | Use PDFKit lines. Check pages with image or form resources, object markers, missing text or margin-only text with Vision. Preserve native lines where regions agree. |
| `--vision PDF` | Read rendered pages with Vision instead. Compare when a text layer looks incorrect or a native table lost structure. |
| `--xberg eng PDF` or `--xberg deu PDF` | Optional local text comparison. Never an automatic fallback. Requires an existing Xberg CLI and Homebrew Tesseract language data. |

Use `"$reader" --page 3 "$pdf"` for physical page 3. Add `--vision` after the number to force OCR.
The reader still opens and hashes the entire file. It extracts text and renders only the selected page.
Links retain the original page number. Invalid selections fail without output. Xberg cannot limit
processing to one page, so the reader rejects `--page` with `--xberg`.

Put `--json` first for any mode. The result holds `markdown` and `document`. The latter
contains `source`, the input `sha256` and ordered `pages`. Each page has a one-based
physical number, warnings and ordered blocks. Blocks record kind, method, text or table
rows, and confidence where available. Bounds use `[[x,y],[width,height]]` in normalized
crop coordinates from the lower left. Confidence is not a probability that a field is correct.

**Read a table conflict before using the value.** A marker such as **Review R2C3** refers
to row 2, column 3, counting the header as row 1. The labelled PDF and OCR readings follow
the table. Neither is the chosen value. A line crossing a cell or touching overlapping tables
stays separate as an unassigned PDF line.

The [table comparison](Sources/VaultIntakeKit/PDFReadingTables.swift) assigns a complete
PDF line only when one non-spanning cell contains it and no other cell overlaps it. It orders
the lines within each cell and compares the full readings after collapsing whitespace.
It treats straight and curly apostrophes (`'` and `’`) between letters as typography
when nothing else differs. Markdown keeps the PDF spelling. A lost apostrophe, prime,
changed sign, digit, case or word boundary still triggers a conflict.

For Vision tables, `rows` still holds OCR text, **not resolved values**. Check the same
zero-based position in `cells`. Each entry records bounds, whether the cell spans rows or
columns, and the assigned native lines with their page-local indices, bounds and text.
The status is `ocrOnly` (no line assigned), `agreement` (matching readings),
`typography` (apostrophe style only) or `conflict` (review both readings).
Both readings remain in JSON. Agreement is not verification.

Each Markdown page heading links to the original with `#page=N`. Moving the original breaks
the link. Check warnings and blank pages against the source. Heading, paragraph and
reading-order detection are heuristics. Inline images, decorative elements, overlapping text,
merged cells and multiple columns can mislead them. The first detected table row becomes
the Markdown header. Aligned words without detected cells stay plain text.

Whole PDFs have the same limits as Document Review. A single selected page may come from
a longer PDF. The file size limit still applies. The reader also checks protected paths, local file
availability and links before extraction. It refuses likely identity records using the scan
review hint. These checks do not classify all sensitive content. Do not pipe private results
into hosted tools.

The optional [Xberg comparison](Sources/VaultIntakeKit/PDFReadingXberg.swift) runs Tesseract
in a private temporary directory with network access denied. It requires numbered page
results, returns no geometry and removes the working copy on normal exit. The CLI fails if
the sandbox cannot start. A forced stop can leave temporary files behind.

Test with `swift test --package-path vault-intake --filter readingCopy`. Set
`SJEL_TEST_XBERG=1` to include the external engine on a synthetic PDF.

### Check a reading copy without printing its text

Build the release reader above. Run this local experiment for one approved page:

```sh
uv run --offline vault-intake/Experiments/check_reading.py --compare-ocr 3 "$pdf"
```

The [checker](Experiments/check_reading.py) reruns extraction. It checks the source URL,
page link and file fingerprint before running Poppler. It does not evaluate edits to a saved
Markdown file. Omit `--compare-ocr` to skip Tesseract. The comparison needs local German and
English language files. The subprocesses run with network access blocked. The result contains
counts only. A successful exit means the check ran, not that the reading is correct.

- **Coverage.** `dark_pixels` counts gray values below 182 at a 2,400-pixel long edge.
  Zero suggests a blank page at that resolution. Faint marks can escape this check.
- **Agreement.** `shared_tokens` counts words and numbers shared with Tesseract, including
  repeated occurrences up to the smaller count. It ignores case, order and punctuation.
  `also_native` counts non-table OCR tokens found anywhere in Poppler’s text.
  Neither measure proves a correct reading or a duplicate.
- **Tables.** The checker looks for visible rules across at least 95% of the detected span.
  It requires the expected grid dimensions and outer rules within 5% of the detected bounds.
  It assigns Poppler words to cells by their centers. No grid or no native words means no score.
  Compare `checked_grids` with `tables` before interpreting zero errors.
- **Cells.** `ordered` compares normalized tokens in sequence. `exact` keeps case, signs
  and punctuation but ignores differences in whitespace between words. Check discrepancies
  and unexpected fills against the original. A text layer can itself be wrong or incomplete.
- **Repetition.** `overlap_blocks` counts native blocks centered in a checked grid.
  `repeated_blocks` counts those whose entire normalized token sequence occurs in a cell.
  Check the original before removing anything.
- **Evidence.** `linked_lines` counts assigned native lines. The checker rejects reused indices.
  `cell_agreements`, `cell_typography` and `cell_conflicts` count the reader’s decisions.
  `confirmed_conflicts`
  counts flagged cells where Poppler also differs from OCR in the checked grid.
  Token counts use the OCR rows once, excluding the Markdown review notes.

### Compare conflicting cells visually

Run this only for an approved single page. It uses the same source, page and fingerprint
checks as the [count checker](Experiments/check_reading.py). No browser server is required.

```sh
review=$(uv run --offline vault-intake/Experiments/review_cells.py 3 "$pdf") &&
  if [ -n "$review" ]; then open "$review"; fi
```

The [review generator](Experiments/review_cells.py) skips typography. If OCR only
adds spaces between letters, it checks the whole cell against Poppler word positions
and a separate Tesseract crop (`deu+eng`). Only two matches remove the cell from
the queue. A missing tool or disagreement keeps it visible. This check does not
rewrite the reader’s Markdown or JSON. Use `--all` to audit every difference.

An empty queue prints a message to stderr and creates no file. Otherwise stdout
gives the path to a private HTML file in the Mac cache. The file contains the
entire selected page, cell crops and both readings.
Keep it outside synced folders. Remove it after review. The command does not schedule expiry.

Choose a reading only when it matches the print. Mark **Neither** for two wrong readings
or **Not sure** for unclear print. Change any choice before copying. **Copy choices**
copies cell IDs and decisions, not source text. Multiple tables have a table number.
The page does not submit or persist decisions. Closing the tab can lose them.

## Prepare PDF search on a quiet Mac

[Search preparation](Experiments/search_pdfs.py) reads filed PDFs into the private reading cache.
It never edits the originals. The [reading batch](#run-a-local-reading-batch) owns verification and expiry.
Build the [release reader](#read-one-pdf-as-markdown) and enable the expiry service first.

From the repository root, count eligible files without extracting text:

```sh
uv run --offline vault-intake/Experiments/search_pdfs.py
```

For a slow manual run, connect power and leave the lid open:

```sh
caffeinate -i uv run --offline vault-intake/Experiments/search_pdfs.py --run --cpu-percent 5
```

- Use `--vault` for another absolute vault path. The scanner uses `FILED` and the vault exclusions.
- The scanner waits for inactivity. It reads one PDF at a time at background priority.
- The CPU target covers the scanner and its reader, averaged across files on one core.
  It pauses between PDFs, not during a page. A single PDF can use more CPU.
- Activity, battery power or the `--hours` deadline stops the run between files.
  Press Control-C to interrupt it. Repeat the command to reuse verified readings.
- Check the final failure count. A count of eligible paths does not guarantee readable PDFs.
  Reopen the vault after a run so local search loads the new cache entries.

## Run a local reading batch

A [reading job](Experiments/reading_jobs.py) creates a disposable copy for each explicit
selection. It never searches a folder, files a document or writes a knowledge note.
Use only approved, downloaded PDFs. Build the [release reader](#read-one-pdf-as-markdown)
first. The visual comparison also requires a local `pdftoppm`.

Install the [expiry schedule](../shell/schedules/local.sjel.reading-expiry.plist)
before using the batch cache for private inputs. It runs at login and daily.
It does not read PDFs. The schedule needs the checkout and the existing offline uv runtime.

```sh
bash shell/schedules/install.sh local.sjel.reading-expiry
launchctl print "gui/$(id -u)/local.sjel.reading-expiry"
```

Set `pdf` to an approved whole PDF and `book` to a different PDF approved for page 3.
Omit either argument group if it is not approved. From the repository root:

```sh
jobs() { uv run --offline vault-intake/Experiments/reading_jobs.py "$@"; }
jobs run "$pdf" --page 3 "$book"
jobs verify "$pdf" --page 3 "$book"
jobs review "$pdf" --page 3 "$book"
```

| Command | Result |
|---|---|
| `run` | Read missing selections. Reuse verified jobs. Print job IDs, counts and hit status, not text or source paths. |
| `verify` | Require an existing job for each current source and setting. No extraction. |
| `review` | Verify all selections, render the selected originals and print the local HTML path. No new OCR. |
| `expire` | Remove expired jobs, views and abandoned temporary writes in this cache only. |

Repeat `--page N PDF` for several selections. List whole files first. Do not mix a
whole file and page selections for the same path. Use the same arguments on all
three calls. `--vision` forces Vision under a separate key. Xberg remains a
[single-file comparison](#read-one-pdf-as-markdown).

Open the printed HTML locally. Search names or extracted text. Select a table cell
to see its position on the original. Check the surrounding rows before marking
the page. **Matches** means the copy matches the print, not that any amount is due.
**Copy review** copies only file positions, page numbers and choices. Keep the
same selection order to interpret them. Closing the tab loses uncopied choices.
There is no training store or apply operation. The [cell comparison](#compare-conflicting-cells-visually)
can check a single disputed page more closely.

### Inspect a job

Each directory under `~/Library/Caches/Sjel/derive/readings-v1/` is private.
Use the printed job ID as its directory name. A batch is not one transaction.

| File | Meaning |
|---|---|
| `manifest.json` | Versioned selection, source URL, size and digest, physical pages, system build, Vision revision, languages, engine, layout and reader digest. The canonical JSON digest is the job ID. |
| `reading.json` | Ordered source pages, blocks, warnings and table evidence. |
| `reading.md` | Escaped reading copy with original page links. |
| `proposals.json` | Page checks, extraction methods, empty pages and table conflicts. No accepted values. |
| `receipt.json` | Completion, creation and expiry times in Unix seconds, elapsed milliseconds and file digests. A hit does not renew it. |

The reader’s `--snapshot` checks admission and hashes the entire file without
extracting text. The runner compares snapshots and page links, then publishes
the files together by directory rename. It rechecks current inputs on reuse.
A path change causes a miss to avoid stale links. These hashes detect stale
or damaged files. They do not authenticate a cache against a writer who can
replace both results and receipts. The system build and request revision do
not independently identify every Apple model asset.

### Recovery and expiry

- A failed input returns a nonzero batch status. Other completed jobs remain usable.
  No partial review opens. Retry the same selection after fixing the failed input.
- For a stale selection, run it again. For a damaged entry, inspect the reported
  input and its cache folder. Move only that derivative folder aside before rerunning.
  Never replace the original. The tool does not overwrite a damaged job.
- Split large previews into smaller selections. See `MAX_PREVIEW_PAGES` and
  `MAX_PREVIEW_BYTES` in the [runner](Experiments/reading_jobs.py). One process
  holds the cache lock. If busy, retry after the current command finishes.
- Every command sweeps the cache. Views inherit the oldest included creation
  time. The [lifetime](Experiments/reading_jobs.py) leaves one day for the daily
  sweep. A powered-off Mac cannot erase files. Check the schedule after waking.
  A nonzero exit warrants inspection. Links and unexpected files block deletion.
  Keep previews out of synced folders. Close open tabs when finished.
- To disable scheduled cleanup, first stop using private inputs and account
  for remaining derivatives. Run
  `bash shell/schedules/install.sh --uninstall local.sjel.reading-expiry`.

## Review and export PDFs

**PDFs:** In Sjel for Mac, open **Document Review** and choose one PDF (up to 150 pages and
100 MB). [PDFIntake](Sources/VaultIntakeKit/PDFIntake.swift) uses embedded text if it contains
even one letter or number. Otherwise Apple Vision reads German and English with document
recognition, then line OCR if needed. The iPhone document camera saves scans without waiting for OCR.

**Check the body, not just the footer.** A selectable page number can hide a scanned body
from OCR. Document Review keeps lines, not table cells. Check amounts against their labels in
the original. See the synthetic invoice comparison (private notes).
Xberg is part of [Notability recovery](notability-recovery/README.md), not the Document Review path.

1. Use the page picker to compare neighboring pages. **Suggested Cuts** jumps to an explicit
   restart of printed page numbering. Accept it or mark a different boundary with **Split Here**.
   Suggested cuts are not applied for you. Unnumbered bundles may need all-manual cuts.
2. The current part shows a possible filing area and the page and excerpt that support it.
   Weak or tied matches get no proposal. The tool does not choose a vault note or file anything.
   Areas in `documentAreas` of [FilingReview](Sources/VaultIntakeKit/FilingReview.swift) keep their originals in `~/Documents`.
3. **Export Copies → Searchable PDFs** creates a new review folder in a location you select.
   `source-pages.json` records the source filename and SHA-256, the original page range of each part,
   and any pages without verified embedded text. The input is never modified. Choose **Without
   Adding OCR** when an image-only copy is sufficient. Keep signed or interactive originals;
   split PDFs are working copies, not archival replacements.

Review and split don't require third-party tools. For searchable export, Sjel checks the
file PDFKit wrote, not whether Live Text works in a viewer. If PDFKit cannot embed text on a
readable scanned page, it tries local OCRmyPDF with English and German. Install this fallback
only where needed:

```sh
brew install tesseract-lang
uv tool install --python 3.12 'ocrmypdf==17.13.0'
```

A failed export with known missing text does not publish the review folder. Blank or unreadable
pages are listed in the receipt rather than described as searchable. The receipt does not
certify text coverage or accuracy. There is no upload, index or background intake.

**Obsidian mixed scans:** `swift build --package-path vault-intake --product vault-scan` builds
the read-only helper used by PDF Workbench. It accepts a single JSON request on stdin with
`root` (vault path), `source` and `candidates` (vault-relative PDFs), `compare` (explicit rescan
comparisons), and `useModel`. It returns exact scan-image matches, candidate rescan matches and
evidence-bearing groups. It reads no iCloud placeholders, protected paths or symlinks. Only
Obsidian can apply the resulting plan. Foundation Models is optional and stays local.
`vault-scan --searchable` instead accepts an assembled PDF on stdin and emits a verified
searchable copy on stdout. It uses the existing local OCRmyPDF fallback when text is missing,
preserves the scan image or verifies rendered appearance, and never publishes a vault file.

**Page overlap audit:** `vault-scan --pages` accepts a JSON object with `root`, `source`, and explicit `candidates`. Paths other than `root` are vault-relative. It uses the same path gates and never walks the vault or hydrates placeholders.

```sh
printf '%s\n' '{"root":"/path/to/Vault","source":"Archive/Example.pdf","candidates":["Archive/Other.pdf"]}' \
  | vault-intake/.build/debug/vault-scan --pages
```

The report distinguishes identical file bytes, equal page counts and ordered rendered/text matches, and partial overlap. It lists physical page numbers on both sides, including repeated pages in the source, and shows candidate pages without a verified source match. Blank or unrenderable pages do not establish page-level identity. Shorter versions and reordered pages are not full-document matches. Each report covers only the checked inputs and shows skipped candidates. Matching renders and extracted text at the audit resolution establish a reading match, not interchangeable PDFs: metadata, signatures, links, and other original evidence can differ. Use one canonical page reference for reading; preserve intact originals and get approval before any removal.

**Notability `.note`:** Start with [Notability recovery](notability-recovery/README.md) to recover
original assets, reconstruct ink and typed layers, and review byte-verified PDF variants locally.
Mac-only notebook reconstruction is separate from attachment recovery and from Obsidian filing.

### Compare several collections and extract reviewed pages

Use Python 3.13 or later. Choose a private local working folder outside all inputs and sync services.
Use only admitted roots. Name a snapshot directory explicitly to compare older copies.

```sh
python3 vault-intake/inventory/collection.py --root first="$FIRST" --root second="$SECOND" \
  --hold 'Identity' --exclude 'Fixtures' --output "$LOCAL/collection.jsonl"
python3 vault-intake/inventory/export_pages.py --output "$LOCAL" < "$LOCAL/plan.json"
```

The [inventory](inventory/collection.py) hashes supported document formats. Repeated `--exclude` and
`--hold` globs match a basename or `rootLabel/path` before descent, ignoring case.
Protected names contribute only to the summary. A held directory represents its entire subtree.
`ready` means the file could be hashed. It says nothing about permission to read or file it.
Rerun with the same output to reuse hashes by device, inode, size and timestamps.
Use a fresh output to force a new check. Treat paths, hashes and checkpoints as private.

Review the original and the existing page matches first. For `vault-scan --pages`, set
`candidateRoot` when the candidates live under another root. Check the skipped count.
Use the [exporter](inventory/export_pages.py) only for admitted plain scans. A plan for a
three-page scan with a separate record on the middle page looks like this.

```json
{"source":"/local/scan.pdf","sha256":"<source SHA-256>","parts":[{"file":"Letter.pdf","pages":[1,3]}],"held":[2]}
```

Each physical page belongs exactly once to an ordered part or to `held`.
Keep mixed-access bundles, encrypted files, signed originals and forms out of this workflow.
Poppler assembles copies and checks each render and extracted text against the source.
It adds no OCR. Inspect the result and retain the original for annotations and metadata.
The output folder contains the parts and a receipt. Repeating the plan verifies that folder.
Use [reviewed copies](../drive-publish/README.md#copy-reviewed-files) for cleared files only.

**Local identity review.** The default exporter refuses sources under Identity.
For explicitly authorized local review, use an existing directory named `Identity` under
`~/Library/Application Support/`. It must belong to you and have permissions `0700`.
Check that no custom sync service watches it. Keep restricted pages in `held`.

```sh
python3 vault-intake/inventory/export_pages.py --identity-review --output "$PRIVATE/Identity" < "$LOCAL/plan.json"
```

The same option keeps suspected identity pages from other folders in private staging.
The reviewed copy command rejects paths in Identity. An export grants no permission to upload.

### Compare one source with the vault

**Source inventory:** Compare an agreed folder or `.tar.gz` with the vault without extracting,
filing or changing either input. From the repository root:

```sh
uv run --script vault-intake/inventory/inventory.py --source "$SOURCE" --output "$REPORT"
```

The vault defaults to `SJEL_VAULT` or the iCloud vault; override it with `--vault`. The TSV
records hashes, byte counts and match evidence, and the summary groups missing bytes by folder
and extension. Credentials, caches, vault and repo metadata, backup folders, known app library
packages, placeholders and links are skipped. Folder inventories report an excluded folder at its
boundary; they do not enumerate its contents. Only `exact` denotes matching bytes; Markdown
matches are review hints, not approval to retire a copy. Keep the TSV and cache private and
outside both inputs. The per-vault cache in `~/Library/Caches/Sjel/vault-inventory/` reuses
hashes by path, size and mtime; use `--cache` with a fresh path to verify bytes without reuse.

**Admitted pairs:** For a mixed archive, skip the folder inventory. Supply a private JSON
manifest of explicitly admitted files, one path relative to each corresponding root:

```json
[{"id":"pair-01","source":"old/report.pdf","vault":"Library/report.pdf","snapshot":"Library/report.pdf"}]
```

```sh
uv run --script vault-intake/inventory/compare.py \
  --source "$SOURCE_ROOT" --vault "$VAULT_ROOT" --snapshot "$SNAPSHOT_ROOT" \
  --pdf-scan "$PWD/vault-intake/.build/debug/vault-scan" < "$PRIVATE_MANIFEST"
```

Use real directories, not aliases; resolve the regular snapshot's `latest` link to its named
directory before invoking the tool. The snapshot root must be separate. Include only admitted
files and use opaque IDs. The command never walks a directory or writes to any of the roots.
It does not use a hash cache. The JSON receipt includes IDs, not filenames, hashes or text; keep
it local regardless. Excluded paths, symlinks, placeholders, changed files and unreadable inputs
stop that pair. Exit 1 means a pair's byte check
was blocked or unavailable, not that the compared files differed.

`sourceVault` and `vaultSnapshot` are independent SHA-256 comparisons. On different Markdown
files, normalized-body relations and bounded token similarity are evidence for review only:
frontmatter, formatting and link targets can differ. On different PDFs, `--pdf-scan` optionally
uses the page overlap audit above across the two explicit roots, with the same PDF
restrictions. An extensionless legacy source is eligible for that audit only when its filename
matches its SHA-256. `reading.relation: unavailable` does not invalidate a completed byte check
or imply page equivalence. No result approves filing, retirement or a backup restore.

**Legacy Sjel intake:** The CSV sorter still previews one reviewed staging subfolder, but no
longer extracts partial PDF text. PDF rows stay staged for Document Review. Run it from anywhere:

```sh
python3 ~/Developer/sjel/vault-intake/sort-imported-documents.py plan --subfolder NAME
```

It defaults to the iCloud vault. `--vault PATH` selects another vault or a fixture;
`--state-dir PATH` selects a private directory for the CSV. Nothing is moved.

**Other formats:** Check the [Sjel tool index](../README.md) for an existing format-specific
owner. If there is no documented tool, preserve the original and test a local, format-native
read or export on one admitted copy before considering a batch. Do not assume PDF OCR can
recover structured data, original media, handwriting layers or interactive document features.

**Verify:** `swift test --package-path vault-intake` generates a text PDF, a German scan, and a
mixed bundle. To include independent text extraction from a searchable export, install the
fallback above and have Poppler's `pdftotext` on `PATH`, then run
`SJEL_TEST_OCR_EXPORT=1 swift test --package-path vault-intake` from the repository root.

The side-by-side boundary review and preservation of source pages follow the original Sjel's
`apps/gpui/ui/src/documents/split_picker.rs` at `8f6ffa59`. The current app doesn't use the retired project's code,
services, or document catalog.
