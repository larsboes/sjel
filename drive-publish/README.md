# Drive publish

Publishes selected vault notes to a private Google Drive folder as native Google Docs, so
Gemini on the iPhone can answer from them without an attachment. Stdlib-only Python. Every
run is a dry run until you add `--write`.

The vault stays the source of truth. The tool never writes to the vault and never deletes a
Doc. It skips a Doc that someone edited in Drive. The design and the Gemini test are in the
private notes, `Projects/LifeOS/Vault/Vault.md`, section "Google Drive for Gemini".

```sh
./drive-publish/drive-publish            # show what would change
./drive-publish/drive-publish --write    # create and update Docs
uv run python -m unittest -v test_drive_publish   # from drive-publish/
```

`--vault` overrides `$SJEL_VAULT`, then the iCloud vault. `--state-dir` overrides
`$SJEL_DRIVE_PUBLISH_STATE_DIR`, then `~/.local/state/sjel/drive-publish`.

## What goes to Drive

The default scope covers Knowledge only. Places now live in Sjel. Do not publish the archived place notes or the app records.
Documents already on Drive stay there until separately reviewed.

`~/.config/sjel/drive-publish.json` holds the Drive folder ID, the last part of the folder's URL. Copy
[`config.example.json`](config.example.json) there and edit it. A `folder_id` in a file passed with `--scope` overrides it.
[`scope.toml`](scope.toml) names the vault folders to publish. Only `.md` notes go. Paths that start with a dot stay out. The tool then asks Git
which paths the vault history exclude list (`~/Developer/.vault-history.git/info/exclude`)
ignores, and leaves those out. That list already keeps out `Areas/Identity/`, `_private/` and
the credentials inbox. Gated paths therefore have one source.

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

Not built yet: changes from Drive back into the vault. The plan for them is in the vault note.
