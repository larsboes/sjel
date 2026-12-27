# Item records

The web app owns Gear (private notes). Since `v2026.12.24`, the native apps
read and write its records. This tool only handles the earlier trial in
`~/Library/Mobile Documents/iCloud~io~github~larsboes~sjel/Documents/Gear/`.
It does not compare the notes with the live app.

## Earlier releases only

Run from the repo root. The tool never writes to the vault.

```sh
uv run --locked --directory item-records python item_records.py preview   # what the records would hold, writes nothing
uv run --locked --directory item-records python item_records.py compare   # every difference between notes and records
```

Each command exits 1 when it finds a problem or a difference. `create` is only for fixtures. It refuses the default vault and iCloud Gear paths.
To go back to the notes, quit Sjel on both devices and move the `Gear` folder to the Trash. Run `compare` first: no difference means that the notes hold everything.

Set `SJEL_VAULT` and `SJEL_ITEM_RECORDS` together to use test folders.

## Packing list

`Packing.json` beside the `Gear` folder holds the chosen kinds of trip and the names of the packed items. It has no copy in the vault.
The apps still use it.

## Format

[sample.json](sample.json) is the example that the tests read.

- `schema` is the format number. An app refuses to change a record with a higher number.
- `id` is the item's `sjel_id`, or a new UUID.
- `note` is the path of the note in the vault.
- `fields` holds the note's properties, without `type` and `categories`. Numbers, lists and true or false keep their type.

## Test

```sh
uv run --locked --directory item-records python -m unittest discover -s .
```
