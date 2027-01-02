# Drive publish

Publishes selected vault notes to a private Google Drive folder as native Google Docs. An agent with a Drive
connection, such as Claude or Gemini on a phone, can then answer from them. What an agent saves in a second folder
comes back into the vault inbox. Stdlib-only Python. A run is a dry run until you add `--write`.

The vault stays the source of truth. Publishing never writes to the vault and never deletes a Doc. It skips a Doc that
someone edited in Drive. The design and the Gemini test are in the private notes,
`Projects/LifeOS/Vault/Vault.md`, section "Google Drive for Gemini".

```sh
./drive-publish/drive-publish                    # show what would change
./drive-publish/drive-publish --write            # create and update Docs
./drive-publish/drive-publish collect            # show what waits in Drive for the vault inbox
./drive-publish/drive-publish collect --write    # add it to the inbox
./drive-publish/drive-publish nightly            # both with --write, and a notice when something fails
uv run python -m unittest discover -s drive-publish
```

`--vault` overrides `$SJEL_VAULT`, then the iCloud vault. `--state-dir` overrides
`$SJEL_DRIVE_PUBLISH_STATE_DIR`, then `~/.local/state/sjel/drive-publish`.

## What goes to Drive

The default scope covers `Knowledge/` without its `Coursework/`, and `Library/`. Places now live in Sjel. Do not publish the archived place notes or the app records.
Documents already on Drive stay there until separately reviewed.

`~/.config/sjel/drive-publish.json` holds the two Drive folder IDs. An ID is the last part of the folder's URL. Copy
[`config.example.json`](config.example.json) there and edit it. A `folder_id` in a file passed with `--scope` overrides it.
[`scope.toml`](scope.toml) names the vault folders to publish. Only `.md` notes go. Paths that start with a dot stay out. The tool then asks Git
which paths the vault history exclude list (`~/Developer/.vault-history.git/info/exclude`)
ignores, and leaves those out. That list already keeps out `Areas/Identity/`, `_private/` and
the credentials inbox. Gated paths therefore have one source.

**A note with a key or token stays here.** [gitleaks](https://github.com/gitleaks/gitleaks) checks each new or changed note before it goes out.
The run shows such a note as `held` with the name of the rule, never the value. Without gitleaks nothing is published.

Google access goes through the installed `gog` CLI and its keychain login. Gemini reads Docs,
not raw Markdown, which is why each note becomes a Doc
([Gemini and Workspace](https://support.google.com/gemini/answer/15229592?co=GENIE.Platform%3DiOS&hl=en)).

## How a note becomes a Doc

| In the note | In the Doc |
|---|---|
| Properties | A "Properties:" list under the title. `icon` and `cssclasses` stay out |
| `[[Note]]`, `[[Note\|alias]]`, `[[Note#Part]]` | The plain text `Note`, `alias`, `Note › Part` |
| `![[photo.jpg]]`, `![](…)` | Left out. No image leaves the vault |
| `![[View.base]]`, a `base` or `dataview` code block | One line that names the view. Drive cannot run it |
| `![[Other note]]` | `(see note: Other note)`. Its Doc is separate |
| `> [!info] Title` | `> **Info:** Title`. A custom type, such as `trip-leg`, keeps only its title |
| `%% comment %%` | Left out |

The Doc title is the note name. When two notes in scope share a name, both titles get the
parent folder: `Notes (London)`. A line under the title gives the vault path and says that
edits in Drive are not kept.

## Updates and conflicts

`docs.json` in the state directory maps each note to its Doc ID, a hash of the rendered note,
and a hash of the Doc text as Drive returned it after the last write. A run compares the hashes:

| Result | What `--write` does |
|---|---|
| `create` | Creates the Doc in the scope folder |
| `update` | Replaces the Doc text in place (`gog docs write --replace --check-orphans`) and keeps the Doc ID |
| `ok` | Nothing |
| `stale` | Nothing. The note left the scope or the vault. Delete its Doc in Drive if you do not want it |

Before an update, the tool reads the Doc text again. If its hash differs from the stored one,
someone edited the Doc in Drive. Drive `modifiedTime` cannot show this: it moved by 1 to 2
seconds on 8 of 48 new Docs that nobody touched (measured on 2026-12-08). The tool skips that Doc and exits with code 1. To keep the
edit, copy it into the note. Then delete the note's entry from `docs.json` and run again. When you delete a
Doc in Drive, the next run creates it again. `--check-orphans` blocks a replace that would detach open
comments.

A failed Drive call stops only that Doc. The run goes on and exits with code 1. A write can
time out and still reach Drive, so after a failed update the tool forgets the Doc text. The next
run then rewrites that Doc without the edit check.

The tool saves `docs.json` after each Doc, so a run that stops halfway continues from there.
When you change the render rules, raise `RENDER_VERSION` in `drive_publish.py`. The next run then
rewrites every Doc once.

A run stops when the login fails, when the folder is in the trash, and after `MAX_FAILURES_IN_A_ROW` failed Docs.

**A new folder.** `docs.json` belongs to one folder, and an `ok` note is not looked up in Drive. When you change `folder_id`, rename
`docs.json` first. The next run then creates every Doc in the new folder.

## From Drive to the vault inbox

An agent saves a learning as a Google Doc, `.md` or `.txt` file in the folder `inbox_folder_id`. `collect` adds each one as a
note to `Inbox/`, with its link and a warning that nobody checked it. The owner files it.

- It never changes an existing note and changes nothing in Drive. You can empty the folder at any time.
- A file that was edited later comes as a second note. `collected.json` in the state directory remembers what arrived.
- Files of other owners, pictures, PDFs and very long texts stay in Drive and are reported. It reads the newest `MAX_FILES`.
- **Nothing in the text runs or loads.** A note from outside can hold instructions for an agent or a block that an Obsidian plugin runs.
  `defuse` turns embeds and pictures into links, shows active HTML as text, and marks unknown code blocks as `text`.
  It does not judge the content, so read a note before you or an agent act on it.

## Documents out of the vault

`documents` moves the originals of one vault folder to `~/Documents`, which Google Drive for desktop syncs. Notes stay, and each link to
a moved file then opens it in Drive, on the Mac and the phone.

```sh
./drive-publish/drive-publish documents Areas/Travel                       # show what would move
./drive-publish/drive-publish documents Areas/Travel --skip '*/Exports/*'  # leave some files
./drive-publish/drive-publish documents Areas/Travel --write               # move them
```

1. It copies each file to the same path without the first folder: `Areas/Travel/2031/Ticket.pdf` becomes `~/Documents/Travel/2031/Ticket.pdf`.
   Another file at that place stops the run.
2. It waits until Drive holds the same bytes (MD5). If some are late, nothing leaves the vault. Run it again later.
3. It changes the links in all notes of the vault and of `link_folders`, and keeps each changed note as it was in `documents-before/` of the state directory.
4. It moves the originals to the Trash as one folder, with their old paths, and removes empty folders.

- **What stays:** pictures that a note shows, tables and pages that a block in a note uses (`data: ./2031.csv`), files on a canvas, notes, bases and what `--skip` names.
- **A link to a page** opens the whole file, and the page stays as words, because a Drive link cannot name a page of a PDF.
- **A link by name only** stops the run when several files have that name. Give it the full path first.
- **Settings** in `~/.config/sjel/drive-publish.json`: `documents_folder_id` is the folder below **Computers** in Drive. `link_folders` are other folders with notes.
- `documents.json` in the state directory maps each path to its Drive ID. An ID survives a rename or a move, but not a new upload.

Everything in the folder uploads at once. So check first that no file with a secret is in it.

### Copy reviewed files

Use [file_review.py](file_review.py) for selected files and split scans. It keeps sources and notes intact.
Use Python 3.13 or later. Save a private JSON list outside synced folders, with one entry per file.

```json
[{"source":"/local/Letter.pdf","target":"Housing/2031/Letter.pdf","sha256":"<source SHA-256>","reviewed":true}]
```

Review each page for access restrictions before setting `reviewed`. The path filter alone cannot detect secrets.
Keep identity papers in a separate plan. A copy to Documents can start a Drive upload immediately.

```sh
python3 drive-publish/file_review.py "$PLAN"
python3 drive-publish/file_review.py "$PLAN" --write
python3 drive-publish/file_review.py "$PLAN" --verify-drive "$LOCAL/links.json" --verify-bytes
```

Preview checks paths, hashes and conflicts. A stopped batch can leave complete copies.
Run the same plan again to skip byte-identical targets. A different file blocks the copy.
Drive verification needs `gwscli` access to search files and download content.
Use a new report path each time. Without `--verify-bytes`, the report checks only paths and sizes.
Match verified targets to their [page receipts](../vault-intake/README.md#compare-several-collections-and-extract-reviewed-pages)
before linking from notes. Label the page within the new part. Preserve links to the original for held pages.

**Identity papers require owner approval.** Exclude credentials, including PIN letters and recovery codes.
After the owner approves a PDF, set both `reviewed` and `identity_approved` to `true` for that entry.
Use a PDF target under `Identity/`. The command checks PDF headers and paths. Review the contents separately.
Pass `--approved-identity` for preview, copy and verification. A mixed plan stops before any file is copied.

```sh
python3 drive-publish/file_review.py "$IDENTITY_PLAN" --approved-identity
python3 drive-publish/file_review.py "$IDENTITY_PLAN" --approved-identity --write
python3 drive-publish/file_review.py "$IDENTITY_PLAN" --approved-identity --verify-drive "$LOCAL/identity.json" --verify-bytes
```

## Each night

`shell/schedules/install.sh local.sjel.drive-publish` loads the job. It collects and then publishes at 20:30, before the vault backup.
The log is `~/Library/Logs/sjel-drive-publish.log`. A failure shows in **Needs You** in Sjel and goes away after the next good run.

**After an update of `gog`**, macOS can ask again for access to its login. The job cannot answer, so it reports a keyring timeout.
Run `gog auth list` in a terminal and choose **Always Allow**.
