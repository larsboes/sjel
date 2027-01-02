# Finance

Use the local CLI to check statements before updating the yearly cash ledger. It runs on Python’s standard library. It places no orders. The [FinTS fetch](#fetch-from-the-bank-fints), [Scalable fetch](#fetch-from-scalable) and [daily job](#daily-snapshots-and-historical-prices) read from institutions.

Run the examples from the Sjel root. Keep original statements, private rules and investment policies outside the repo. JSON previews contain transaction details. Do not send them to hosted services. A hosted agent reads everything a command prints, so let it print totals and percentages only. The investing skill has the filters.

## Overview

```sh
./finance/finance overview
./finance/finance overview --months 12 --to 2026-11-30 --statements statements.csv --json
```

The [overview](overview.py) answers "where do I stand" from the ledger. It reports, in order:

1. The last row, age and row count of each account. An account with no rows for more than `STALE_DAYS` days is stale and gets an import command. List an unused account under `closed_ledger_accounts` in the [accounts file](#net-worth) to leave it out here and in steps 4 and 5. Its rows still count in the cash flow.
2. Income, spending, net and savings rate for each of the last `--months` complete months. Spending excludes transfers, card repayments and investments, as in [`summary`](#statement-coverage). A `?` marks a month without a statement check. The total savings rate is unverified until the [summary checks](#statement-coverage) pass.
3. Spending by top-level category: monthly average, share and change against the previous window of the same length. Uncategorized rows appear as a to-do.
4. [Recurring charge candidates](#statement-coverage) due in the next `UPCOMING_DAYS` days. Stale accounts are skipped.
5. Next actions: imports, categories, transfer pairs and statement checks.

Colour appears only on a terminal without `NO_COLOR`. The command never writes.

`--json` adds compact fields for the [Sjel Today card](../mac/Sjel/README.md#today): `last_month` compares the last complete month's spending with the month before, and each next action carries a short `title` and a runnable `command` beside `text`.

## Import a statement

1. Export booked transactions for one complete statement period. Keep the opening and closing balances in EUR.
2. Preview the export. Check the detected format, account and sign of a known transaction.
3. Review each possible match against the original. Check the counts and the balance difference.
4. Repeat the preview with the reviewed choices. Add `--apply` only after the preview agrees with the statement.
5. Run the same import again. Expect no new rows. Refresh the [dashboard](#statement-coverage).

```sh
# Synthetic dates and balances. Use the same account label on every import.
./finance/finance ledger-import ing.csv --account assets:bank:ing \
  --period-start 2026-08-01 --period-end 2026-08-31 \
  --opening-balance 164.94 --closing-balance 2500.00 --json
./finance/finance ledger-import card.csv --source amex \
  --account liabilities:card:amex --rules rules.toml --json
```

| Source | What the importer reads | Check before use |
|---|---|---|
| Amex Germany | Day-first dates, German amounts with two decimals, inverted signs, the reference in `Betreff`, quoted fields with line breaks, and the optional `Kategorie` column | Refunds reduce expenses. Repayments are transfers. Check the two sides against the bank debit. See [Amex billing cycles](#amex-billing-cycles). |
| ING Germany | The header after the preamble, amount and balance currencies, and running balances | Keep statement order. Each balance must agree with the previous balance plus the booked amount. A closing mismatch blocks the write. |
| Trade Republic | [Native cash and trading rows](https://github.com/portfolio-performance/portfolio/issues/6459) and the shorter German layout | The [net cash amount](https://github.com/whisper-money/whisper-money/issues/1334) includes signed fees and taxes. Corporate actions without cash are skipped. One with cash stops the import. This does not rebuild positions. See [Trade Republic final import](#trade-republic-final-import). |
| Scalable Capital | A [`scalable-fetch` snapshot](#fetch-from-scalable) folder, or the broker CSV export for the cash account. See [Broker activity](#broker-activity). | The CSV has no balance. Supply both statement balances. |
| Generic | Named amount or debit and credit columns | Use `--source generic` with `--date-order`, `--skip-rows` or `--invert-sign` when needed. |

The ledger and the settings files (`accounts.toml`, `guide.toml`, `plan.toml`, `rules.toml`, `policy.toml` and the sale plan) live in `~/Library/Application Support/Sjel/Finance`. That folder does not sync to other devices. Original statements and broker snapshots are in `~/Documents/Finance`, which Google Drive syncs. The note `Ledger.md` stays in the vault under `Areas/Finance/Ledger`. The nightly [vault backup](../vault-backup/README.md) covers all three.

`SJEL_FINANCE_DATA` names another data folder. With a test vault in `SJEL_VAULT` it is required, so a test cannot write into the real ledger. Statements then stay in that data folder. `SJEL_DOCUMENTS` names another documents folder. Each yearly CSV contains `date,description,account,amount,currency,category,source_id`. Use `--ledger-dir` to test a separate directory.

The main ledger requires both dates and both balances for additions. Use signed account balances, including negative card debt. A separate test directory permits the first import of each account without balances. Later additions require both balances. Supplying dates also checks the projected row count and net movement against the export. A failed check blocks the batch.

### Resolve possible duplicates

A bank reference identifies a row within an account. Without a reference, Sjel hashes the date, signed amount, currency, text and occurrence number within the export. Without a bank ID, two identical purchases in separate partial exports can be indistinguishable. Use complete periods.

Use `--match-account` only for an older label of the same account. Sjel reserves matching IDs before comparing dates and amounts. The JSON preview lists `candidate_ids` for ambiguous rows. Compare them with the ledger. The `suggested_review` object proposes one-to-one matches with identical dates and amounts. It prefers identical descriptions. Otherwise it pairs rows only when that date and amount occur equally often on both sides. It does not approve them.

Pass `--review review.json` with just the reviewed mapping. Each key is the incoming `source_id`. Use a candidate ID for a match you checked or `"new"` for a distinct transaction. Keep the reviewed file for repeat imports of historical data.

```json
{"incoming-id-a": "existing-ledger-id", "incoming-id-b": "new"}
```

[Ledger storage](ledger_store.py) checks headers, years and IDs before writing. It stages each changed year and replaces each file atomically. On a failed rename it attempts to restore earlier files. A multi-year update cannot survive every crash as one transaction. Avoid concurrent edits on other devices.

Rows written before bank references were hashed have other IDs, so a replay lists them as `review`. Save the proposals with `jq .suggested_review preview.json > review.json`. Check that `review_count` equals the number of proposals, spot-check some against the ledger, then repeat the preview with `--review review.json`.

### Amex billing cycles

Amex has no API. Export one statement cycle at a time as CSV, for example the 20th to the 19th of the next month, and download the matching PDF statement.

```sh
# Synthetic balances: previous statement 1.247,06 owed, new statement 55,00 owed.
./finance/finance ledger-import amex-2026-09.csv --source amex \
  --account liabilities:card:amex-platinum --rules rules.toml \
  --period-start 2026-09-20 --period-end 2026-10-19 \
  --opening-balance -1247.06 --closing-balance -55.00 --json
```

Without the PDFs, the Excel export of the open cycle also works. Its sheet "Transaktionsübersicht" states "Vorheriger Saldo", the closing balance of the last closed cycle.

Copy two numbers from the PDF statement:

| Flag | Statement line | Sign |
|---|---|---|
| `--opening-balance` | "Saldo der Vorabrechnung" | Negative when you owed money. |
| `--closing-balance` | "Neuer Saldo" | Negative when you owe money. A credit balance is positive. |

The ledger stores card debt as a negative balance. Charges are negative and repayments positive, so the opening balance plus the net movement must equal the closing balance. A mismatch blocks `--apply`. The period dates are the cycle dates printed on the statement. If the balances differ by a charge near a cycle boundary, compare the CSV date of that row with the statement (unverified: the CSV may date a row by purchase, the statement by booking).

The preview reports `continuity` against the ledger rows of the same account and `--match-account` labels:

- `overlap` lists the ledger rows inside the export's dates. Rows with the same `Betreff` count as `duplicate_source_id`. Older rows need [the review step](#resolve-possible-duplicates).
- `gaps` lists each stretch of more than `CONTINUITY_QUIET_DAYS` days without ledger rows next to the export, as `missing <from>..<to>`. Import the missing cycle or confirm that the card had no bookings. A gap does not block the import.

The `Kategorie` column holds Amex's own label, such as `Group-Subgroup`. `AMEX_CATEGORY_HINTS` in [rules.py](rules.py) maps it to a ledger category. Sjel tries the full label, then the group before the first `-`. The hint applies only to a row that no rule classifies and that would otherwise be uncategorized. The JSON preview marks such rows with `hinted` and counts them in `hinted_new_count`. The text preview marks them with `*`. The label names in the table are unverified, apart from `Miscellaneous-Other`, which the real export shows and which has no hint. Override or switch off a label in `rules.toml`:

```toml
[amex_categories]
"Restaurant-Bar & Café" = "expenses:going-out:bars"
"Travel" = ""
```

A ledger can hold two separate Amex cards, such as `liabilities:card:amex` and `liabilities:card:amex-platinum`. Each card has its own statements and its own balance chain. Import each card's cycles to its own account, with that card's statement balances. Do not join the two with `--match-account`. When a card closes, its final statement must close at 0.00.

### Trade Republic final import

The ledger takes the cash history from the account statement PDF ("Kontoauszug"), which the app offers for any period. [`trade_republic_pdf.py`](trade_republic_pdf.py) reads it with `pdftotext` from the [Brewfile](../shell/Brewfile).

```sh
./finance/finance ledger-import "Kontoauszug.pdf" --rules rules.toml --json > preview.json
```

- **Checks:** each booking prints the balance after it. The reader stops when a booking does not follow from the previous balance, or when the bookings miss the printed totals.
- **Balances and period** come from the PDF. Do not pass them.
- **IDs:** the PDF prints none. Date, amount and balance identify a booking, so a longer statement repeats the same IDs.
- **Amounts** are net of tax, as booked. The app's CSV prints dividends and interest before tax. Do not mix the two.
- **Expired certificates:** a positive `Ertrag` with "Warrant Exercise" in its text is the payout of an expired certificate. It imports as a sale, not as a dividend. An already imported row keeps its category.
- **Existing rows** from another source need [the review step](#resolve-possible-duplicates). Keep the review file and pass it again on every later import.

To update, export a statement from the first day after the last import. Its opening balance must equal the last imported balance. To close the account, its closing balance must be 0.00.

The `trade-republic` adapter also reads the app's transaction CSV ([layout](https://github.com/portfolio-performance/portfolio/issues/6459)). The vault ledger does not use it.

## Drop files

`inbox` takes dropped bank CSVs and PDFs. It recognizes each file, checks it, imports it when every check passes, and files a copy in `~/Documents/Finance`. The original stays where it is. Sjel for Mac calls it after a drop.

```sh
# input.json: {"files": ["/full/path/umsatz.csv"], "answers": {}}
./finance/finance inbox --input input.json --json
./finance/finance inbox --input input.json --apply --json
```

Without `--apply` nothing is written. The checks are those of [`ledger-import`](#import-a-statement) for the main ledger: a period, both balances, and no unresolved match. [`rules.toml`](rules.py) in the ledger directory sets the categories.

| File | Period and balances | What happens |
|---|---|---|
| ING CSV | From the running balances in the file | Import. An export of a savings account needs the account as an answer. |
| Trade Republic account statement PDF | From the PDF | Import. The Trade Republic CSV is refused because its amounts differ from the PDF. |
| Amex CSV | From an Amex statement PDF in the same drop, otherwise from your answer | Import. See [the card](#which-amex-card). |
| Amex statement PDF | From the PDF. **The layout is unverified.** [`amex_pdf.py`](amex_pdf.py) refuses a statement that it cannot read in exactly one way. | Filed. It holds no bookings for the ledger. |
| Scalable CSV | None | Nothing. [`scalable-fetch`](#fetch-from-scalable) is the source for Scalable. |
| Other PDF | None | Filed when its first page names the bank's full company name, and the text gives one document type and one year. Otherwise nothing. |

PDFs need `pdftotext` from the [Brewfile](../shell/Brewfile). Links, folders and files over `MAX_BYTES` are refused.

### States and answers

| State | Meaning |
|---|---|
| `ready`, `file` | Every check passed. `--apply` imports or files it. |
| `imported`, `filed` | Done in this run. |
| `known` | The ledger or the documents folder already has it. |
| `needs` | `questions` lists the missing answers: `account`, `period`, `balances` or `matches`. |
| `failed` | A check failed. `message` names it. The other files continue. |
| `unknown` | Sjel cannot read it. Nothing happens to it. |

Run the command again with the answers. Pass all files of the drop again, so that an Amex CSV keeps its statement PDF.

```json
{"files": ["/full/path/amex.csv"],
 "answers": {"/full/path/amex.csv": {"account": "liabilities:card:amex",
   "period_start": "2026-09-20", "period_end": "2026-10-19",
   "opening_eur": "-1247.06", "closing_eur": "-55.00"}}}
```

Card debt is negative, as in [Amex billing cycles](#amex-billing-cycles). `"accept_matches": true` accepts exactly the listed `matches`. A file whose bookings are all in the ledger is `known` without a question. When the opening balance equals the ledger balance before the period, a similar booking from before the period is not a match, and pairs that also reach the closing balance need no answer. When Sjel cannot pair every possible match, the file fails. Compare those rows with `ledger-import` and [a review file](#resolve-possible-duplicates).

### Which bank account

ING files go to the ledger account of the entry with `institution = "ING"` in the [accounts file](#net-worth). Several entries, or a ledger with another bank account and no entry, make Sjel ask.

### Which Amex card

Sjel picks a card only on evidence, and asks when the evidence is missing or disagrees:

- The ledger already has bank references from the file under one card.
- The opening balance equals the ledger balance of one card before the period.
- The head of the matching statement PDF names the Platinum card.

### Copies and undo

Copies go to `~/Documents/Finance/Statements/<Institution>/`. The filename includes the period, for example `2026-11 ING transactions.csv`.
Sjel checks both the institution folder and the previous year folders for identical content. It keeps older copies in place.
Different content under the same name gets a number.

One run is one change in [`changes.py`](changes.py). Files import in date order, and each is checked against the ledger plus the files before it. `finance edit undo` puts the ledger back and removes the copies.

## Fetch from the bank (FinTS)

[`fints_fetch.py`](fints_fetch.py) signs in over FinTS with [python-fints](https://python-fints.readthedocs.io/en/latest/) and fetches booked transactions and balances. It is read-only: it sends no transfers and no orders. It is a uv script with its own dependency, so `finance.py` stays on the standard library. Bank presets live in its `BANKS` table. Only ING is in it.

Setup, once. Each command prompts for the secret, so it stays out of the shell history:

```sh
security add-generic-password -s sjel-fints-product-id -a sjel -w
security add-generic-password -s sjel-fints-ing -a <ing-login-name> -w
```

The first item holds the FinTS product ID (private notes). The second holds the ING online-banking password. Its account is the login name, so `--login` is optional.

```sh
uv run finance/fints_fetch.py --bank ing --from 2026-10-01 --to 2026-12-18 --out ~/Downloads/fints
```

The script writes `fints-<bank>-<from>-<to>.csv` in the [generic layout](#import-a-statement) and `balances.json`, then prints the `ledger-import` preview command with both balances. It refuses an `--out` inside the repo. The closing balance is the last statement closing balance (MT940 `:62F:`), or the current balance when `--to` is today. The opening balance is the closing balance minus the booked movements. When the bank returns neither balance, take both from the statement. Use `--iban` when the login has several accounts. Pending rows are left out.

The script answers app approvals (decoupled TAN) by polling and reads other TANs from stdin.

Limits:

- ING serves 90 days of history over FinTS and signs in only if you logged in to online banking in the last 90 days ([ING FAQ](https://www.ing.de/hilfe/log-in/fints/)). The script refuses an older `--from`. Import older months from the ING CSV export.
- FinTS rows carry no bank ID, so Sjel hashes them. They do not match rows from the ING CSV adapter. Keep to one source per period, or review the matches.
- Unverified: whether ING still serves transactions to a self-registered client in 2026. ING's FAQ still offers FinTS reads, and [MoneyMoney](https://moneymoney.app/banken/) reads ING transactions from ING's FinTS server and uses PSD2 only for business accounts. The latest public python-fints report of a working ING login is from 2025-10 ([#197](https://github.com/raphaelm/python-fints/issues/197)). The first live run settles it.
- Scalable Capital is not a preset. No public FinTS server address was found (checked 2026-12-18).

## Fetch from Scalable

[`scalable-fetch`](scalable_fetch.py) reads the broker account through the official [`sc` CLI](https://github.com/ScalableCapital/scalable-cli).

Setup:

1. On the Scalable web platform, open Profile → Security → Agentic Investing and enable **Scalable CLI**.
2. Install the CLI from the [Brewfile](../shell/Brewfile). Homebrew needs `brew trust --formula ScalableCapital/tap/scalable-cli` first.
3. Run `sc login` in your own terminal and approve it in the browser. Do not let an agent do this step. For a session that cannot change anything, use `sc login --local-read-only`.

```sh
./finance/finance scalable-fetch
```

Each run writes a timestamped folder to `~/Documents/Finance/Statements/Scalable/`. Reports also read snapshots from older year folders.
Each snapshot contains `holdings.json` and a folder for each account, `broker` and `overnight`.
The account folders contain the balance and all transaction pages. The command adds up each history and compares it with the balance. When they match, it prints the `ledger-import` preview command for that account. The output shows counts and totals only. The command calls read commands only. It exits 1 and keeps the files when a check fails.

- A session ends after 24 hours without a request, and after seven days at most ([limits](https://github.com/ScalableCapital/scalable-cli/blob/main/public-docs/automation.md)). Then repeat step 3.
- `sc login` gives a session that can trade. The investing skill requires a preview and a separate yes for each order. This is an instruction to the agent, not a technical lock.
- To cap or block orders on this Mac, set `max_order_notional` or `allowed_isins` in `~/.config/scalable-cli/config.toml` ([trade controls](https://github.com/ScalableCapital/scalable-cli/blob/main/public-docs/configuration.md#local-trade-controls)). To revoke the session, turn off the CLI switch from step 1.
- `total` in the transaction pages of `sc` 1.4.0 counts one page, so it does not prove a complete history.
- `ledger-import <snapshot>/broker` and `ledger-import <snapshot>/overnight` post cash. Replaying a full history adds only new rows.
- The CSV export and the snapshot use different IDs for trades. Keep one account to one source. The vault ledger uses the snapshot.
- `sc` returns fractions of a cent. The import rounds each row half-up (checked against a real balance, 2026-12-22).

### Daily snapshots and historical prices

Run `./finance/finance broker-daily` to capture a Scalable valuation and start the price backfill.
For recurring collection, enable the [hourly job](../web/README.md#finance-and-mac) and run `touch ~/.config/sjel/finance-daily`.
Move the marker away to pause. Local collection and web uploads have separate switches.
Use `sc login --local-read-only` in your own terminal when Scalable requires another login.

The [daily job](broker_daily.py) takes the first usable snapshot of each Berlin calendar day while the Mac is awake.
It accepts a manual export for that day. This is a point in time, not necessarily a market close.
The job checks the account, cash and units before it moves a new export into the usual list.
Rejected exports stay in `Broker history/Rejected` of the data folder, which does not sync. Check pending orders and the selected portfolio.
The job can retry later. It never writes ledger rows or places orders.
When every quote is outdated, as on a night, a weekend or a holiday, the job reports `waiting` and saves no snapshot.
It still checks the account, cash and units. Old quotes among new ones, or none new within `CLOSED_DAYS`, report `check`.

Each run can fetch a small batch of [Scalable price histories](https://github.com/ScalableCapital/scalable-cli/blob/main/public-docs/commands.md#portfolio-and-market-data).
The job starts with long histories, including sold securities, and keeps earlier price files when filling recent gaps.
The private `Broker history` folder beside the yearly ledger files holds prices, portfolio charts and the last job status.
Once per Berlin day the job saves Scalable’s full portfolio chart in `Portfolio/YYYY-MM-DDTHHMMSS/max.json`.
It checks the account, dates and coverage first. If the refresh fails, the last valid chart stays available.
The job uses `BATCH` and `RETRY_DAYS` in the daily module to limit requests.

Use `./finance/finance broker-returns --json` to inspect `portfolio`, `daily`, `estimates.values` and `estimates.missing_months`.
Each portfolio reading contains only the Berlin date and the broker’s valuation in cents.
The [reconstruction](price_history.py) replays the latest reconciled history, starting with zero cash and units.
It uses the booked day and completed EUR candles for the exact securities held that day.
It treats an interval ending at local midnight as the previous day.
Long histories can contain weekly or monthly intervals. Their dates mark the end of each interval.
A missing close, negative units or a matched transfer in progress leaves a gap.
Corporate actions, price adjustments and booking times can affect estimates. Compare them with statements.
Only measured snapshots supply the [gain comparison](#broker-funding-and-investment-gain).

### Scalable statements

The [daily job](#daily-snapshots-and-historical-prices) can also collect new broker statements.
This needs Interceptor in Safari, a signed-in Scalable mailbox in German and Safari downloads in `~/Downloads`.
Downloading a statement can mark it as read. The job never signs in or approves prompts.

1. Enable the daily job above. Run `./finance/finance broker-daily --enable-statements` in your own terminal.
2. Enter the recipient line from a statement. The private setting stores its hash and the start date.
3. Check **Investments → Look closer → Statements and funding** after the next hourly run.
   Move `~/.config/sjel/finance-statements` away to pause collection.

The [collector](broker_statements.py) reads new deliveries from the start date with a week of overlap.
It uses the download controls for recognized account, tax, interest and securities transfer documents.
It skips overnight savings and individual trade confirmations. It stops after one successful check per Berlin day.
A missing Safari connection can retry next hour. A stale broker quote does not block the mailbox.

The job keeps the download and files a copy in `Finance/Statements/Scalable`. Each filename starts with the issue date.
It checks the issuer, recipient, type and date. Identical PDFs share one archive copy. Corrections get separate files.
If a download is uncertain, check the mailbox and Downloads before running `./finance/finance broker-daily --retry-statements`.
That command can repeat a download. It leaves valuations and the ledger alone.

### Funding review

`broker-returns --json` compares posted net funding with the portfolio valuation less absolute return through the last common coverage date.
It uses the latest matching `Funding with statements.csv` beside a full `max.json` in the private portfolio archive.
The [reader](broker_returns.py) requires a matching account, portfolio, date and change in cents.
It checks that taxes less refunds, estimated interest deductions and unexplained amounts add up.
New or revised differences stay open until reviewed. A downloaded PDF supplies no automatic tax classification.
The web report includes numeric changes, review flags, PDF counts, dates and collection status.
PDFs, mailbox rows, recipient hashes, paths and free-text findings stay on the Mac or in the private document archive.

### Compare reconstructed balances with Scalable

Use the saved daily chart or save `sc broker chart --timeframe max --json` in a new private file outside the repository.
Run `./finance/finance broker-returns --compare "$chart"` with that file path in `chart`.
Add `--json` for the broker dates, values and differences in cents.
The [comparison](broker_returns.py) requires a matching portfolio and a distinct, increasing sequence of Berlin dates.
It subtracts the broker balance from the reconstructed balance. A null difference means no independent estimate.
The separate closing reference and shorter chart windows stay out of this comparison.

The reconstruction also reads individual Scalable security charts in `Broker history/Security charts`.
For `sc broker chart --isin "$isin" --timeframe max --json`, use the filename `<ISIN>.json`.
Use `<ISIN>-1y.json` or `<ISIN>-6m.json` for the corresponding shorter windows.
The latest timestamped EUR quote on a completed date takes precedence over a candle.
The [price reader](price_history.py) can adjust earlier units for a recorded full-position split.
It requires the same security on both legs and independent price evidence from nearby trades.
Same-day swaps cancel before matching legs across days. Remaining differences can reflect quote times or unrecorded corporate actions.
For closed positions without a recorded adjustment, `possible_basis` flags a possible change in units.
It compares trade amounts per unit with the historic price ranges, independently of portfolio balances.
The hypothetical `extra` is in cents. It never changes reported values or estimates.

For positions sold before a later split or bonus issue, record reviewed evidence in private `Broker history/verified-actions.json`.
Use an object keyed by ISIN. Each entry holds the first adjusted trading date (`ex_date`), integer `factor`,
an HTTPS `source` and `prices` mapping each reviewed Berlin date to its adjusted EUR quote as a decimal string.
Verify both the issuer action and the price basis against historical trades before recording a quote.
Only a matching quote before the ex-date qualifies. The position must have closed through trades before that date.
A recorded split takes precedence. Remove an entry to stop applying that correction on the next report.
The report includes the corrected estimate and `verified_adjustments` with each factor and change in cents.
The source and security identifier stay on the Mac. Broker balances, funding and cash stay unchanged.

## Statement coverage

```sh
./finance/finance recategorize --rules rules.toml --year 2026
./finance/finance summary --year 2026 --json
./finance/finance summary --year 2026 --dashboard
./finance/finance summary --year 2026 --dashboard --statements statements.csv --apply
```

`recategorize` previews changes to uncategorized rows. Add `--apply` to save them. Use `--all` only to review existing classifications too.

The [dashboard](coverage_report.py) replaces only the section between `<!-- sjel-finance:start -->` and `<!-- sjel-finance:end -->` in `Ledger.md`. A preview never writes. Refresh it after changes. Without statements, coverage remains unknown.

Supply independent calendar-month totals for every account in scope, including inactive months. Use signed EUR balances and count booked transactions, excluding opening entries. For example:

```csv
month,account,opening,closing,count
2026-08,assets:bank:ing,164.94,2500.00,2
```

The check compares counts, net movement and consecutive balances. It cannot detect an omitted account absent from both inputs. A card billing cycle spanning two months needs its own import check.

Summary figures describe recorded rows. A salary gap between observed months suppresses the aggregate savings rate and reserve estimate. Treat `basis: observed_rows_only` as incomplete. The dashboard hides savings and the CLI withholds investable surplus until the selected months pass the checks. Each month needs salary and matching statements. Resolve uncategorized entries first. Account filters cannot establish household savings.

A statement can balance even when a transfer lacks its other leg. Check `unmatched_transfer_ids` in the JSON report. Each pair needs opposite amounts, different accounts, matching currencies and evidence of the transfer route. An ambiguous pair or a counterpart outside the period blocks the budget check.

`recurring_candidates` lists possible monthly, quarterly and annual charges. Sjel groups debits by account and category, then compares descriptions. The first two of the last three amounts must match. Sjel allows four days of date variation and reports the latest price change. The next date must follow the end of the selected data. Use `--to` for an explicit cutoff. Check that each charge still applies before budgeting for it.

### Suggest categories

```sh
./finance/finance categorize-suggest --year 2026
./finance/finance categorize-suggest --emit-rules >> suggested.toml
```

[`categorize-suggest`](categorize.py) proposes one rule per merchant for uncategorized rows. It never writes. It learns from categorized rows of all years. `--year` limits only the rows it suggests for.

Sjel reduces each description to a merchant key. It reads the first segment, drops `PAYPAL *` and `SumUp *` prefixes, numbers, IBANs, legal forms and card-terminal words, and spells umlauts out. It looks up the longest key with history of the same sign. It then shortens the key while history still agrees. A two-letter first word, such as a terminal code, keeps its neighbour.

A rule reaches `high` confidence only when every history row with that key has one category and `--min-support` rows agree (default 2). Its regex must also cover its grouped rows and match no history row of another category. Keys with several categories appear as ambiguous. Token-overlap hints never become rules. The report lists the largest merchants still without a rule.

`--emit-rules` prints the `high` rules as `[[rules]]` blocks with `sign`. Repeated unresolved merchants follow as commented templates without an account. Review the blocks, append them to `rules.toml` and run `recategorize` to preview.

The command also checks the rules file: `--rules`, or `rules.toml` in the ledger directory. It reports invalid regexes, rules that match no row, rules that an earlier rule always wins, and rules that disagree with categorized rows.

## Broker activity

```sh
# Synthetic balances. Whole history: the opening balance is 0, the closing balance is today's cash.
./finance/finance ledger-import ScalableCapital-Broker-Transactions.csv \
  --period-start 2024-01-01 --period-end 2026-12-18 \
  --opening-balance 0 --closing-balance 890.98 --json
./finance/finance scalable-review page1.json page2.json --json
```

`ledger-import` reads the Scalable broker CSV export (web: Broker → Transactions, export) into `assets:broker:scalable:cash`. The other source is a [snapshot](#fetch-from-scalable). The [reader](scalable.py) requires the exact header `date;time;status;reference;description;assetType;type;isin;shares;price;amount;fee;tax;currency` and German numbers.

- **Balances:** `--apply` always needs both statement balances, also in a separate test ledger.
- **Posted:** status `Executed` with a non-zero cash movement. Cash is `amount + fee + tax` with the signs as written, rounded half-up to cents. `source_id` comes from `reference`.
- **Skipped and counted** in `skipped`: `cancelled` (also rejected, expired), `pending` (open) and `no_cash` (executed rows without cash, such as corporate actions). Any other status stops the import.
- **Categories** come from `CASH_TYPES` in `scalable.py`: deposits and withdrawals are `transfers:bank`, buys, sells and savings plans `transfers:investment`, distributions and interest income, fees and taxes expenses. An executed type with cash that is not in the table stops the import. So does a deposit, withdrawal, buy, sell or savings plan with the wrong sign.
- **Transfers:** an ING row whose payee contains "Scalable" pairs with a Scalable deposit or withdrawal of the opposite amount within `--transfer-window` days. This works in either import order. The ING row gets `transfers:bank` even if a rule matches.
- **Unverified:** the sign convention of `fee` and `tax`, the cent rounding, and whether `date` is the booking date (it is the execution date, and trades settle later). The balance check catches all three. Keep each period's end clear of unsettled trades.

`scalable-review` checks [scalable-cli transaction pages](https://github.com/ScalableCapital/scalable-cli/blob/main/public-docs/commands.md). Supply them in export order. Keep the same filters and follow both cursors. The reader checks account identity, transaction IDs, counts, final cursors and totals when available. `totals_checked` refers only to the exported selection. A filtered export cannot establish full history. It only counts statuses and summary types. It never posts cash. `sc broker cash-breakdown --json` reports today's `cash_balance`. Use it as the closing balance for a period that ends today.

## Investment scenarios

```sh
./finance/finance portfolio holdings.json positions.csv --check-positions control.csv
./finance/finance policy-check policy.toml --json
./finance/finance allocate --policy policy.toml --holdings holdings.json --check-positions control.csv
```

Choose one valuation date for every account [snapshot](holdings.py). Export EUR values. The reader accepts German or English holdings CSVs and flat JSON lists under `holdings`, `positions`, `securities` or `items`. Check [Scalable’s output](https://github.com/ScalableCapital/scalable-cli/blob/main/public-docs/commands.md) against the statement before use. The reader rejects pending pages and separate crypto positions. Missing acquisition costs leave gains unknown.

```json
[{"broker":"Example","isin":"TEST","shares":10,"market_value":1000,"currency":"EUR","asset_class":"equity"}]
```

Use `--check-positions` with an independent control CSV. It compares all account and instrument pairs before consolidation. A mismatch stops the command. Without this file, the scenarios have no statement check.

```csv
as_of,broker,isin,shares,market_value,currency
2026-08-31,Example,TEST,10,1000,EUR
```

Optional `--etf-holdings` accepts a JSON map such as `{"TEST":{"Company A":5}}`. Use consistent company names. The JSON report lists the contributing instruments for each company and reports overlap across positions. All percentages use the whole portfolio as the denominator.

Use `portfolio holdings.json --fund-data funds.json` for weights and annual expense ratios from fund factsheets. Use percentage points. For example, 0.2 means 0.2 percent. The report shows coverage for each dimension. A missing fee leaves the portfolio ratio unknown. Enter zero only for a known zero cost.

```json
{"country_pct":{"TEST":{"Germany":25}},"sector_pct":{"TEST":{"Health":10}},"annual_fee_pct":{"TEST":0.2}}
```

Scalable can quote a security in a different currency from its valuation. Sjel checks the valuation currency. Check the portfolio ID against the broker field in the control file. Resolve pending quantities, stale quotes and crypto positions separately. Use `--by-isin` if the snapshot lacks asset classes. A position check compares quantities and values. It cannot prove the export date if the snapshot lacks one.

The [planner](planning.py) uses a separate policy. These values illustrate the file format. They are not personal targets.

```toml
tolerable_loss_eur = 3000
custodians = ["Example"]
review_by = 2027-12-31
currency = "EUR"
cash_reserve = 7000
monthly_living_expenses = 1200
target_reserve_months = 6
upcoming_expenses = 0
monthly_contribution = 1000
min_order_eur = 50
order_fee_eur = 1
savings_plan_fee_eur = 0

[targets]
equity = 70
bonds = 30

[savings_plan]
equity = 500
bonds = 300

[[goals]]
name = "Example"
needed_by = 2040-01-01
amount_eur = 20000
```

[`policy-check`](policy.py) lists each missing decision, unknown field and planner error. Without a path it reads `policy.toml` beside the accounts file, and without that file every decision is open.
For a complete policy, `--json` also gives the decisions under `decided`. `amount_eur` is optional.
`custodians` names every institution that holds assets, spelled as in the holdings `broker` field.

`allocate` prints order amounts only when nothing blocks them. It needs:

- a policy that passes `policy-check`
- matched positions no older than `SNAPSHOT_MAX_DAYS`
- holdings from every custodian and from no other
- a [budget check](#check-the-contribution-budget)

Otherwise it lists `blockers`, leaves out the order scenarios and exits 1. `--illustrate` prints example orders anyway and exits 0.
With blockers, `decision_ready` is false, even with `--illustrate`. A ready result means the inputs agree. It is not investment advice.

The class of a security comes from `[[instruments]]` in the [accounts file](#net-worth) beside the policy, or in `--accounts`. Without an entry there, `asset_class` of the holdings file counts.

Include every holding class, even a class with zero target weight. Use `--by-isin` to target instruments instead. Weights must total 100 percent or 1. Keep the cash reserve separate from the portfolio. Sjel first sets aside cash for upcoming expenses and the spending buffer.

Compare cash, purchases in target proportions, purchases to close shortfalls and an optional existing savings plan. Drift measures half the sum of absolute differences from target weights, in percentage points. It excludes cash outside the portfolio.

Enter gross amounts in `[savings_plan]`. Sjel subtracts one flat fee per order before testing the minimum. The default order fee is zero. Scheduled orders use that fee unless you specify a separate one. Sjel leaves small proposed orders in cash. It rejects a schedule that falls below the minimum or exceeds the available budget. Taxes, spreads and execution constraints remain outside the model.

### Check the contribution budget

```sh
./finance/finance allocate --policy policy.toml --holdings holdings.json \
  --check-positions control.csv --statements statements.csv \
  --from 2026-08-01 --to 2026-08-31 --json
```

Use whole calendar months. The position statement must match the end date. Include all accounts. The policy must cover average living costs. Sjel checks the contribution against average income less planned living costs. This is the total monthly contribution, not extra money on top of existing investments. A null `budget_check` means Sjel checked no cash history. Past savings do not guarantee future income.

## Broker funding and investment gain

```sh
./finance/finance broker-returns
./finance/finance broker-returns --json
```

[Broker returns](broker_returns.py) reads local Scalable exports and the yearly cash ledger. It needs no login.
Use the same `--ledger-dir` and `--accounts` as [net worth](#net-worth).
The report uses the last export on each date. It checks pagination, portfolio identity, EUR cash and all open and closed positions.
Missing pages, pending trades, unsupported crypto activity or a mismatch exclude that reading.

Investment gain in euros equals the change in securities plus broker cash, less net funding.
Deposits add funding. Withdrawals reduce it. Transfers from and to overnight savings count separately in net funding.
Trades stay inside the account. Booked distributions, interest, fees and taxes contribute to gain.
Charges included in a trade or distribution stay in that amount. See [Portfolio Performance’s treatment of transfers](https://help.portfolio-performance.info/en/reference/view/reports/performance/calculation/).

The first estimate assumes zero opening cash and units. It treats balanced same-day swaps as internal.
Equal units of one security leaving and arriving at different custodians within a day suggest an internal transfer.
Unmatched deliveries suppress the estimate. Between readings, any new securities delivery, swap, or changed earlier booking breaks the comparison.
Use the next reconciled reading as a new starting point. For percentage returns use [consecutive daily closes](#performance-and-benchmark).

JSON money fields use integer EUR cents. Each point gives cumulative flows, cash and market value.
A portfolio fingerprint distinguishes account changes. Raw identifiers, descriptions and positions stay out of this report.
Monthly totals use posted Scalable activity or the ledger when no usable export exists.
Later ledger bookings appear separately until a new export covers those dates. They never change the earlier valuation.
Trade Republic and overnight savings show ledger activity separately. Transfer signs determine direction in the ledger.
A transfer may appear in two accounts. Do not sum deposits across accounts.

## Performance and benchmark

```sh
./finance/finance performance daily.csv --json
```

Use consecutive daily closing values in EUR, including portfolio cash. Supply a comparable EUR total-return index. The first row sets the starting values. Include weekends and holidays. Do not invent prices to fill gaps.

```csv
date,close_eur,inflow_eur,outflow_eur,benchmark_index
2026-03-01,1000,0,0,100
2026-03-02,1320,200,0,105
2026-03-03,1088,0,100,95
2026-03-04,1196.80,0,0,104
```

Enter external deposits and withdrawals separately as positive amounts. Exclude trades, retained dividends and transfers within this portfolio. Following [Portfolio Performance](https://help.portfolio-performance.info/en/concepts/performance/time-weighted/), deposits enter before the daily return and withdrawals leave after it. Sjel compounds daily returns and measures drawdowns from each series’ previous peak. It rejects closing values below €1. The report shows cumulative returns over the selected period.

## German exemption orders

```sh
./finance/finance tax-review orders.csv --allowance-eur 1000
```

```csv
as_of,institution,order_eur,used_eur,stock_loss_eur,other_loss_eur
2026-03-31,A,500,200,30,0
2026-03-31,B,400,300,0,20
```

Enter the [applicable annual allowance](https://www.gesetze-im-internet.de/estg/__20.html) for one filing unit. Include every institution on one reporting date. Use positive loss balances and enter zero only when the statement shows none. The report separates unused amounts within existing orders from money you have not assigned. Missing institutions can overstate both the available allowance and your scope for new orders. Sjel does not net losses across institutions or estimate tax due.

## Sale plan

```sh
./finance/finance sale-plan plan.toml
```

`sale-plan` compares when and where to sell. For each scenario it prints the tax withheld, the tax after a tax return and the losses left.

```toml
allowance_eur = 1000
church_tax_pct = 0          # 0, 8 or 9

[[tax_years]]               # one per bank and year
institution = "A"
year = 2026
order_eur = 600
used_eur = 100              # optional, as the bank shows it
stock_loss_eur = 0          # optional, first year only
other_loss_eur = 50

[[tax_years]]
institution = "A"
year = 2027
order_eur = 600

[[positions]]
id = "ACME"
isin = "XX0000000001"       # optional, for sale-steps
institution = "A"
pot = "stock"               # direct shares. Everything else is "other"
price_eur = 150
lots = [["2022-03-01", 4, 90], ["2024-05-02", 6, 120]]   # date, units, unit cost

[[positions]]
id = "FUND"
institution = "A"
pot = "other"
exempt_pct = 30             # partial exemption of a fund
value_eur = 5000            # without lots, only the whole position can be sold
gain_eur = 2000

[scenarios]                 # id, units or "all", year, selling bank
now = [["ACME", "all", 2026, "A"], ["FUND", "all", 2026, "A"]]
split = [["ACME", 4, 2026, "A"], ["FUND", "all", 2027, "A"]]
```

- A selling bank other than the holding one means a transfer first. The report lists it. It assumes that the new depot does not already hold the same security.
- Losses count before the exemption order and carry forward within one bank. A share loss offsets share gains only.
- The tool counts `used_eur` as income that a later share loss cannot offset.
- The figure after a tax return uses the whole allowance once. It does not move losses between banks, which needs a loss certificate.
- Later years use the entered price. Order fees, foreign withholding tax, the advance lump sum of funds and the lower personal rate are not modelled.

## Net worth

```sh
./finance/finance networth
./finance/finance networth --detail --json
```

[`networth`](networth.py) adds up all accounts and shows the age of each figure. It never writes. The default output names accounts only. `--detail` adds companies and positions by name.

The accounts file is `accounts.toml` in the ledger directory. Use `--accounts` for another file.

```toml
sale_plan = "../plan.toml"      # optional, for the Sale plan. Paths are relative to this file
allowance_eur = 1000            # optional, for tax-year
funds = ["XX0000000009"]        # optional, for risk: diversified funds
closed_ledger_accounts = ["liabilities:card:old"]   # optional, for overview

[[accounts]]
id = "giro"
name = "Giro"
kind = "cash"                   # cash, savings, securities or debt
ledger = "assets:bank:example"  # sum of the ledger rows, dated by the last row
institution = "Bank A"          # optional, groups accounts for tax-year

[[accounts]]
id = "loan"
name = "Loan"
kind = "debt"
value_eur = -5000               # typed value, negative for a debt
as_of = 2026-03-31

[[accounts]]
id = "depot-a"
name = "Depot A"
kind = "securities"
as_of = 2026-03-31
positions = [                   # gain_eur is optional
  { name = "Acme", isin = "XX0000000001", value_eur = 500, gain_eur = 100 },
]

[[accounts]]
id = "depot-b"
name = "Depot B"
kind = "securities"
holdings = "b.csv"              # a holdings snapshot of this account
as_of = 2026-03-31

[[accounts]]
id = "scalable"
name = "Scalable"
kind = "securities"
scalable = "latest"             # newest scalable-fetch snapshot, dated by its folder

[[accounts]]
id = "other"
name = "Other depot"
kind = "securities"
missing = "No statement yet"    # known account without data

[companies]                     # groups a share with derivatives on it
Acme = ["XX0000000001", "XX0000000002"]

[[tax]]                         # optional, for tax-year: one per institution and year
institution = "Bank A"
year = 2026
as_of = 2026-12-22
order_eur = 500
used_eur = 410.83
stock_loss_eur = 0              # optional, unknown when left out
other_loss_eur = 88.10          # optional, unknown when left out

[[tax]]
institution = "Bank B"
year = 2026
missing = "Exemption order not checked"   # instead of the amounts and as_of

[[instruments]]                 # optional, for targets: facts about a security
isin = "XX0000000009"
class = "equity"                # a name from [targets] in policy.toml
ter_pct = 0.20                  # optional, running cost in percent a year
sector = "mixed"                # optional, such as "shipping". Use "mixed" for a broad fund
region = "world"                # optional, where the main business is
currency = "mixed"              # optional, a code such as USD, or mixed

[[derivatives]]                 # optional, for risk: long knock-out certificates
isin = "XX0000000002"
underlying_price_eur = 794.05
strike_eur = 463.21
knock_out_eur = 463.21
as_of = 2026-12-22
```

- Each account has exactly one source: `ledger`, `value_eur`, `positions`, `holdings`, `scalable` or `missing`.
- `holdings` accepts the files of [`portfolio`](#investment-scenarios). All values must be in EUR.
- `scalable` looks in the [snapshot folders](#fetch-from-scalable) beside the ledger directory. It reads `holdings.json` only. Add the cash of that broker as its own `ledger` account.
- A snapshot with an outdated quote still counts, but makes the account stale. Pending units stop the command. `portfolio` and `allocate` refuse both.
- A ledger account shows the sum of the imported rows. It equals the bank balance only if the import covers the whole history.
- Data older than `STALE_DAYS` days is stale. A stale or missing account makes the result incomplete. A missing account is not in the total.
- An overdrawn account counts as a debt, and a card credit as an asset. The totals by kind keep each account in its own kind.
- An ISIN without a company entry is its own company. A company gain is unknown if one of its positions has no gain.
- A derivative counts with its market value, not its leveraged exposure. [`risk`](#risk) shows the exposure.
- `networth` checks only the names of the `tax`, `funds`, `instruments`, `derivatives` and `closed_ledger_accounts` keys. The command that uses an entry checks its content.

## Net worth over time

```sh
./finance/finance worth-history
./finance/finance worth-history --months 12 --json
```

[`worth-history`](worth_history.py) shows net worth, securities and cash for each month end, from the data that exists. It never writes and it makes no forecast.

- A ledger account has a value from its first row on. A typed value and a dated file give one day. Each [Scalable snapshot](#fetch-from-scalable) gives a day.
- The total starts on the first day on which every account with data has a value. An account without any data is named and not counted.
- An account without newer data keeps its last value. After `STALE_DAYS` days such a point counts as `carried`.

## Targets

```sh
./finance/finance targets
./finance/finance targets --json
```

[`targets`](targets.py) compares the securities with the target weights of the [policy](#investment-scenarios). It shows the actual share, the target and the difference in percentage points for each class. It never writes and never names an amount to buy.

- The target weights are `[targets]` in `policy.toml`. The class of each security is under `[[instruments]]` in the [accounts file](#net-worth). [`allocate`](#investment-scenarios) uses the same classes.
- A security without a class is listed by name. Until each one has a class, there is no total difference, because every class can be larger than shown.
- The other figures are the currency split, the running cost and the largest company. Each names the share of the securities that it covers. The largest company counts with its [exposure](#risk).
- `policy.missing` lists the decisions that the policy lacks, in the order to make them.

- `depends` in the JSON report adds up the sectors, regions and currencies. A certificate counts with the amount that it moves, as in [Risk](#risk).
  Shares are percent of the securities, so leverage can bring a sum over 100. `unknown_pct` is the share without this fact.

## Themes

```sh
./finance/finance themes
./finance/finance themes --refresh
```

Shows how investment themes moved each time world shares fell by at least 15 percent, in euros and with dividends.
The JSON report adds the change of each complete month. The web app mixes a theme with world shares from them.

- [`themes.toml`](themes.toml) names one public fund, or an equal basket, for each theme. They are measuring tools, not proposals.
- Prices come from Yahoo Finance, an unofficial source that can stop. They serve this research only. No portfolio value uses them.
- Only `--refresh` uses the network. It sends the tickers of `themes.toml` and nothing else, so never add a holding there. It reads a price again after 30 days. When that fails, it keeps the last file and asks again after a day.
- A theme needs prices of every fund in its basket. Otherwise the report names the gap and leaves the theme out.
- World shares start in March 2008, so the fall of 2008 can have begun earlier than the report shows.
- A theme without a price at the start of a fall has no figure for it. A theme younger than ten years has no yearly figures.
- A month counts only when every price was read after its end. The web app balances the chart and the yearly figures of a mix each month. In a past fall it leaves both parts alone.
- The report does not mix a theme with your own holdings. Their price histories are weekly or monthly, and some are too short for a past fall.

## Sources

```sh
./finance/finance sources
./finance/finance sources --json
```

[`sources`](sources.py) lists how each account gets its data, how old that is and the next step. Accounts without data come first, then the oldest data. It never writes.

## Tax year

```sh
./finance/finance tax-year
./finance/finance tax-year --year 2025 --json
```

[`tax-year`](tax_year.py) shows, for each institution, the capital income booked in the ledger beside the exemption order and loss balances you typed. It reads the [accounts file](#net-worth) and never writes. The output names institutions, not companies or positions. `--json` adds the income of each month.

- **Income** is the sum of the categories `income:interest` and `income:investments:dividends` over the ledger accounts with that `institution`. `expenses:tax` is the tax booked, with a refund as a positive amount. An account without `institution` or of kind `debt` is left out.
- **Amounts are as booked.** Some banks book income after withheld tax. Income and the used order therefore do not have to match.
- **Orders** come from the `[[tax]]` entries. Copy them from the bank and set `as_of` to the date of that status.
- **Unassigned** is the allowance minus the known orders. It is an upper limit while an order is unknown. A negative figure means that the orders exceed the allowance.
- **Loss balances** you leave out show as unknown. That is not a gap, because some banks do not show them.
- An unknown income, order or allowance is a gap and makes the result incomplete. It never counts as zero.

## Tax returns

```sh
./finance/finance tax-returns
./finance/finance tax-returns --json
```

[`tax-returns`](tax_returns.py) shows for each year how far the income tax return is, which documents are open and until when it can be filed. It never writes. The file is `tax-returns.toml` beside the [accounts file](#net-worth). Use `--file` for another one.

```toml
[[returns]]
year = 2025
duty = "unknown"        # required, voluntary or unknown
state = "collecting"    # check, collecting, ready, filed or assessed
next = "Ask the employer for the certificate"   # optional

[[returns.documents]]
name = "Wage tax certificate"
from = "Employer"       # optional
state = "missing"       # missing, requested or have

[[returns]]
year = 2024
duty = "voluntary"
state = "filed"
filed_on = 2025-05-02   # optional, only for filed and assessed
```

- **You set `duty`.** The rules are in [EStG § 46 (2)](https://www.gesetze-im-internet.de/estg/__46.html), for example other taxable income above €410. Sjel does not decide it and does not calculate a tax.
- **Required:** until 31 July of the next year ([AO § 149 (2)](https://www.gesetze-im-internet.de/ao_1977/__149.html)). A tax adviser has more time, and the tax office can ask earlier. Sjel knows neither.
- **Voluntary:** four years after the end of the year ([AO § 169 (2)](https://www.gesetze-im-internet.de/ao_1977/__169.html), [§ 170 (1)](https://www.gesetze-im-internet.de/ao_1977/__170.html)).
- **Unknown** shows the earlier date with "if required".
- A date on a weekend or on 1 January moves to the next working day ([AO § 108 (3)](https://www.gesetze-im-internet.de/ao_1977/__108.html)).

## Risk

```sh
./finance/finance risk
./finance/finance risk --json
```

[`risk`](risk.py) shows how much depends on single companies, and what a price fall would cost. It uses the positions of [`networth`](#net-worth) and never writes. The output names companies and positions.

This is a simple model, not a forecast. It ignores price gaps at the open, spreads, currency and changing financing levels.

- **Exposure** is the amount of shares that would move by the same euros. For a share it is the value. For a knock-out certificate it is value × underlying price / (underlying price − strike). Exposure can exceed 100% of the securities.
- **Effective holdings** tells how many equally large companies would be as concentrated as yours. Ten holdings with one very large one can count as two. The formula is 1 / sum of squared exposure weights. A fund counts in the total but not in the sum, because it is spread already. Without a single company the figure is unknown.
- **Crashes:** every security falls by 20, 40 or 60 percent. Cash stays the same. A certificate loses value faster and is worth 0 at or below its knock-out.
- **Single falls:** each of the three largest companies, without funds, halves while the rest stays.
- **Certificates** need a `[[derivatives]]` entry with current prices. Only long certificates are supported. An entry for a position you do not hold is ignored. Map the ISIN under `[companies]`, or the certificate counts as its own company.
- **Gaps** include those of `networth`, certificate data older than `STALE_DAYS` days, positions whose name looks like a derivative but that have no entry, and securities accounts without positions. The last two count at market value. ISINs under `funds` are not checked for such names.

## Plan

```sh
./finance/finance plan
./finance/finance plan --json
```

[`plan`](plan.py) shows where money sits, how it flows between the places, and which decisions are open. It never writes. The plan file is `plan.toml` beside the [accounts file](#net-worth). Use `--plan` for another file.

```toml
[[nodes]]
id = "job"
name = "Employer"
role = "Income"                 # free text
state = "active"                # active, closing or planned
column = 0                      # 0 to 4, left to right position in the map

[[nodes]]
id = "giro"
name = "Bank A"
role = "Main account"
state = "active"
accounts = ["giro"]             # optional: ids from the accounts file, summed
column = 1

[[links]]
from = "job"
to = "giro"
label = "Salary"
state = "active"                # active, ending or planned
ledger = "assets:bank:example"  # optional, together with categories
categories = ["income:salary"]

[[decisions]]
id = "main-account"
title = "Main account"
state = "open"                  # open, later or decided
due = 2026-12-30                # optional
choice = "Keep Bank A"          # optional, required when decided
note = "Areas/Finance/Example.md"   # optional, path inside the vault

[[decisions.options]]           # optional
name = "Bank A"
recommended = true              # optional, at most one per decision
pros = ["No move"]
cons = ["Monthly fee"]
```

- **Value** of a place is the sum of its accounts as [`networth`](#net-worth) reports them. It is unknown without accounts, or when one of them has no value. The second case is a gap. A stale value is not a gap here, because `networth` shows the age.
- **Flow** of a link is the net sum of the ledger rows in exactly these categories, without a sign. It covers the last `YEAR_DAYS` days including today. Subcategories need their own entry. No matching rows give 0.00, so check the spelling of the account and categories.
- **Decisions:** open ones come first by due date, then `later`, then `decided`. An overdue open decision is a gap.
- An unknown key, node or account id stops the command.

## Guide

```sh
./finance/finance guide
./finance/finance guide --json
```

[`guide`](guide.py) shows the owner's investment rules with live prices. It never places an order. The rules file is `guide.toml` beside the [accounts file](#net-worth). Use `--guide` for another file.

```toml
limit_pct = 15                  # largest share of securities per company, with leverage
band_pp = 5                     # optional: how far a class may be from its target, in percentage points

[reserve]                       # emergency money
eur = 10000
account = "savings"             # an id from accounts.toml

[keep]                          # money for card bills
eur = 1000
account = "giro"

[[pending]]                     # a charge that the card balance does not include yet
name = "Train tickets"
eur = 120

[[positions]]
name = "Acme turbo"
company = "Acme"                # a name from `risk`
isin = "XX0000000002"
chart_isin = "XX0000000001"     # optional: the share of a certificate
chart_name = "Acme share"       # optional
earlier_isins = []              # optional: ISINs before a change, to find old trades

[[positions.steps]]
when = "above"                  # or "below"
price_eur = 150                 # price of chart_isin
quantity = 10                   # leave out to only decide again
state = "proposed"              # proposed, decided or done
```

- Free to invest is cash and savings, minus the reserve, minus the larger of `keep` and the open card bills.
- An "above" step is reached at the current price. A "below" step needs the last finished week to close at or under it.
- A reached step carries `since`, the first of the newest weeks in a row that closed past it. The saved weekly prices go back one year.
- A certificate's future price follows the distance between share price and strike from [`risk`](#risk). It ignores spread and financing cost.
- Quantity, cost and trades come from the newest [`scalable-fetch`](#fetch-from-scalable) snapshot. Prices come from `sc`. The share of securities uses the snapshot's values.
- Prices stay in `~/Library/Caches/Sjel/finance` for `CACHE_MINUTES`. If `sc` fails, the last prices show with a gap line.

## Rules check

```sh
./finance/finance rules-check
./finance/finance rules-check --json
```

[`rules-check`](rules_check.py) compares the present figures with each rule that you wrote. It recommends nothing and never writes. What needs a look comes first.

| Rule | Set in | Needs a look |
|---|---|---|
| A class near its target | `[targets]` in `policy.toml` and `band_pp` in `guide.toml` | The difference is larger than `band_pp` |
| Price step | `[[positions.steps]]` in `guide.toml` | The [guide](#guide) reports it as reached |
| Share of one company | `limit_pct` in `guide.toml` | The [exposure](#risk) is above the limit |
| Reserve and money for card bills | `[reserve]` and `[keep]` in `guide.toml` | The account holds less |
| Review date | `review_by` in `policy.toml` | The date has passed. **Soon** starts `NEAR_REVIEW_DAYS` days before |
| Exemption order of one bank | `[[tax]]` in `accounts.toml` | It is used up. **Soon** starts at `NEAR_ORDER_PCT` percent |
| All exemption orders | `allowance_eur` in `accounts.toml` | They exceed the allowance |

- A value exactly at the limit still holds. A price step is reached at its exact price. Company shares compare at one decimal. Class differences compare before rounding. They show extra digits when rounding would hide which side of the limit they are on.
- **Cannot say:** old, missing or incomplete data never counts as within a rule. The row keeps its value and names the reason.
  Accounts and exemption orders are old after `STALE_DAYS` days in [overview.py](overview.py), and prices after `STALE_DAYS` in [guide.py](guide.py).
- **Not set:** a rule that you did not write gets no verdict. It is listed once with the place to set it.
- **Since when** is known for a price step, from the weekly prices, and for the review date. No report records it for the other rules.
- [`edit`](#edit) changes the limit, the band, the reserve, the money for bills, the target weights and the values of a price step.

## This month's money

```sh
./finance/finance month-plan
./finance/finance month-plan --json
```

[`month-plan`](month_plan.py) spreads `monthly_contribution` by your target weights, so that the mix comes closer without a sale. The planner of [`allocate`](#investment-scenarios) calculates. It never writes and places no order.

- Without a complete [policy](#investment-scenarios), it lists the missing decisions and names no amount.
- It also names no amount while a depot is missing or old, a security has no class, a class is not in the targets, or `custodians` does not match the depots. The name of a depot is its `institution`, or else its `name`.
- The reserve comes first. It is the `cash_reserve` that you typed in the policy, not the balance of an account.
- `allocate` also asks for a position statement and a budget check. This report has neither and says so. Use `allocate` for a checked result.

## Sale steps

```sh
./finance/finance sale-steps
./finance/finance sale-steps --json
```

[`sale-steps`](sale_steps.py) estimates what a sale of 25, 50 or 100 percent would mean today for each position of your [sale plan](#sale-plan): proceeds, gain, tax and the mix afterwards. It never writes and suggests no sale. `sale-plan` calculates.

- Add `isin` to a position of the sale plan. The value and gain then come from the newest [`networth`](#net-worth) data. A typed price does not count.
- The lots must match the cost of the holding within `COST_TOLERANCE`. Without lots, only a whole sale has an estimate.
- The order, its use and the loss balances come from the `[[tax]]` entry of this year in the accounts file. An unknown loss balance counts as 0.
- `pot`, `exempt_pct` and `church_tax_pct` come from the sale plan.
- Each position counts alone. Other sales this year, fees, spreads and the advance lump sum are not in it.
- When something is missing or old, the position says why and has no figures.

## Flows

```sh
./finance/finance flows --json
```

[`flows`](flows.py) shows where money came from and where it went, for the last 12, 6 and 1 complete months. Both sides have the same total. "Kept" or "From savings" is the difference. Transfers between own accounts and opening balances are left out. A category with more money back than spent counts as a refund. `uncategorized_pct` is the share of the spending without a category.

## Edit

```sh
./finance/finance edit payments --json
./finance/finance edit values --json
./finance/finance edit apply --input changes.json --json
./finance/finance edit history
./finance/finance edit undo <change-id>
```

[`edit`](edit.py) corrects categories, the investment rules and planned steps of the [guide file](#guide), and typed values in the [accounts file](#net-worth). `payments` and `values` list what it can change. `apply` saves all changes of the input file or none:

```json
{"changes": [
  {"op": "category", "id": "example-id", "category": "expenses:food:groceries", "scope": "merchant"},
  {"op": "rules", "reserve_eur": "9000", "band_pp": "5"},
  {"op": "pending_add", "name": "Train tickets", "amount_eur": "120.00"},
  {"op": "pending_remove", "index": 0, "name": "Shoes"},
  {"op": "step", "position": 0, "step": 0, "state": "decided"},
  {"op": "account_value", "id": "loan", "value_eur": "-4500.00", "as_of": "2026-04-30"},
  {"op": "instrument", "isin": "XX0000000009", "class": "equity", "ter_pct": "0.20", "currency": "mixed"},
  {"op": "targets", "targets": {"equity": "70", "bonds": "30"}}
]}
```

- Scope `one` changes one payment. Scope `merchant` also changes the merchant's other uncategorized payments with the same sign, and appends a rule to `rules.toml` in the ledger directory. [`inbox`](#drop-files) reads that file. Pass it as `--rules` to `ledger-import`.
- A merchant is the first two words of the [merchant key](#suggest-categories), or three when payments with the same two words have several categories.
- A merchant rule is refused when it matches a payment with another category, or when an earlier rule sorts the payment elsewhere. The first matching rule wins. When an earlier rule already gives the category, no rule is added.
- `same_merchant` in `payments` counts the rows that scope `merchant` would change. `merchant` is null when no safe rule exists.
- Money is text such as `"12.34"`. Indices start at 0, as `values` prints them. Each change sees the result of the changes before it.
- A `step` can also carry `name` and `when` from `values`. Then a list that changed in between is refused. Without them, only an index outside the list is refused.
- `instrument` changes only the fields that it names: `class`, `ter_pct`, `currency`, `sector` and `region`. `targets` replaces all target weights, in percent. They must total 100. It creates `policy.toml` when there is none.
- TOML edits keep comments and order. A layout that cannot be edited safely, such as an inline table, is refused.
- `undo` takes back only the newest change, and only while its files are unchanged since. Copies stay in `~/Library/Application Support/Sjel/ledger-backups`. `SJEL_FINANCE_BACKUPS` sets another folder.

## Proposals

An agent can prepare a change. The owner decides on it, in the [Mac app](../mac/Sjel/README.md#finance) or in a terminal.

```sh
./finance/finance proposals versions --json
./finance/finance propose --input proposal.json
./finance/finance proposals list
./finance/finance proposals accept <proposal-id>
./finance/finance proposals reject <proposal-id>
```

```json
{
  "by": "Example agent",
  "reason": "The fact sheet names this fund as an equity fund.",
  "read": {"accounts.toml": "0123456789abcdef"},
  "changes": [{"op": "instrument", "isin": "XX0000000009", "class": "equity"}]
}
```

**Rules for an agent:**

1. Run `proposals versions` before you read a file. Put the version of each file that you read into `read`.
2. Write the change with `propose`. Do not run `edit apply`.
3. Never run `proposals accept` or `proposals reject`. Only the owner decides.
4. Never trade and never move money. No operation can do that.

Rule 3 is an instruction, not a lock. A program that runs as the owner can run each command.

- `changes` takes the operations of [`edit apply`](#edit). `propose` refuses a change that does not work, and it changes no finance file.
- `accept` refuses when a file in `read`, or a file that the change writes, is different from its version. The list then shows the proposal as `outdated`.
- `accept` shows the change and asks. Without a terminal it needs `--seen` with the value from `proposals list --json`, so it saves only the content that was shown.
- Put all changes to one file into one proposal. Accepting it makes the other proposals for that file outdated.
- `edit undo` takes back an accepted or rejected proposal. The proposal then waits again.
- Proposals are in `proposals` beside the ledger. They hold private data.

## Long-term scenarios

```sh
./finance/finance project goals.toml --json
```

Choose the goal and horizon first. Compare a baseline with a loss you want to test. These assumptions illustrate the format. They do not predict returns or estimate probabilities.

```toml
initial_eur = 10000
goal_today_eur = 20000
years = 3
inflation_pct = 2

[scenarios.baseline]
annual_return_pct = 4
monthly_eur = 250

[scenarios.interruption]
annual_return_pct = [-25, 4, 4]
monthly_eur = [0, 150, 250]
```

Use one value throughout or one per year. Enter nominal returns after costs and nominal monthly payments. Each year uses a constant monthly growth rate with deposits at month end. The report discounts balances by inflation. A positive gap means a shortfall in today’s euros. The model excludes withdrawals and does not calculate taxes.

## Other tools

### `csv-review`

Preview bank CSV entries against a separate `hledger` journal. The reader detects comma, semicolon or tab separators and accepts German and English numbers. Supply a local TOML or JSON file for classification rules. This legacy preview flags possible duplicates but does not reconcile the yearly ledger.

```sh
# Read-only preview
./finance/finance csv-review bank-export.csv \
  --rules rules.toml \
  --journal main.journal

# Write non-duplicate proposals to a separate staging journal (never touches main.journal)
./finance/finance csv-review bank-export.csv \
  --rules rules.toml \
  --journal main.journal \
  --output staged-2026-11.journal

# Custom column mapping and JSON output
./finance/finance csv-review custom.csv \
  --date-col "Booked" --payee-col "Vendor" --amount-col "Total" --json
```

Example `rules.toml`:

```toml
default_account = "Assets:Bank:Checking"
default_expense = "Expenses:Uncategorized"
default_income = "Income:Uncategorized"
currency = "EUR"

[columns]
# Optional explicit CSV header overrides
# date = "Buchungstag"
# payee = "Begünstigter"
# description = "Verwendungszweck"
# amount = "Betrag"

[[rules]]
name = "groceries"
match = "REWE|EDEKA|ALDI|LIDL"
account = "Expenses:Food:Groceries"
tags = ["groceries"]

[[rules]]
name = "salary"
match = "ACME GMBH"
sign = "credit"
account = "Income:Salary"
payee = "ACME GmbH"
```

### `subscriptions`

Compare recurring charges in a Markdown table or `hledger` journal. The report shows monthly and annual costs by category. It flags a price increase when the latest charge exceeds the previous charge for the same merchant.

```sh
# From a Markdown table
./finance/finance subscriptions subscriptions.md

# From an hledger journal (filtered to an account prefix)
./finance/finance subscriptions main.journal --account-prefix Expenses:Subscriptions

# JSON output with a 5% minimum hike threshold
./finance/finance subscriptions main.journal --hike-threshold 5 --json
```

Example Markdown table (`subscriptions.md`):

```markdown
| Name | Category | Amount | Cadence | Previous | Status |
| --- | --- | --- | --- | --- | --- |
| Fastmail | Email | 50.00 EUR | annual | 50.00 EUR | active |
| Cloud Drive | Storage | 11.99 EUR | monthly | 9.99 EUR | active |
| Old App | Tools | 5.00 EUR | monthly | - | cancelled |
```

Without a `Previous` column, use dated rows with the same subscription name.

## Tests

```sh
uv run --offline --no-project python -B -m unittest discover -s finance
```

## Code layout

| Module | Owns |
|---|---|
| [finance.py](finance.py) | CLI parser, `main`, and the `recategorize`, `portfolio` and `allocate` commands |
| [importers.py](importers.py) | Bank and broker CSV adapters and source detection |
| [rules.py](rules.py) | Rules files, rule matching, classification, Amex category hints |
| [ledger_import.py](ledger_import.py) | Matching against the ledger, payment routes, continuity, `ledger-import` |
| [summary.py](summary.py) | Cash-flow buckets and `summary` |
| [inbox.py](inbox.py), [amex_pdf.py](amex_pdf.py) | `inbox` and the Amex statement reader |
| [edit.py](edit.py), [changes.py](changes.py) | `edit`, and the copies and undo for every change |
| [proposals.py](proposals.py) | `propose` and `proposals`: changes that wait for the owner |
| [overview.py](overview.py), [categorize.py](categorize.py) | `overview` and `categorize-suggest` |
| [hledger.py](hledger.py) | Legacy `csv-review` and `subscriptions` over hledger journals |
| [accounts_file.py](accounts_file.py) | Location, keys and account checks of `accounts.toml` for each command that reads it |
| [finance_io.py](finance_io.py), [ledger_store.py](ledger_store.py) | Number, date and CSV parsing; yearly ledger files |
| [fints_fetch.py](fints_fetch.py) | Separate uv script for the FinTS fetch |
| [trade_republic_pdf.py](trade_republic_pdf.py) | Trade Republic statement PDF reader |
| [scalable_fetch.py](scalable_fetch.py) | `scalable-fetch`: snapshots through the `sc` CLI |

Other modules own one report each: `policy.py`, `holdings.py`, `planning.py`, `broker_returns.py`, `performance.py`, `projection.py`, `tax_review.py`, `sale_plan.py`, `networth.py`, `worth_history.py`, `targets.py`, `sources.py`, `tax_year.py`, `tax_returns.py`, `risk.py`, `plan.py`, `guide.py`, `rules_check.py`, `month_plan.py`, `sale_steps.py`, `flows.py`, `scalable.py`, `cash_checks.py`, `coverage_report.py`.
