# Travel

Imports Google Saved lists into [Sjel places](../web/README.md#records). The commands never read or write vault notes.
Use the Sjel release with `save_for_trip` before importing. A dry run reads the app. Add `--write` to apply the result.

```sh
./travel/travel saved-import ~/Downloads/Takeout/Saved/London.csv --city London
./travel/travel geocode --near London --trip <trip-id>
./travel/travel timeline-visits ~/Downloads/location-history.json --from 2027-05-01 --to 2027-05-04
uv run python -m unittest -v test_travel   # from travel/
```

Put `--app <url>` before the command to override `~/.config/sjel/web-url`. Use HTTPS, or HTTP on localhost.
For `--trip`, copy the ID from the app address after `/trips/`. A title or a note path is not a trip ID.
`--state-dir` overrides
`$SJEL_TRAVEL_STATE_DIR`, then `~/.local/state/sjel/travel`.

## `saved-import`: one Saved list, repeatable

Export the list from [Google Takeout](https://takeout.google.com/), product **Saved**. Each
list is one CSV. [Google's schema](https://developers.google.com/data-portability/schema-reference/save)
lists title, note, URL, tags and comment, with no coordinates and no Place ID.

The key is the Google CID. It comes from `cid=` in the URL, or from the second hex number
in `…!1s0x…:0x…`, converted to decimal. A row without a CID matches by place name only. The import stops on ambiguous names or conflicting CIDs.

| Result | What `--write` does |
|---|---|
| `create` | Creates a place with the summary, comment, Google CID and URL. With `--trip`, saves it for that trip. |
| `link` | Only with `--trip`. Saves the place for that trip and fills missing Google CID and URL fields. |
| `ok` | Nothing. The place is already on the trip, or it exists and there is no `--trip` |
| `gone` | Only with `--trip`. Nothing. The place is on the trip but not in this CSV. A place from another list also shows here |

Saving a place for a trip does not schedule it. Existing summaries, coordinates and text stay unchanged.
Each write is separate. If the app refuses a stale revision or the connection fails, run another dry run.
Completed writes remain in Sjel. Check what remains before using `--write` again.

## `geocode`: coordinates from OpenStreetMap, confirmed by you

For each place without coordinates, or only those of `--trip`, the tool queries
[Nominatim](https://nominatim.org/release-docs/latest/api/Search/) with the place name and
its `city` (or `--near`). It shows up to 3 candidates with their distance from `--near`.
With `--write`, you pick a number or press Enter to skip. A pick saves `coordinates` and
records the OpenStreetMap object in `osm_url`. That link also gives the
[ODbL attribution](https://www.openstreetmap.org/copyright).

Only the place name and city leave the Mac. Requests follow the
[usage policy](https://operations.osmfoundation.org/policies/nominatim/): at most one per
second, an identifying User-Agent, and a local cache in the state directory.

## `timeline-visits`: recorded visits, kept apart from the plan

Export Timeline on the phone: Google Maps → profile → **Settings** → **Location &
Privacy** → **Export Timeline data**
([Google](https://support.google.com/maps/answer/6258979?co=GENIE.Platform%3DiOS&hl=en)).
Set a date range. People report exports that hold only the current day
([forum](https://support.google.com/maps/thread/334584618)).

It reads visits from both known shapes:

- `semanticSegments` with `"lat°, lon°"` strings ([format notes, third-party](https://dawarich.app/blog/whats-inside-your-google-timeline-export/))
- a top-level list with `"geo:lat,lon"` strings. This iOS shape is not tested with a
  real export yet.

It keeps visits that overlap the days of `--from` and `--to`, or the dates of the selected trip, using the local
date in each timestamp. It matches each visit to the nearest place within `--radius`
(default 100 m). Saved CSV rows have no Place ID, so matching uses distance.

With `--write`, both files stay in `<state-dir>/timeline/<trip ID or days>/` (mode `0700`):

- `visits.csv` contains only matches: start, end, Sjel place ID and Google place ID. It contains no coordinates.
- The raw export stays outside the vault and Git. Never send it to an external service.

Visits do not change the plan or mark a place as visited.
