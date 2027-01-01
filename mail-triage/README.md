# Vault mail triage

The mail sorter uses rules for known templates and protects messages with signs of an action,
document, or useful source. A local scikit-learn logistic regression model ranks unfamiliar
messages for review. Its score orders the queue. It never changes a rule decision.

Run from `~/Developer/sjel`. The project environment is local to this repository. Model state stays in local application support.

```sh
uv sync --locked --project mail-triage
```

```sh
uv run --locked --project mail-triage mail-triage record < reviewed.json
uv run --locked --project mail-triage mail-triage train
uv run --locked --project mail-triage mail-triage preview --group --as-of 2026-11-23 < summaries.json
uv run --locked --project mail-triage python -m unittest discover -s mail-triage/tests
```

## Sender rules

`~/.config/sjel/mail-triage.json` holds the rules by sender address. It names banks, shops and memberships, so it stays
out of the repository. Copy [`rules.example.json`](rules.example.json) there and edit it. The tests use the example.
`preview`, `scan-review`, `check-trash` and `evaluate-holdout` fail without the file.
Rules that apply to every sender stay in [`rules.py`](src/mail_triage/rules.py).

| Key | Effect of a matching sender and subject |
|---|---|
| `source_roundups` | Review as a newsletter with links. A list of addresses, without subjects |
| `follow_up` | Keep |
| `file_first` | File, then archive |
| `current` | Archive |
| `older_promotions` | Archive when the mail is a promotion from an earlier year |

## Mail review

The [Mail page of the Mac](../mac/Sjel/README.md#mail) shows this queue. The owner confirms each action there.

```sh
uv run --locked --project mail-triage mail-triage connection
uv run --locked --project mail-triage mail-triage connection --check
uv run --locked --project mail-triage mail-triage queue --from-gmail 20
uv run --locked --project mail-triage mail-triage queue --as-of 2026-12-29 < messages.json
uv run --locked --project mail-triage mail-triage apply archive --thread ID --message ID
```

`connection` reports the account when `gwscli auth status` identifies one. It leaves access unchecked until you pass `--check`.
The check requests one inbox thread ID, discards it and loads no messages. An empty inbox also proves read access.
Use the JSON `state` field to check the result. Only `connected` confirms a read. No check proves write access.

The Mac app puts `--gmail-token-stdin` before `connection --check`, `queue --from-gmail` or `apply`.
It pipes one short-lived access token (up to 8192 ASCII bytes and an optional final newline), then closes the pipe.
Only the `gwscli` child processes receive it in [`GWSCLI_OAUTH_TOKEN`](https://developers.google.com/workspace/guides/workspace-cli).
The app manages refresh and account identity. In this mode, the check skips the CLI cache and returns `account: null`.
An invalid token stops the operation. Never pass a refresh token or a client secret to this command.

The Mac app adds `--approve-inbox-once` to `apply archive` and its undo, `apply inbox`, after an explicit action.
Each distinct message gets one [Workspace confirmation](https://developers.google.com/workspace/guides/workspace-cli) for its Inbox label change.
Reads, Trash, untrash and standalone calls receive no confirmation. A failed operation never retries automatically.

`queue` prints one row for each thread with a message in the inbox: sender, subject, date, Gmail link, proposal, reason, a short
plain-text preview and a suggested result. It reads the [sender rules](#sender-rules) and the fixed rules in
[`review_queue.py`](src/mail_triage/review_queue.py). It uses no model, opens no link and writes no file.

| Part | Rule |
|---|---|
| `proposal` | `keep`, `review`, `file` or `archive`, the most careful one of the thread. No rule proposes the Trash. `trash_blocked` says why the [preflight](#body-review-and-a-fixed-evaluation-sample) would refuse it |
| `suggestion.kind` | `task`, `event`, `gear`, `booking`, `note` or `none` |
| `day`, `time`, `amount`, `currency`, `place` | Only what a rule can read for sure. Two possible days or amounts leave the field empty. A date without a year is the next one after the mail |
| `booking` | Only for a booking: `mode` (`train`, `flight`, `bus`, `ferry` or `hotel`), `number`, `from`, `to`, the `name` and `address` of a hotel, `day`, `time`, `end_day`, `end_time` and `reference`. The times are on the clock of the mail. A mail with two journeys leaves the fields empty that differ |
| `is_hidden` | A login mail or a code. The row has no text and no suggestion. PINs in other mails show as dots |

`apply` takes `archive`, `trash` and their ways back, `inbox` and `untrash`. It reads the live labels first and moves only messages that are
still in the inbox. It prints which messages moved. Nothing deletes a message for good, and nothing sends one.

[`gmail.run`](src/mail_triage/gmail.py) calls Gmail through `gwscli`. Tests use simulated replies and a stand-in CLI.
The answers of `gwscli` have no fixed format. An unknown one stops with an error and never looks like an empty inbox.
Errors in `queue` and `apply` use exit code 3 and `{"error": {"kind": …}}` for `missing`, `access`, `offline` or `failed`.

The Mac tests read [`tests/sample-queue.json`](tests/sample-queue.json). After a change of the rules or the format, write it again:

```sh
WRITE_SAMPLE=1 uv run --locked --directory mail-triage python -m unittest discover -s tests
```

## Preview and training

For a fresh-batch comparison, add `--show-raw-scores` before reviewing or training on
the batch. It displays `raw_archive_score` even for protected mail and leaves the
rule-filtered actions and review order intact. Use the raw scores to measure ranking
quality against the subsequent review.

The same option reports `evidence_review_order`, which ranks protected inbox
receipts, invoices, booking confirmations, and refund notices for manual review.
Check the recorded outcome or file the original before applying an action. Each
message keeps its existing rule decision. For DB rail booking confirmations in
the same Gmail MIME JSON format, pipe them to
`uv run --directory rail rail.py trip import --from-mail < messages.json` to
show the confirmed legs. Then add them to the trip in the [web app](../web/README.md#trips). Rail writes no trip note.

## Grouped backlog review

`preview --group` adds repeated sender and subject groups, ordered by size and then by
the lowest model score among review candidates. Subjects are matched after Unicode,
case, and whitespace normalization. Numbers, dates, prefixes and wording stay in the
group key. Each group includes all message IDs, the existing action counts, and
exceptions for rules or body findings. Start with the least archive-like scored
candidate and the most recent candidate in `representative_ids`. The per-message
proposals remain the source of truth. Review the whole group and verify live Gmail
state before applying a reviewed archive rule to individual message IDs.

For source review, pass the same Gmail MIME input used by `check-bodies`.

```sh
uv run --locked --project mail-triage mail-triage extract-sources \
  --library "/path/to/Vault/Library" < messages.json
```

The scan handles plain text, HTML and base64url MIME bodies. It returns candidate URLs,
matching Library note paths, and a count of promising links it could not safely
normalize. The `unresolved_sources` hints give link labels for manual searches and
flag free video roundups when the individual video links are absent. It strips common
tracking parameters and skips redirects and links containing
account tokens. It runs locally. Open and verify useful original sources yourself before
filing them. When `source_review_needed` is true, check the email for unresolved sources.
An empty candidate list is a heuristic result.

## Body review and a fixed evaluation sample

Use `scan-review` for a batch with Gmail search summaries and live MIME threads.
Pass a JSON object with `emails` and `threads` arrays. Use the existing Gmail message IDs
in both. Each thread needs its `id` and `messages` with their Gmail `id`, `label_ids`
and `payload`.

```sh
uv run --locked --project mail-triage mail-triage scan-review \
  --library /path/to/Vault/Library < review-input.json
```

Review `cleanup_groups` by sender and use `individual_review` for follow-ups and
source candidates. A missing body, attachment, changed mailbox state or multi-message
thread goes to individual review. Use fresh metadata and `check-trash` when applying
reviewed Trash decisions. The command produces a plan and makes no mailbox changes.

For a batch selected from archived mail, pass `--mailbox archive` to both
`scan-review` and `check-trash`. Keep the inbox and archive inputs in separate
batches. The preflight checks the current mailbox state and requires a completed
newsletter review for each message before it returns IDs for Trash.

Start with the summary preview. Fetch the complete Gmail MIME messages for the first
items in `review_order` and send them to `mail-triage check-bodies`. It accepts an array
of Gmail messages with `id` and `payload`, or an object with a `messages` array.
The output contains only IDs and lists of signals. A null list means the body was
unavailable. No links are opened.

Run `preview` again with an object containing the original `emails` array and the
`check-bodies` output as `body_findings`. The resulting `body_checked_review_order`
contains ranked candidates whose bodies were checked and had no signals. Missing
bodies and flagged messages stay in manual review. Both queues are for review.

Include the `extract-sources` output as `source_findings` alongside `body_findings`
to get `content_checked_review_order`. A message needs a clean body result and a
source scan that reports no remaining review. Missing checks keep the message out
of this queue. These are still suggestions for manual review.

Run `freeze-holdout --as-of YYYY-MM-DD` once with an array of items, one per thread.
Each item contains the `email` search summary, the `findings` from the body check, and
the manually reviewed `decision` used by `record`. The holdout stays in the local
state database with its summary inputs, findings, and reviewed decisions. Message
bodies are not stored. Threads in the holdout cannot be added to training.
`evaluate-holdout --limit 15` compares the first 15 summary recommendations with
the subset that passed the body check, without backfilling. It reports coverage,
missed follow-ups, missed sources, and any other cases needing review.

For a live batch, save the original preview JSON before reviewing or retraining.
`evaluate-batch` accepts an object with that JSON as `preview` and a `reviewed` array.
Each review contains `message_id`, `decision`, and optional `findings` from
`check-bodies`. Use `--queue ranked` for the rule-filtered queue or `--queue raw`
for a snapshot made with `--show-raw-scores`. The default budget is 20, and every
selected message must have a reviewed decision. It reports direct cleanup, missed
follow-ups or evidence (`keep`), missed sources, and other review. Save batch files
locally outside the Vault and repository.

Training also fits a separate source-risk model from reviewed source decisions when
both outcomes are available. A preview can then show
`source_guarded_review_order`, which discounts the archive score by the model’s
estimated source risk. The usual `review_order` is the baseline. Compare both
queues against each new batch with `evaluate-batch --queue ranked` and
`evaluate-batch --queue source-guarded`. Optional `source_review_needed` values
from the source scan add a combined content check to the same review budget.
Training reports the top 15 outcomes from the same sender-held-out folds for
both rankings.

Input is the Gmail connector’s search summaries as a JSON array or an object with an
`emails` array. For `record`, add a reviewed `decision` to each thread.
Use `archive` for mail that can be archived directly. Use `keep`, `file_then_archive`,
or `review` for anything that needs attention first, even if the team later archived it.
Recording a thread again replaces its training example. Use temporary input outside the vault.

Before using Gmail Trash, run `mail-triage check-trash --as-of YYYY-MM-DD` with an array
of reviewed candidates. Each item contains the original `email` summary, a fresh `thread`
with its `id` and `messages` (each with `id`, `label_ids`, and a checked
`has_attachment` boolean), and a `review` with `kind: "newsletter"`. Set the review
`outcome` to `"nothing_to_keep"` or `"filed"`. For the latter, include the confirmed
Vault owner or source location as `source`. The command prints eligible message IDs and any
blocked candidates. It reads no model scores and has no Gmail access. The reviewer confirms
the source is saved and checks for any follow-up before using the returned IDs.

The default state directory is
`~/Library/Application Support/Vault Mail Triage/model-data`. Example records contain hashed
text features, thread IDs, decisions, and a hashed sender-domain group. Model weights are stored
locally. Use `mail-triage --state-dir PATH …` to isolate an experiment. The project contains no
Gmail credentials. Gmail reads, filing, and any approved archive action still run through
the mail-sort workflow.

Training evaluates four or fewer folds grouped by sender domain before fitting on all examples.
Compare average precision with the archive base rate and check the top-ranked predictions.
The initial sample comes from reviewed batches. Treat its results as a development check and
review fresh predictions before using scores to decide anything. In a preview,
`review_order` lists the scored message IDs from most likely to be routine to least likely.
Fees, evidence, and follow-up decisions still depend on the message and vault context.

[uv project workflow](https://docs.astral.sh/uv/guides/projects/)
· [scikit-learn text hashing](https://scikit-learn.org/stable/modules/generated/sklearn.feature_extraction.text.HashingVectorizer.html)
