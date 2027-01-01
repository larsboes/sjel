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

## Each night

`shell/schedules/install.sh local.sjel.drive-publish` loads the job. It collects and then publishes at 20:30, before the vault backup.
The log is `~/Library/Logs/sjel-drive-publish.log`. A failure shows in **Needs You** in Sjel and goes away after the next good run.

**After an update of `gog`**, macOS can ask again for access to its login. The job cannot answer, so it reports a keyring timeout.
Run `gog auth list` in a terminal and choose **Always Allow**.
