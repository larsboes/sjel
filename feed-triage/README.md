# Feed triage

Zero-daemon RSS 2.0 and Atom triage CLI. Fetches feeds on demand, ranks unseen items against a Markdown interest profile and local keep/dismiss history using pure-Python TF-IDF cosine similarity + Naive Bayes log-odds, and writes explicitly saved items into `$SJEL_VAULT/Resources/Inbox/`.

Zero external dependencies (Python 3 stdlib only). Local state stays in `~/.local/state/sjel/feed-triage/` (override with `--state-dir` or `FEED_TRIAGE_STATE_DIR`). Vault files are only written when you run `save`, and existing files are never overwritten.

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

# Write kept items as Markdown notes into $SJEL_VAULT/Resources/Inbox/
./feed-triage/feed-triage save --dry-run
./feed-triage/feed-triage save
```

All subcommands accept `--state-dir PATH` and `--json`.

## Daily fetch on this Mac

`shell/schedules/local.sjel.feed-triage.plist` fetches the vault note `Areas/Digital/Security/Tooling-Feeds.md`
every day at 09:00. Load it with `shell/schedules/install.sh local.sjel.feed-triage`; the log is
`~/Library/Logs/sjel-feed-triage.log`. Sjel for Mac → Inventory → Radar ranks the result against
`Resources/Interests.md` in the vault.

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

`save` writes Markdown notes with YAML frontmatter (`title`, `source`, `feed`, `published`, `saved`, `feed_triage_id`, `status: inbox`, `tags`) into `<vault>/Resources/Inbox/<YYYY-MM-DD>-<slug>.md`. On filename collision, it appends the item ID suffix and uses exclusive file creation (`x` mode) so existing notes are never overwritten.

## Tests

```sh
python3 -m unittest discover -s feed-triage
```
