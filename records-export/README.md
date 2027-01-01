# Records export

Turns the item, place, person and trip notes of the vault into one JSON bundle for the web app.
The bundle follows the contract in Homelab web (private notes).

- It never writes to the vault, never downloads a note from iCloud and never sends anything.
- It prints totals only, because the notes describe other people. The names go to the file of `--details`.
- It does not list `Inbox` and the old `Resources/Inbox`. A link to a note there counts as unresolved.

## Use

Run from the repo root. `export` needs a private folder outside iCloud and outside every Git repository.

```sh
uv run --locked --directory records-export python records_export.py preview    # totals and problems, writes nothing
folder="$(mktemp -d)"
uv run --locked --directory records-export python records_export.py export --out "$folder/bundle.json"
uv run --locked --directory records-export python records_export.py compare "$folder/bundle.json"
```

- `--details FILE` works with each command. It writes the note behind each problem and each difference to a new private file.
- **Do not open the details or the bundle with a hosted agent.** Delete both after the import.
- `--only trips` works with each command. The bundle then has the trips and the places that their stops or links use, and no
  item, no person and no other place. Use it for the import and the `compare` of the same bundle. A trip that uses a place
  without a record gives the error `place_missing`. An unresolved link without a folder can also mean a place, so the output counts these links.
- `--only items` gives the items alone. Their links keep the ID of a place or a person, but not its record.
- [`web/move-records`](../web/move-records) compares one kind with the web app, sends it and moves it.
- The exit code is 0 without a finding, 1 for an error in the notes or a difference, and 2 when the tool refuses or fails. Warnings alone give 0.
- Set `SJEL_VAULT` to use a test vault.

## Field mapping

| Bundle | Comes from |
|---|---|
| `items`, `places`, `people` | Notes of type `item`, `place` and `person` in `Atlas/Items`, `Atlas/Places` and `Atlas/People`, with subfolders |
| `trips` | Notes of type `event` in `Atlas/Events/Trips` |
| `id` | `sjel_id`, else a UUID from the path of the note |
| `source` | The path in the vault |
| `name` | The file name. A trip uses its `title` when it has one. |
| `fields` | Every property. A date stays the text of the note. |
| `text` | Everything below the properties, unchanged |
| `links` | Each wikilink to a record: `in` (the property, or `text`), `text` (the original link), `id` |
| `days` | Notes in the trips folder with a `day` number that link to exactly one trip |
| A day's `date` | Its `date`, else the start of the trip plus `day` |
| A day's `title` | The part of the file name after ` - ` |
| A day's `stops` | Places in the order of the text, once each. The place must name the trip in `trips` and must not be a hotel. |

`links`, and `source` and `fields` of a day, are additions to the contract.

- A link without one clear target has `id: null` and a `problem`: `unresolved` or `ambiguous`. The tool does not choose, although Obsidian opens the nearest note.
- A link to a file outside the bundle has no entry in `links`. It stays in `fields` or `text`.
- A number that JavaScript cannot hold exactly stays text. So does a number with a leading zero, such as `0042`.
- `days` holds only the days that have a note.
- Properties are sorted by name. Their order in the note is not kept.

**An ID from the path changes when the note is renamed or moved.** The import then sees one removed and one new record.
`compare` reports such a pair as `renamed` when nothing else changed. Do not rename notes between the export and the import.

**Do not add or change a `sjel_id` after the first import.** The note then has a known path with a new ID, and the web app refuses the whole bundle.

## Problems

An error stops `export` and `compare`, so a note that is missing on this Mac never looks deleted. A warning names what is not in the bundle or needs a look.
`ERRORS` and `WARNINGS` in [records_export.py](records_export.py) list every type.

## What stays in the vault

- Original documents, tickets, photos and every other file that is not a note. The preview counts them.
- Hub notes and notes of another type, such as the packing list and the logistics note of a trip. The preview counts them as `hub_stays` and `note_stays`.
- The journal and everything else outside the four folders.

The text of the exported notes is in the bundle. It can hold a booking code or a memory that someone wrote there.

## Test

```sh
uv run --locked --directory records-export python -m unittest discover -s .
```

[sample.json](sample.json) is the example bundle for the web app. Everything in it is invented. The tests check that it matches the exporter.
Set `WRITE_SAMPLE=1` for one test run to write it again after a change of the format.
