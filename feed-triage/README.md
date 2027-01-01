# Feed triage

Zero-daemon RSS 2.0 and Atom triage CLI. Fetches feeds on demand, ranks unseen items against a Markdown interest profile and local keep/dismiss history using pure-Python TF-IDF cosine similarity + Naive Bayes log-odds, and writes explicitly saved items into `$SJEL_VAULT/Inbox/`.

Local commands use the Python standard library. Both `reading` and `sync` use [web/record](../web/record) and its configured Sjel address. Local state stays in `~/.local/state/sjel/feed-triage/` (override with `--state-dir` or `FEED_TRIAGE_STATE_DIR`). Vault files are only written when you run `save`, and existing files are never overwritten.

## Usage

```sh
# Fetch from a Markdown feed list or OPML file
./feed-triage/feed-triage fetch --feeds /path/to/feeds.md
./feed-triage/feed-triage fetch --feeds /path/to/subscriptions.opml

# Offline ingestion from local RSS/Atom XML fixtures
./feed-triage/feed-triage fetch --fixture sample-rss.xml --fixture sample-atom.xml

# Rank unseen items with an interest profile and show top matching terms
./feed-triage/feed-triage preview --interests "$SJEL_VAULT/Resources/Interests.md" --limit 15

# Record keep / dismiss decisions (immediately improves future rankings)
./feed-triage/feed-triage decide --keep a1b2c3d4e5f6 --dismiss 9876543210ab

# Write kept items as Markdown notes into $SJEL_VAULT/Inbox/
./feed-triage/feed-triage save --dry-run
./feed-triage/feed-triage save
```

All subcommands accept `--state-dir PATH` and `--json`.

## Send one subscription to Reading

Run `./feed-triage/feed-triage reading` to list the feeds in the Radar cache and their IDs. Choose one ID. Preview its highest ranked links before sending them.

```sh
feed=YOUR_FEED_ID
./feed-triage/feed-triage reading --feed "$feed" --interests "$SJEL_VAULT/Resources/Interests.md" --limit 5
./feed-triage/feed-triage reading --feed "$feed" --interests "$SJEL_VAULT/Resources/Interests.md" --limit 5 --write
```

Only undecided entries with links qualify. The limit includes entries already in Reading. The preview reads Reading and writes nothing. The second command calculates the ranking again. It sends each new title, article URL, feed ID and entry ID. Your profile and the subscription URL stay local. An existing article gains a source and keeps its status. After an interruption, preview again and repeat the same command.

For a GitHub commit feed, the preview checks additions against public commit diffs. The limit caps the number of diffs.
Each match shows the repository and source commit. A retry uses the original feed and entry IDs.

After reviewing the articles in Sjel, preview the votes that the local ranking can use.

```sh
./feed-triage/feed-triage reading --feed "$feed" --feedback
./feed-triage/feed-triage reading --feed "$feed" --feedback --write
```

This imports kept and dismissed votes for this subscription only. It preserves existing votes and saved paths. Use `decide` to change a local vote. Neither command changes a schedule or writes to the vault.

## Daily subscriptions

Keep subscriptions in the private file `~/.config/sjel/subscriptions.opml`. Use trusted public RSS or Atom URLs.

```xml
<opml version="2.0"><body>
  <outline text="Radar">
    <outline text="Tools" xmlUrl="https://tools.example.org/commits.atom"/>
  </outline>
  <outline text="Projects">
    <outline text="Projects to try" xmlUrl="https://github.com/example/list/commits/main.atom"/>
  </outline>
  <outline text="Reading">
    <outline text="Articles" xmlUrl="https://news.example.org/rss.xml"/>
    <outline text="Archive" type="link" htmlUrl="https://news.example.org/archive"/>
  </outline>
</body></opml>
```

`Radar` feeds update the local cache for Inventory → Radar. It ranks tools against `Resources/Interests.md` in the vault.
`Reading` feeds send new article links to Sjel. An outline with only a homepage stays available for manual visits.

`Projects` keeps a public GitHub commit feed in Radar and sends new projects to Reading.
Move the outline from Radar to Projects to enable delivery. Move it back to pause delivery.
The commit title must start with “Add”, optionally after `feat:` or `feat(scope):`. The public diff must add one matching repository.
Maintenance, ambiguous entries and diffs over 1 MB stay in Radar. GitHub requests for diffs use no credentials and refuse redirects.
Reading keeps the source commit. A short listing description can supply terms for comparison.

```sh
feeds="$HOME/.config/sjel/subscriptions.opml"
./feed-triage/feed-triage sync --feeds "$feeds" --json
./feed-triage/feed-triage sync --feeds "$feeds" --write
shell/schedules/install.sh local.sjel.feed-triage
```

The preview fetches feeds without saving anything. The first successful write for each Reading or Projects feed marks existing entries as seen.
Later runs queue new links and send up to ten per run. A repeated link keeps its existing review status.
Removing a feed pauses its queue. Restoring the same URL resumes it.

The schedule runs daily at 09:00. Check `~/Library/Logs/sjel-feed-triage.log` for failures.
Keep `reading.json` in the local state directory. It holds seen IDs and links waiting for delivery.
After a failure repeat the write command. It retries pending links even after the publisher drops them from the feed.

## Input formats

- **Feeds (`--feeds`)**:
  - **Markdown**: bullet lists with `[Title](https://...)` links or bare URLs (`# Headings` set optional categories).
  - **OPML**: standard `<outline xmlUrl="..." title="..." />` XML files.
- **Interests (`--interests`)**:
  - Plain Markdown with optional YAML frontmatter (`interests:`, `topics:`, `tags:`, `avoid:`, `mute:`).
  - Sections under headings matching `Avoid`, `Mute`, `Disinterests`, or `Ignore` apply negative weights; all other sections contribute positive interest weights.

## Ranking

1. **Interest similarity**: TF-IDF cosine similarity between each item (title weighted 2x, summary, feed title, tags) and the interest profile, minus a penalty for negative/muted terms.
2. **Feedback learning**: Multinomial Naive Bayes log-odds from previously `kept` and `dismissed` items stored in local state (`feedback.json`).
3. **Explainability**: Every ranked item includes `why_matched` terms showing which words drove its score.

## Vault writes

`save` writes Markdown notes with YAML frontmatter (`title`, `source`, `feed`, `published`, `saved`, `feed_triage_id`, `status: inbox`, `tags`) into `<vault>/Inbox/<YYYY-MM-DD>-<slug>.md`. On filename collision, it appends the item ID suffix and uses exclusive file creation (`x` mode) so existing notes are never overwritten.

## Tests

```sh
python3 -m unittest discover -s feed-triage
```
