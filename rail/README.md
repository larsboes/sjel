# Rail

Standalone German rail CLI for through-ticket planning, empirical Deutsche Bahn
punctuality stats, and checking Sparpreis quotes from archived trip notes on request.
The default schedules exclude the archive. Install `local.sjel.rail-sparpreis` explicitly only to monitor the old tables.

Runs on pure Python 3 standard library (Python 3.12+, no required dependencies).
Optional `duckdb` enables direct `.parquet` ingest for punctuality archives.

## Usage

```sh
cd ~/Developer/sjel/rail

# 1. Compare through-ticket journeys against an arrival deadline and preferred budget
./rail search --from "Köln Hbf" --to "Frankfurt (Main) Hbf" --arrive-by 2027-03-14T11:00
./rail search --from "Hamburg Hbf" --to "München Hbf" --arrive-by 2027-03-14T15:00 --max-eur 80

# Use an authorized HAFAS-compatible provider for its own fare quotes
./rail journey --base-url "$SJEL_RAIL_JOURNEY_URL" --from 8002549 --to 8000261 --direct --json

# 2. Empirical punctuality (from piebro/deutsche-bahn-data CSV/JSON/SQLite/Parquet extracts)
./rail punctuality ingest ~/Downloads/db-2026-10.csv
./rail punctuality "ICE 572"
./rail punctuality "Hamburg Hbf" --json
./rail punctuality --station "Hamburg Hbf" --train "ICE 572" --threshold 6

# 3. Archived fare tables only
./rail sparpreis-watch --vault /path/to/archive --base-url "$SJEL_RAIL_JOURNEY_URL"
./rail sparpreis-watch --vault /path/to/archive --dry-run
./rail sparpreis-watch --vault /path/to/archive --notify
./rail sparpreis-watch --vault /path/to/fixture --fixture /path/to/fares.json --json

# 4. Commute resilience & P90 recommender (corridors from ~/.config/sjel/rail.json)
./rail commute check                  # morning commute P90 verdict + writes commute-latest.json
./rail commute check --reverse        # evening commute (work → home)
./rail commute log                    # record live snapshot into commute.sqlite
./rail commute stats --days 30        # empirical P90 delay & transfer confidence per corridor

# 5. Nationwide P90/P95 reliable route planner (any A → B, dual rail-only search, arrive-by)
./rail reliable --from Home --to FRA --arrive-by 14:30 --confidence 95
./rail go --from-coords 50.9413,6.9583 --to Work
./rail bailout --from "Köln Messe/Deutz" --to Work --gap 6 --delay 8
./rail record-trip --from Home --to Work --planned 60 --actual 68

# 6. Legs of a ticket (.ics, DB text, or mail-triage Gmail MIME JSON), and the Sjel trip index
./rail trip list
./rail trip import ~/Downloads/db-ticket.ics
./rail trip import --from-mail < messages.json
```

`python3 rail.py ...` and `uv run rail.py ...` work identically.

## Transfer estimates

`rail search` shows the estimated chance of making each supported rail transfer.
It highlights the highest estimate among comparable single-transfer options.
With `--arrive-by`, Rail shows journey options that meet the deadline in the
returned timetable. It recommends the latest good one that arrives at least
`MIN_MARGIN_MINUTES` (`rail.py`) before the deadline. Good means, in this order:
within the budget, one ticket, direct, the best transfer estimate, no change
shorter than the boarding allowance. If the first answer has no option with this
margin, Rail searches once more with the earlier deadline. If there is still none,
it recommends the largest margin and says that it is small. `--max-eur` gives priority to quotes within the
preferred budget and reports each option's budget status (`within_budget`,
`over_budget`, or `unpriced`) in JSON and next to the recommendation. The first
option is a recommendation based on those inputs.

For that option, Rail also searches for a later departure from the origin or
first transfer station and reports whether it still meets the deadline. The
backup is a timetable option. Check whether the original ticket covers it.

The CLI uses `~/.cache/sjel-rail/boosted-history.sqlite` with
`~/.cache/sjel-rail/history.sqlite` as its empirical fallback. Use `--history` to
choose a lookup. [Build the lookup and reproduce the backtest](model/README.md).

Estimates use planned local times and the boarding allowance and gap range set in
the [transfer backtest](model/results/transfer-cohort.json). Each probability
covers one station transfer. Journeys with more than one change get an estimate
for each eligible transfer. The [calibration plot](model/results/transfer-calibration.svg)
compares the probabilities with DB's published times and cancellations.

The backup search prefers an option that meets the deadline, then one without a change shorter than the boarding
allowance, then the earliest arrival.

## Tickets

`trip list` reads `GET /api/trips` from the address in `~/.config/sjel/web-url`. JSON uses the index fields `id`, `title` and `editable`.
It never infers train counts from transport items. Only `trip list --vault <folder>` reads archived notes and reports the old counts.

bahn.de sells FlixTrain for journeys from 2026-12-13, so its booking link also works for these trains
([DB](https://www.deutschebahn.com/de/presse/pressestart_zentrales_uebersicht/deutsche-bahn-und-flixtrain-schliessen-vertriebsvereinbarung-14098862)).
A journey with DB and FlixTrain gets a separate ticket for each part, and a delay counts for each part alone
([Öko-Test](https://www.oekotest.de/geld-versicherungen/wer-mit-flixtrain-fahren-will-kann-seit-heute-auch-bei-der-bahn-buchen_602357_1.html)).
`ticket_issuers` lists who issues them, from the operator in the timetable and the table `OWN_TICKETS` in `rail.py`.
An operator that is not in the table counts as DB. Two issuers rank below one.

## Search service

`service.py` gives the web app the same search over HTTP on a Unix socket. It uses only the standard library and four files:
`service.py`, `rail.py`, `imtakt.py` and `connection_risk.py`.

```sh
python3 service.py /tmp/sjel-rail.sock
curl --unix-socket /tmp/sjel-rail.sock http://rail/v1/search -H 'Content-Type: application/json' \
  -d '{"from": "Köln Hbf", "to": "München Hbf", "arrive_by": "2027-01-12T15:00"}'
```

| Request | Answer |
|---|---|
| `POST /v1/search` with `from`, `to` and `arrive_by` or `when`. Optional: `from_id`, `to_id`, `max_eur`, `direct` | The JSON of `rail search`, with `schema_version`, `observed_at`, `source`, `history` and `boarding_minutes`. With a deadline also `min_margin_minutes` |
| `POST /v1/stations` with `query` | Railway stations with `id` and `name`. The provider forgives `Koeln` and partial names. |
| `GET /healthz` | `{"status": "ok"}` |

- **Differences from the CLI:** it also recommends an option for `when`, it leaves out trains that have left, and `max_eur` works with both times.
- **No transfer estimates:** `history` is always `none`, so `hold_probability` is always null.
- **Times:** a time without an offset is German time. In the hour that repeats in autumn it is the first one.
- **Limits:** one search at a time, `SEARCH_SECONDS` for all calls of a search, `MAX_BODY_BYTES` for a request. A search that hangs keeps
  its slot until it ends.
- **Errors:** `{"error": <code>, "field": <name>}`. `busy` is 429, `timeout` 504, `provider` 502, `unknown_station` 422, and wrong input 400.
- **Backup:** `backup_checked` is false when the lookup failed. Then a missing backup says nothing about the timetable.
- **Privacy:** the log holds the status and the duration of each search, never a station or a time. The provider sees both.
- **Access:** the socket is open to its owner and group only.

## Trip note table format

Trips live in the [web app](../web/README.md#trips), which has no fare watch yet. `sparpreis-watch` reads only the trip notes that are still under `Atlas/Events/Trips/` in the Obsidian vault.
Give `--vault` explicitly to scan archived notes. Sjel has no watch targets. Rail never sends app trips to fare providers.

A watch is a table in such a note (mirroring Sjel's flight-table
convention in [Sjel for Mac](../mac/Sjel/README.md)):

```markdown
| Route | From | To | Date | Max EUR |
|---|---|---|---|---|
| Outbound | Hamburg Hbf | München Hbf | 2027-03-14 | 49.99 |
| Return | München Hbf | Hamburg Hbf | 2027-03-18T14:00 | 59.99 |
```

- `Date` accepts `YYYY-MM-DD` (defaults to `08:00` departure) or `YYYY-MM-DDTHH:MM`.
- `Max EUR` accepts `49.99`, `49,99`, `€49.99`, `49.99 EUR`, or blank (tracks drops only).
- Optional columns `Time` (or `When`) and `Direct` (`yes` / `true`) are recognized when present.
- Non-rail tables (such as flight tables) and past dates are skipped automatically (pass
  `--include-past` to inspect past dates).

## Private places and commute

`~/.config/sjel/rail.json` holds the stations for `Home` and `Work`, the commute corridors, and the motorway section
that slows the buses. Copy [`config.example.json`](config.example.json) there and edit it.
`commute` fails without corridors. The other commands need the file only for `Home` and `Work`.
Only with `--vault` does `Atlas/Places/Transit.md` override these aliases. Move any aliases you still use into the config.

## Data ownership and boundaries

- **The web app owns trip plans.** Rail never writes to the vault. `rail trip new` and `rail trip import --write` stop and
  say where trips are. Symlinks and `Archive` folders are skipped.
- **Local operational state stays outside Git and outside the vault**, under
  `~/.local/state/sjel/rail/` (override with `SJEL_RAIL_STATE_DIR`, `--db`, or `--state`):
  - `punctuality.sqlite`: local cache built from `punctuality ingest`.
  - `sparpreis-state.json`: last observed price, lowest seen price, and timestamped
    observation `history` per watch entry.
- **No LaunchAgent.** Run the commands manually or schedule them. Only the [search service](#search-service) keeps running. It stores nothing.

## Limits and caveats

- **Journey source**. ImTakt is the default for `rail search` with station names.
  It supplies scheduled journeys and booking links. Rail shows a price where the
  provider returns a retailer quote. `--base-url` selects an authorized HAFAS-compatible
  provider and supports EVA IDs. `sparpreis-watch` requires `--base-url` or
  `SJEL_RAIL_JOURNEY_URL` for live checks (or `--fixture` / `--dry-run`). `--fixture`
  selects offline replay.
  [ImTakt API](https://imtakt.dev/http-api) · [Timetable attribution](https://imtakt.dev/bildnachweise)
- **Live source**. `commute`, `reliable` and `bailout` use [Transitous](https://transitous.org/sources/), run by volunteers.
  It receives the stations or coordinates and the time. Use station names, because it has no EVA numbers.
  Do not run these commands in a short loop. `--base-url` selects a HAFAS-compatible provider instead.
  A corridor whose lookup fails shows **Lookup failed** with the reason.
- **Transfer evidence**. Rail uses planned times, a station EVA and a train category.
  Detailed results use a train number when the provider supplies a single matching
  identity. An unavailable estimate can still have a known scheduled transfer buffer.
- **Booking timing**. A fare forecast needs repeated prices for the same departure.
  The available public datasets did not cover that comparison.
- **Punctuality metric**: reports on-time % using Deutsche Bahn's `< 6 min` threshold by default
  (`--threshold` to adjust), counting cancelled stops as **not** on-time (passenger-centric).
  Median, p90, and mean delays are computed over non-cancelled stops.
- **Parquet ingest**: requires optional `duckdb` (`uv pip install duckdb`). CSV, JSON, JSONL,
  and SQLite work with zero third-party packages.

## Tests

The unit test suite runs offline from `rail/`. Each test module imports `_test_home` first, so
tests use a temporary HOME and never read the real state or cache folders.

```sh
uv run pytest
```

pytest runs both the `unittest` classes and the plain `test_` functions; `shell/verify-all` uses the
same command. `rail/model` is its own project with its own gate line, so `pyproject.toml` keeps
pytest out of it.
