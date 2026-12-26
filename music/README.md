# Music

Build and maintain a local library in Music on the Mac without a subscription. This is the
standalone version of Sjel's `ytalbum` importer, later named `music`. It uses Python 3,
`yt-dlp`, `ffmpeg`, and `ffprobe`. Local-file commands only need Python and FFmpeg.

## Make a Spotify track list

In Spotify, request the **Account data** export. Run this on the playlist JSON files from the
archive. The CSV keeps each playlist's order and includes the release and Spotify URI, so you can
check mixes, live versions, and remasters before choosing a source.

```sh
cd ~/Developer/sjel
music/music spotify-plan ~/Downloads/Spotify/Playlist*.json > ~/Downloads/spotify-music-plan.csv
```

The export is a track list, not a record of Spotify folder membership or artwork.
`music/music spotify-track "$SPOTIFY_TRACK_URL"` prints the public release metadata for one
canonical track link. It does not sign in or fetch playable audio.

## Reconcile against Music before sourcing tracks

With Music running and the local `interceptor` CLI available, compare a `spotify-plan` CSV
or an existing playlist-preview CSV with live Music. This only reads the library and writes
JSON to standard output. It does not fetch audio, change playlist order, or delete anything.

```sh
music/music reconcile spotify-music-plan.csv --playlist 'Playlist name' \
  --ledger 'Verified in Music.json' --spotify-total 80 > reconcile.json
```

Pass `--ledger` once per verified import batch. The command accepts the existing
Spotify URI → media path JSON maps and verified track reports with Music persistent IDs
or media paths. It does not treat staging paths as evidence. The position statuses are:

- `reuse`: a verified mapping resolves to one local Music file and does not disagree with a supplied duration.
- `needs_source`: neither a verified mapping nor a plausible title-and-artist candidate was found.
- `review_edition`: an unverified metadata candidate, ambiguous or stale mapping, or conflicting duration. Do not substitute a live cut or remix on this basis.
- `skip`: the position does not identify a Spotify song.

DJ sets are separate from individual songs. Keep each set, or its cut tracks, in its own
playlist in the **DJ Sets** folder in Music, or in a folder inside it, such as **DJ Sets →
Techno**. Reconcile never offers a track from that folder tree as
a candidate for a Spotify song, even when the title and artist match. A set cut has DJ
transitions and a different length, so it is not a substitute for the studio edit. A whole
mix can also go in a non-set playlist such as **Live Sets**. Reconcile still treats it as a
set track.

The report also compares the playlist's ordered persistent IDs in Music. Pass the known
full `--spotify-total` to verify coverage and avoid treating a partial preview as complete.
If the Music playlist is renamed or its name is ambiguous, select it with `--music-playlist-id`.

## Audit the library

`music/music audit` reads live Music and prints JSON. It lists songs that look like
duplicates, tracks in no playlist, and tracks with no local file. A possible duplicate has the
same base title, a shared artist and a length within 3 seconds. Set tracks are never reported
as duplicates. Two playlist positions can be two Spotify versions of one song, so check a
duplicate before you delete it.

Pass `--ledger JSON` to check whether verified Spotify entries still resolve to local Music
files. `ledger_without_local_file` includes tracks that no longer appear in Music's local file
list, even if a playlist still contains their ID. This is separate from `missing_file`, which
only checks the tracks Music reports as local.

## Import a ranked queue from YouTube Music

`queue-fetch` reads a queue CSV with the columns `artist`, `title`, `spotify_seconds`,
`spotify_url` and `playlists`, highest priority first. For each song it searches YouTube Music
songs and checks at most two results. It accepts a result only when all of these are true:

- The description starts with "Provided to YouTube by", which marks label-delivered audio.
- One artist and the base title match the Spotify song.
- The length is within 3 seconds of Spotify's length.
- The edition label agrees. A radio edit, remix, instrumental, or slowed version does not match an unlabelled recording.

```sh
music/music queue-fetch youtube-queue.csv --ledger 'Queue fetch/Verified in Music.json' \
  --limit 10 --pause 30 > queue-run.json
```

The command tags each file from the queue row, submits it to the Music watch folder, and waits
until Music shows the track. It writes only verified tracks to the ledger, so a rerun skips
them. With `--add-to-playlists`, it appends each verified track to the top-level Music playlist
of each of its Spotify playlists. Without playlist ID bindings, it creates a missing playlist at
the top level. Music can only append, so each track goes to the end, not to its Spotify position.
After `--limit` imports, or after 3 × `--limit` songs searched, the run stops.

A playlist layout JSON (`--layout`) merges Spotify playlists into one Music playlist. The
`pinned` list keeps a hand-made sequence at the start of a target. Without a layout, each
Spotify playlist has its own Music playlist with the same name.

```json
{"merge": {"Organic House": ["Spotify playlist A", "Spotify playlist B"]},
 "pinned": {"Organic House": ["persistent ID", "..."]},
 "playlist_ids": {"Organic House": "ABCDEF0123456789"}}
```

If Music has playlists with the same name, add `playlist_ids` to the layout. Copy each
persistent ID from a verified report. With this map, import and sort change only the listed
top-level playlists. Import stops before downloading a track with an unlisted destination.
If an ID does not match the expected top-level playlist, the command stops. It does not fall
back to a name lookup. Import reads back each addition. If it cannot verify the addition, it
stops and keeps the verified file in the ledger and the playlist work in a recovery record.
Resume to check the file and repair the missing memberships without submitting another copy.

### Put the Spotify playlists back in order

`sort-playlists` reads live Music and the Spotify positions. It sorts each top-level playlist
that holds a Spotify playlist into Spotify order. The order of a merged playlist is its pinned
tracks, then each source in layout order. Tracks without a Spotify position go to the end, in
their current order. Without `--apply`, it only prints the plan.

```sh
music/music sort-playlists playlist-positions.csv --ledger 'Queue fetch/Verified in Music.json' \
  --layout playlist-layout.json --apply --audit
```

Run this after the worker stops. The command keeps each playlist ID and cover. It rewrites a
playlist from its own entries: it appends them in the new order, then deletes the old block. So
Apple Music streams and entries that the library does not list keep their place. Before it
rewrites a playlist, it saves the original order in `sort.json` under `~/Music/Smiverk Imports/`.
It refuses a stale plan, a plan that would lose a repeated track, or a target that Music is
playing. It also stops if playback is active and Music cannot identify the current playlist.
After the write, it checks the order and library track count. `--audit` includes a fresh library
report when the sort changes playlists.

If a rewrite stops, run `music/music restore-playlist-sort /path/to/sort.json` to preview a
restore. Review the current and original orders before you add `--apply`. The restore refuses
an order it cannot explain as part of the interrupted write. It never selects a same-name copy.

### Replace streams with local files

The queue appends a local file to a playlist that may still hold the Apple Music stream of the
same song. `prune-streams` handles each stream (a shared track or a subscription download,
`.m4p`) in a top-level playlist:

- `remove`: the playlist also holds a local file of the song. The stream goes.
- `swap`: exactly one local file in the library matches. The file goes to the end of the
  playlist, then the stream goes.
- `review`: more than one local file matches. Nothing changes.

The match uses the `queue-fetch` rules: a shared artist, the same base title and edition label,
and a length within 3 seconds. A set cut never replaces a song. The command skips the **DJ Sets**
folder tree and never removes a file track from the library.

```sh
music/music prune-streams                      # plan only
music/music prune-streams --playlist house --apply
```

`--apply` refuses a playlist that Music is playing or that changed since the plan. It reads
back each playlist and keeps `plan.json` and `result.json` in a `Prune streams - <time>`
receipt folder in `~/Music/Smiverk Imports/`. Run it after each queue batch, then
`sort-playlists`, because a swap appends the file at the end.

### Queue songs for one background worker

Named queues share one worker and daily limit. Give each source its own CSV, verified ledger
and optional playlist layout. Setup selects the queue without starting a download.

```sh
music/music queue setup --name Ranked --csv youtube-queue.csv --ledger 'Queue fetch/Verified in Music.json' \
  --layout playlist-layout.json
music/music queue select --name Ranked  # only when idle, with no pending file or request
music/music queue next --name Ranked    # up to today's remaining allowance and available songs
music/music queue add 10     # queue 10 more songs; starts the worker if none is running
music/music queue status     # JSON: verified files, pending import, recent results
music/music queue resume     # recover the pending file and continue without adding requests
music/music queue stop       # clear the request; the worker stops after the current song
```

The worker takes songs in queue order and always uses `--add-to-playlists`. It skips a song
with no source in later runs. It stops in these cases:

- The request is complete.
- It has imported `--daily-limit` songs today (default 40).
- YouTube shows a bot check or a rate limit. The worker stops at the first one. Switch the VPN
  server, then resume. A connected VPN is not enough, because YouTube challenges single servers.
- Three songs in a row fail for another reason. The status message shows the last error.
- Every song was tried, but some failed. Resume tries the failed songs again.
- Proton VPN isn't connected. Connect it, then resume.
- Music cannot confirm a file or playlist membership. The CLI keeps one recovery record next to
  the ledger. Resume checks the source marker, local file bytes, duration and playlist IDs before
  it clears the record. If the file cannot be verified, inspect Recently Added before you retry.
  The CLI will not submit a second copy. A direct `queue-fetch` recovers its own record on rerun.

`music/music queue review` lists skipped tracks. Use `--track URI` for one track and the rejected
candidates the worker recorded. With the worker stopped, `music/music queue retry --track URI`
returns only that track to the ranked queue. Add `--local FILE` if you have checked that the file
is the same recording. The importer still checks its duration. Retry does not start a batch.

State, configuration and `worker.log` are in
`~/Library/Application Support/Sjel/Music/queue`. Set `SMIVERK_MUSIC_QUEUE_DIR` to use
another folder. In the Mac app, **Media → Spotify Queue** shows the same state and
lets you choose a queue and start the next batch. It shows a verified file separately from pending playlist work.
The start button uses `next`, which checks the selected name and recalculates the allowance
under the queue lock. The count resets on the first status check or request after local midnight.
Changing queues keeps today's count. Use `queue add` for a custom request or to extend a running batch.

[Today](../mac/Sjel/README.md#today) reads `state.json` while the page is open. The batch count
is `batch_total - requested`. Adding songs extends the current goal. **Stop** clears it.
`batch_playlist` names the target when the layout binds a single playlist. The daily limit
counts verified imports on this Mac, regardless of which VPN server is connected.

Downloading breaks YouTube's Terms of Service. The commands use no cookies and no yt-dlp
configuration, so YouTube can't link a request to a Google account. YouTube can still slow
or challenge the public IP address. Keep runs small and the pause long.

Every command that calls yt-dlp first checks that the VPN connection named in `DOWNLOAD_VPN`
in `music/music` is connected (`scutil --nc status`), and stops if it isn't. A VPN address
gets challenged more often than a home connection; switch the server when that happens.

## Upgrade artwork and add lyrics

YouTube Music supplies covers at 640 or 720 px. `artwork` finds the release in the
[iTunes Search API](https://performance-partners.apple.com/search-api) and replaces each cover
under 1000 px with the 1400 px catalog image. `lyrics` adds plain lyrics from
[LRCLIB](https://lrclib.net/docs) to songs that have none. Both commands print a plan unless you
give `--apply`, and both skip the **DJ Sets** folder tree.

```sh
music/music artwork --limit 20          # plan only
music/music artwork --apply
music/music lyrics --apply
```

A match needs a shared artist, the same base title, the same remix or live qualifier, and a
length within 3 seconds. Unmatched songs stay unchanged and appear as `no_match` or `review`.
`--apply` writes through Music, so the change goes into the file tag. Each run keeps a receipt
folder `Artwork upgrade - <time>` or `Lyrics - <time>` in `~/Music/Smiverk Imports/`. The
artwork receipt has the old cover of each track as `<persistent ID>.before.jpg`. Run both
commands again after each queue run. They skip tracks that already have a large cover or lyrics.

`tidy` sets the album artist of each song to its lead artist, so "Au5, Tasha Baxter" browses
under **Au5**. The full credit stays in the artist field. `queue-fetch` tags new imports the
same way. Music on macOS 27 rejects a scripted change to **gapless** (error -54). Only
[set cuts](#import-a-dj-set) carry the gapless tag, in the file itself.

Music on the Mac shows the text, but only static. Apple documents time-synced lyrics for
catalog songs only ([Apple Support](https://support.apple.com/en-us/108960)), so the command
does not store LRC timings.

## Backfill Spotify listening history

Use the **Extended streaming history** export for playback stats, not as a source of audio
or playlist membership. Supply one playlist per scope CSV and only the corresponding verified
ledgers. Music must be open. Keep the preview and journal private and local.

```sh
music/music history-preview "$HISTORY_DIR" "$SCOPE_CSV" --ledger "$VERIFIED_LEDGER" > "$PREVIEW"
music/music history-apply "$PREVIEW"
```

Review the JSON before applying it. Only unambiguous verified local tracks with a matching
reference duration are eligible. The preview deduplicates events, excludes private sessions and
skips, and counts finished plays that pass `MIN_PLAY_PERCENT` and predate Music's Date Added.
It adds to Music's play counts and keeps the later Last Played date. The `review` list ranks
unverified tracks by listening history; metadata candidates are not recording verification.
No audio, playlist membership, ratings, or skip counts are changed.

Apply checks the live starting state, won't change a currently loaded track while playing or
paused, and reads back the new stats. The local journal `Spotify History.sqlite3` in
`~/Library/Application Support/Sjel/Music` reserves both Spotify
and Music track IDs before writing. If apply is interrupted after reservation, retry with the
same unmodified preview; it will not add the plays again. Don't delete the journal or use this
one-time backfill to import additional history for an already backfilled track.

Run the Music tooling tests from Sjel: `python3 -B -m unittest discover -s music`.

## Prepare a song or album

Use a video URL you can download or a recording you already have. Pass `--cover IMAGE` for
the release's own JPEG, PNG, or other still image. Local files can reuse embedded artwork,
and the URL commands can use video artwork. `--no-art` skips automatic artwork for a song or
a video album.

```sh
music/music song "$VIDEO_URL" --title 'Song title' --artist 'Track artist' \
  --album 'Release title' --album-artist 'Release artist' --track 2/10 --cover cover.jpg

music/music song recording.wav --local --title 'Song title' --artist 'Track artist'

music/music probe "$VIDEO_URL"
music/music run "$VIDEO_URL" --album 'Release title' --artist 'Release artist' --cover cover.jpg

music/music split recording.m4a --tracklist tracks.txt --album 'Release title' --cover cover.jpg
```

Without `--tracklist`, `run` looks for a tracklist in this order: the video chapters, the
description, then the top 40 comments. A description or comment counts only with at least three
timestamps in time order, so the search skips a comment such as "1:02:33 that drop". `probe` prints
the tracklist it found and its `tracklist_source`. Add `--comments` to make `probe` search the
comments too. Check the tracklist before you import, because a comment can belong to another
recording of the set.

A tracklist contains one start time and title per line. Include a track artist with
`Artist - Title` when needed. The time can also end the line, and a list number, brackets and a
separator are allowed: `01. [3:42] - Artist - Title`. From a tracklist found online, the command
removes a label in capitals at the end (`[DRUMCODE]`). A mix name such as `[Extended Mix]` stays.

```text
0:00 First track
3:42 Second artist - Second track
7:10 Third artist - Third track
```

The next timestamp ends each track. The final track runs to the end of the recording.
When the tracks have multiple artists, the importer tags the album as a compilation so Music
can group it under one release. Without a custom album cover, `run` tries a video frame from
each track and uses the thumbnail as a fallback. `fetch URL FILE` saves only the source audio.
`source URL` downloads it into the cache and prints the path.

## Import a DJ set

`set` imports a set as cuts and puts them in their own playlist inside **DJ Sets**. It finds
the tracklist as `run` does, imports the cuts through the watch folder, and waits up to
10 minutes until Music shows every cut. Then it makes the playlist `Artist — Set name` in the
style folder and adds the cuts in order. It makes a missing style folder inside **DJ Sets**.

```sh
music/music set "$VIDEO_URL" --artist 'Fred again..' --album "Rooftop Live (Arun's Roof, London)" \
  --folder 'House & Melodic'
```

The command stops before it downloads if Music already has tracks with that album and album
artist. It also stops if the style folder already has a playlist with that name. Music
scripting ignores the position when it makes a playlist, so the command makes it at the top
level and then moves it into the folder.

Each cut carries the iTunes gapless tag (`pgap`), so the cuts can play as one continuous mix.
Music rejects a scripted gapless change (error -54), so the tag goes into the file before
import. Not checked yet: whether Music applies the tag on import. After the first `set` import,
open **Get Info → Options** on a cut. Sets imported before 2026-12-11 have no tag. In Music,
select their cuts and turn on gapless playback in **Get Info → Options**.

A set can also stay one file (`song` or `run` without splitting). Music cannot jump inside a
song: it ignores MP4 chapters in a music file. On 2026-12-21 (macOS 27), a test `.m4a` had
3 chapters that AVFoundation read. Music showed no chapter menu while it played the file, and its
scripting dictionary has no chapter class (`sdef /System/Applications/Music.app | rg -i chapter`).
To skip inside a set, import it as cuts.

Without a tracklist, Sjel for Mac can identify the tracks with Shazam and pass the result to
`set` ([Sjel Media](../mac/Sjel/README.md#media)). `set-styles` lists the style folders as JSON.

## Put the finished files in Music

On the Mac, [Sjel Media](../mac/Sjel/README.md#media) can review one track and add it
to an existing Music playlist directly. For a batch, the default CLI output is
`~/Music/Smiverk Imports`. Review the files and drag them into Music
when ready, or pass `--import-to-music` to submit the finished output directly to the watch
folder. The default watch folder is `~/Music/Automatically Add to Music.localized`; set
`SMIVERK_MUSIC_IMPORT_DIR` if your library uses a different one.

The tool refuses to replace a file or album at its output path. Once Music consumes an import,
it manages its own copy in the library. Check that copy before submitting a rerun. For small
fixes, use **Get Info** in Music to edit tags and artwork in place.

Cached sources and artwork are keyed by URL under `~/Library/Caches/Sjel/music`. Set
`SMIVERK_MUSIC_CACHE` to use another cache directory. The downloader uses a clean yt-dlp
configuration and public URLs. If YouTube cannot supply audio, use `song --local` or `split`
with an available recording.
