# Sjel web app

Shows open decisions, security updates, projects and tools in the browser, on the phone first.
It also stores items, places, people and trips from the vault, and plans trips.

It runs on one homelab node behind Tailscale. The rules between the app and the node are in
Homelab web (private notes).

## Develop

```sh
cd web
bun install
bun run demo                                                           # the app with invented records. A saved change shows at once
SJEL_DEV_LOGIN=me@example.com SJEL_ADMINS=me@example.com bun run dev   # http://127.0.0.1:5180, data in web/.data
bun run check                                                          # types, and unused code with knip (knip.jsonc)
bun run test                                                           # tests, and a production build on a real socket
python3 -m unittest discover -s test                                   # the Python scripts
bun run build && ./smoke                                               # opens every page in a browser and works in the app
./check-live                                                           # reads the running app with its real records
```

TypeScript stays at version 6 because the type check does not run with version 7 under Bun (1.5.0, 2026-12-23).

| Check | App and records | Finds |
|---|---|---|
| `bun run test` | The build, invented | Wrong answers of the server |
| [smoke](smoke) | The build, invented | Broken pages, and broken work on a phone: plan a trip, pack, use the map, plan a room |
| [check-live](check-live) | The running app, real, read only | A broken release, missing files, records that do not fit together. With `--map`, pins that Safari does not draw. |

`test/phone` holds invented answers, and cases for the search, the map and the tools that the web app and [SjelKit](../sjel-kit/README.md#homelab)
must answer the same. After a wanted change, `SJEL_WRITE_EXAMPLES=1 bun test src` writes them again. Then run the SjelKit tests.

A new thing that a person can do gets a flow in [flows-browser.js](test/flows-browser.js). The flows run in Chromium and in WebKit, the engine of
Safari, with a stand-in for Google. When WebKit is missing, run `playwright-cli install-browser webkit`.

For a quick check after a page edit, run `bun run build` once or use the build made by `bun run test`.
Run `./smoke --page /life` for one route and its children, or `./smoke --flow "graph to map"` for matching flows in both engines.
Combine both options to run them in turn. An empty match fails. These checks use invented data and never mark a gate as passed.
The full run keeps at most three layout contexts and two flow contexts per engine active. Each web release builds once in the server tests.

[smoke](smoke) opens each page of the build at the widths and colours in `VIEWS`, with invented records in a temporary folder.
A page fails with sideways overflow, an uncaught error, a console error, a request to another origin, a wrong status or not exactly
one main heading. It finds the pages from the route files. A route with a parameter needs an address in `EXAMPLES`.

- **Where it runs:** in `web/release` before the upload, and in `shell/verify-all`. Without `playwright-cli` a release stops, and
  `verify-all` skips the check.
- **No known messages:** a console error always fails. SvelteKit's announcer would cause one, so [vite.config.ts](vite.config.ts) removes its
  inline style and [app.css](src/app.css) hides it. When an update of SvelteKit changes that element, the build fails and says so.
- **Offline:** after the other flows, both engines allow the service worker. They check a packing edit and the goals offline,
  return to the live trip and verify that a denied login clears the saved copy. This does not test iPhone storage eviction.

To see the production build in a browser, build it and start the local stand-in for Tailscale Serve:

```sh
bun run build
bun test/serve.ts /tmp/sjel-web-data     # http://127.0.0.1:5181
./push-snapshots http://127.0.0.1:5181   # copies this Mac's private data into that folder; delete it afterwards
```

To try the pages with content, fill a new folder with invented records first. In that folder the app owns the trips:

```sh
bun test/demo.ts /tmp/sjel-web-demo
bun test/serve.ts /tmp/sjel-web-demo
```

## The look

[app.css](src/app.css) owns colour, type, depth and the shared parts. [Design](../docs/Design.md) says how it should feel. A page adds only its own layout.

- **Sky:** `.sky` in the layout is the background. [sky.ts](src/lib/ui/sky.ts) picks one of four by the time in Berlin.
- **Cards** (`.panel`, `.rows`, `.figures`) let the sky through without a blur. Use `.figures` for the numbers of a page.
- **Glass** (`--glass`, `--glass-strong`) blurs, so only what floats has it. `--surface` is solid, for a field or a choice.
- **Contrast:** [look.test.ts](src/lib/ui/look.test.ts) checks each text colour on each sky and card, the bar above black and white, and a `.pane` on a picture. Add a new text or sky colour there.
- **Reduce Transparency and Increase Contrast** remove the sky and make every surface solid.
- **Text size:** every size is in `rem`, and the pages follow the text size of the iPhone up to `LARGEST_TEXT` ([theme.ts](src/lib/ui/theme.ts)). Large text needs room, so let a row
  wrap or use a container query in `rem`. `smoke` opens each page with the largest text.

## Finance and Mac

`/finance`, `/finance/investments`, `/finance/taxes` and `/mac` read snapshots. Imports, corrections and financial actions stay on the Mac.
Without a snapshot, each page says how to send one.
Investments goes from now to next: **Portfolio** and **Your rules**, **What I depend on** with **Holdings**, **Ideas** with **Try a mix**, then **This month's money**.
**What I depend on** adds up sectors, regions and currencies from the [facts about each security](../finance/README.md#targets), and says how much has no such fact.
Each row opens the holdings behind it. A holding links to the theme and to the ideas that measure it, and an idea to the holdings. [`holders.ts`](src/routes/finance/investments/holders.ts) has these rules.
**Records** (`/finance/investments/records`) shows where the figures come from: statements, funding, performance and all securities accounts.
Every other part is a closed row under **Look closer** with its answer beside the name. One row is open at a time. A link to a part opens it.
Lay out a form there in columns, not in grids inside grids. WebKit needed seconds for six levels, and Chromium did not show it.

**Ideas** keeps what you consider, what speaks for and against it, and what would prove it wrong. An idea can name a theme. Then it shows how that theme fell, and how much of it you hold.
The ideas live in the app, in `finance_idea_versions` ([ideas.ts](src/lib/server/finance/ideas.ts)). Each save adds a version, so **Undo** can put the last one back.
`GET /api/finance/ideas` lists them. `PUT` saves one with its last revision, and `POST` takes the last change back. A stale revision returns 409.
**Try a mix** shows the [themes report](../finance/README.md#themes): past falls of world shares, of the theme, and of both together.
The slider mixes the monthly changes in the browser ([mix.ts](src/routes/finance/investments/mix.ts)). A year zooms the chart to that fall, and a second theme can stand beside the first.
The address keeps theme and share. Your own holdings are not in it.

**All securities accounts** keeps one line for each day on which a broker valued the securities, in the table `securities_days`. The server adds it when a snapshot arrives.
A day without a new broker value adds nothing. The line breaks when a depot joins or leaves, because totals of different depots do not compare.
An unfinished plan shows one next step in **This month's money**, what waits for it, and all steps in a list ([path.ts](src/routes/finance/investments/path.ts)).
Four questions write a draft of `policy.toml`. Each answer saves it on the server, so another device goes on with it. **Later** closes a question and keeps the answers.
Without a connection the draft stays in the browser tab and goes out with the next answer. When two devices changed it, the page asks which one to keep.
The draft names goals and amounts. Only `/api/finance/draft` gives it out: it is no record, and no page, search or graph holds it ([draft.ts](src/lib/server/finance/draft.ts)).
**Discard** deletes it, and so does the first finance snapshot with a decided plan. A backup of the database keeps it until that backup goes.
Save the file on the Mac, because [`policy-check`](../finance/README.md) owns the rules. **Your plan** then shows the policy, and **If prices fall** marks each modelled fall over the accepted loss.
The holdings filter shows companies over the guide limit or with a reached price step. The bars keep the scale of the whole portfolio.

**Funding and performance** uses the Mac’s [broker report](../finance/README.md#broker-funding-and-investment-gain).
Choose two Scalable valuations for investment gain after net funding. With one valuation, the page labels the first-booking estimate.
Expand a source, year and month to see the recorded activity. Ledger activity alone supplies no gain figure.
**Portfolio** opens with the broker’s full history of securities and cash. **Change, with deposits** is the difference between the first and last reading shown.
On dates without a broker value, the chart uses a saved snapshot, then a [reconstructed value](../finance/README.md#daily-snapshots-and-historical-prices).
Choose a range or a year, and touch the chart to inspect a date. Under **About these readings**, **Compare estimates** shows same-day differences and possible explanations.
Expand **Verified share adjustments** to inspect the original and corrected estimates. Differences use the corrected value.
Open **Records** for the [funding review](../finance/README.md#funding-review) and the last completed mailbox check.
Choose a year to filter changes. Select a change to see that day on the chart of Investments.
Amounts matched to taxes and refunds stay collapsed. Estimates and unexplained changes appear separately.
The [Mac collector](../finance/README.md#scalable-statements) keeps the PDFs private.
The next broker reading provides timing context only. Estimates never enter plan comparisons.
**All securities accounts** excludes cash.
The scheduled `--refresh` run without an explicit URL collects a daily balance when `~/.config/sjel/finance-daily` exists.
Local collection can succeed even when the server is unreachable. The separate `finance-on-web` setting controls automatic uploads.

**Plan for your goals** in Investments (`#funding`) compares scenarios. It uses [Life goals](#goals-and-the-board) and optional policy goals. Select each expense once.
The [server](src/lib/server/finance/planning.ts) checks the broker dates and missing accounts.
If the total is unusable, enter a starting amount. Only a complete, matching risk report supplies stress tests.
The [calculation](src/lib/life/scenario.ts) applies a constant assumed annual return as equal monthly factors.
Contributions start next month. Life costs come out at year-end and policy costs before their due month.
A cost due this month comes out now. Later contributions cannot erase earlier gaps.
The comparison excludes taxes, fees and inflation. Leaving the page discards unsaved edits.

**Save a copy** keeps the assumptions, goal amounts and dates, starting value and monthly projections in the app database.
Reusing a name adds a dated version. Choose A and B in **Scenario history**.
Touch the chart across their shared calendar months to compare projected balances. The list shows input changes from B to A.
**Portfolio vs plan** shows the last broker reading of each month after the save date beside the projected month-end balance.
The date matters. An early reading can precede a contribution or a withdrawal. The difference measures balances, not returns.
Choose **Use Scalable securities and broker cash** to track that balance separately. The growth assumption includes cash.
The server matches the latest securities value and date to the account before enabling this option.
The monthly comparison separates actual funding and gain from planned net contributions and growth.
Unpaid costs do not count as planned withdrawals. The comparison starts on the saved broker date.
A securities-only plan covering that same account also shows the change in cash needed to explain the difference.
Both endpoints must match their recorded values and the broker history must be continuous.
Only complete, dated readings with the same securities accounts qualify. A manual plan needs an explicit choice of current accounts.
Older readings without coverage evidence stay in **All securities accounts**. Another upload for the same day replaces its coverage evidence.
**Use assumptions** starts a draft with current goals and a fresh portfolio when available.
Review skipped goals and any change of accounts before saving. Archiving hides a version until you restore it.

- `GET /api/finance/scenarios` exports every version, including archived ones. Only `balances[]` uses cents. Other money fields use euros.
- `POST` takes a request UUID, name, note, planning revision and [choices](src/lib/life/scenario.ts).
  The server recalculates before saving. Repeat the same request ID and inputs to retry safely.
- `PATCH` takes the version ID, its current revision and `archived`. Both writes require JSON and `X-Sjel: 1`.
  A stale revision returns 409. Reload and review the changes.

**Your rules**, **This month's money** and **What a sale would mean** show the Mac's [rules check](../finance/README.md#rules-check),
[month plan](../finance/README.md#this-months-money) and [sale steps](../finance/README.md#sale-steps). The Mac calculates and writes the sentences.
The page recommends nothing and has no button for an order. A copy older than a day calls no rule fine and shows no amount ([own-plan.ts](src/lib/server/finance/own-plan.ts)).
Change a rule on the Mac. The page shows it after the next upload. `SJEL_DEMO_PLAN=1 bun run demo` shows the page with a complete policy.

**Income and spending** shows what each of the last 12 months cost, with the monthly average as a line. A running month is not in it.
A month without rows in the ledger has no bar. **Months in detail** lists income and spending of each.

**Portfolio mix** uses the [Mac targets report](../finance/README.md#targets).
This part of the snapshot carries only weights by class, sector, region and currency, differences, coverage and cost totals.
Missing classifications hide the overall difference. Partial cost coverage hides the full cost rate.

| Option of `web/push-snapshots` | Sends |
|---|---|
| `--finance` | Read-only [Finance](../finance/README.md) reports for net worth, accounts, holdings, price steps, policy, allocation, own rules, past falls of investment themes, monthly amounts, sale estimates, broker funding and gains, taxes, tax returns and spending |
| `--mac` | Open ports, services, outdated Homebrew packages, and the names and sizes of the storage report. No command, path or process ID |

**Finance on each change:** `touch ~/.config/sjel/finance-on-web`. The hourly job then compares the figures with the last ones sent, and sends them only when
they differ. The figures hold the date, so a quiet day still sends them once. When a command fails, the older figures stay. Delete the file to stop.
This copies account names and amounts to the disk of the node, so turn it on only when you accept that. The job does not use `--mac`.

## Home

Home combines the current trip and decisions with the state of the node and optional project tasks.

`web/push-snapshots --tasks-from "<vault>"` adds a read-only task snapshot to the usual upload. It requires Bun.
The hourly `local.sjel.web-snapshots` job includes this option. The task path reveals project and task names.
Only enable this for the private homelab. The vault stays authoritative for these tasks. Each link opens the original note. A vault without a `Projects` folder sends an empty list.
They join the [tasks of the app](#tasks) in one list.
The [reader](tasks.ts) sends only paths, priorities, due dates and doing flags for open project tasks.
Home ranks overdue tasks first, then priority, date and work in progress. It marks data older than 24 hours.
**Quick change** (the three dots) gives a task of the app another day, priority or state, with undo. A task of the vault only has its link.
No calendar, reminder or body of a task is sent in the snapshot.

Home shows today on a scale of hours, with a line for the calendar and one for the running trip, and then the next day with events.
On a phone the scale is a small picture above the list. Open **Calendar** for a day or a Monday-to-Sunday week.
A wide screen shows the week as a grid of hours, a narrow one as a list. The last events stay visible while newer ones load.
[**Timeline**](#timeline) shows the calendar together with trips, tasks and the homelab.
The dates above the calendar open the date picker. With the keyboard, Tab from there shows a field for the date, and Return goes to it.
Home, Day and Week use Berlin time. They include every readable Google calendar, even unchecked or hidden ones.
Use **Calendars** to hide sources in this browser. **Show all** restores the default. Only opaque exclusion keys persist.
Copies of one invitation share a row when their Google iCalUID and interval match. The link opens the first visible copy.
A failed calendar is marked unavailable, not empty. Edit in Google Calendar. Visible views read again every minute.
The web app reads the node’s Google Calendar service (`docs/operations.md` in the homelab repository)
through `SJEL_CALENDAR_SOCKET`. Google authorization belongs to that service. Calendar data never goes in SQLite or the offline copy.
`GET /api/calendar?start=YYYY-MM-DD&days=7` also accepts one day. Schema 1 distinguishes `ok`, `disconnected` and `unavailable`.
Check `calendars[].available` before treating an empty day as free. A null list means primary-only access.
Reconnect the existing reader (same file, “Connect the calendar”) to enable all calendars.
Run `SJEL_DEMO_CALENDAR=1 bun test/serve.ts <demo folder>` for invented events in the current and other weeks.

The read-only `SJEL_STATUS_DIR` holds the node status and backup markers. Home hides its states and figures after five minutes.
**Machines** shows the temperature, load and memory of the node when its `status.json` has `node`, `cpu` and `memory`. No other machine has a source.
Below them, one mark for each of the last 30 days shows whether the web app and the vault had a backup.
The times come from `web/pull-backup --status --json` and [`vault-backup/snapshots.py`](../vault-backup/snapshots.py), which only `web/push-snapshots --refresh` reads.
A day after the last look at the backups is unknown, not missed ([backups.ts](src/lib/server/overview/backups.ts)).
Missing backup evidence is unknown. The age warnings match the node’s USB and Mac copy thresholds.
The status of the reader process does not prove that the owner has signed in.

The headline is the date, and one sentence says how much of the day is left. What happens now or next leads the page.
It is large while it runs or when it starts within the hours of `NEAR` in [moment.ts](src/routes/moment.ts), and one line otherwise. Then come the list of what needs the owner, the calendar, tasks, the trip and the machines.
Each area keeps its place, and its content follows the day. Without a running trip it names the next one.
The code is in [src/routes](src/routes/+page.svelte).

- **Trip:** the next item, the stay of the coming night, the items of today whose times do not fit, and the packing progress.
- **List:** the security decisions, in the order of [needs.ts](src/routes/needs.ts).
- **Nightly checks** come with `push-snapshots --refresh`. The `nightly` snapshot contains only the time of the last full run and the names of failed suites.
  A failure links to Machines. A report older than 36 hours is marked out of date. A partial run never clears a failure.
- **Picture:** the [picture of the trip](#trips) stands behind the next stop. When something else comes first, it leads the trip instead.
- **Goal:** below the tasks stands the next step of the first goal in focus, unless the list above shows that task already. A goal without a step of its own shows the one of its most important project.
- **Machines** have a panel only while a check, a service or a backup is failed, old or unknown. Otherwise one line at the end opens them.
- **Old data:** one line at the end of the page names the old sources and opens the list of all sources.
- **Navigation:** [areas.ts](src/lib/search/areas.ts) lists every area with its group. The bar of the phone has room for four areas and **More**,
  which opens the others and the light or dark setting.
- **Unknown:** a missing or unreadable scan or trip is named below the heading. Then Home never says that nothing needs the owner.

### Timeline

`/calendar/timeline` is a view of the calendar: one lane each for events, trips, tasks with a due date and homelab jobs, over 3 days to a quarter.
`date` is the first day and `days` is 3, 14, 42 or 91. An address without a date opens at today.

- **Move:** scroll, or use the buttons above. With the focus on the timeline, the arrow keys move by a day, or by a week in the quarter, Page Up and Page Down by a screen,
  Home goes to today, and plus and minus zoom. In a lane, the arrow keys go from item to item, and Return opens one.
- **Places:** [timeline.ts](src/lib/calendar/timeline.ts) puts each item on the clock of Berlin, with equally wide days also when summer time changes. From two weeks on, an item fills its days.
  Items never cover each other. A lane with more than `ROOMY` tracks cuts the names, and the card of an item has the whole one.
- **Trips:** a dashed bar is an idea. The days of a decided trip are tinted over all lanes. Up to two weeks also show the journeys of a trip that is not over. Cancelled trips and samples are left out.
- **Tasks:** open ones with a due date, from the app and the vault. A task overdue from before the first day is counted beside the lane.
- **Homelab:** the runs and missed days of the backups, the last Mac copy and the last full nightly checks. All of them are past, because no source holds the time of a planned run.
  The states of the services have no times either, so they are not here.
- **Unknown:** hatched days have no answer from their source, and the note beside the lane says why. They are never shown as free.
- **Calendar:** the page asks `/api/calendar` for each week in sight, two at a time, and again after five minutes ([horizon.svelte.ts](src/routes/calendar/timeline/horizon.svelte.ts)).
- **Narrow screen:** a list by day. It joins the days without an entry and shows only jobs that failed or were missed.

### Hours

`/calendar/hours` holds when the owner works and when they have time. Everything that looks for free time uses it: the weekly review here, and
**Find Free Time** and the Week Review in the apps.

- **Usual week and one date:** a weekday has its usual hours. A date can have its own, such as a day off, and **Back to usual** removes them.
- **Edit:** draw Work, Free or Clear on a day in steps of 30 minutes, or open the day for exact times. A day can be copied to the others. Each change has one undo.
- **Without a record** a day has no work and is free as `USUAL` in [hours.ts](src/lib/hours.ts) says. That file has the one rule for all views.
- **Work wins:** free time never lies in work hours. Work hours do not block the calendar, and the week view shows them behind the events.
- **Records:** kind `hours`, one for each weekday or date.

`GET /api/calendar/hours` gives the hours of the next 28 days in minutes after midnight, so the apps need no rule of their own.
`PUT` with `days` changes several at once. Each one has `weekday` or `date`, the `revision` that the page saw, and `parts`, or null for the usual ones.

### Today on the iPhone

`GET /api/today` answers in one request what the [native Today](../ios/Sjel/README.md#today) keeps on the device: today's events, project tasks,
open decisions, the node and its services. It is read-only, holds only what Home shows and uses the same functions.
The [example](src/routes/api/today/today-v1.json) has every field. `schema` is 1, and times are Unix milliseconds.

- **State of a source:** `ok`, `old` or `missing`, with `at`, the time when it was measured. `items: null` means unknown. An empty list means none.
- **`partial`:** a calendar did not answer, or the scan has gaps. Then a short list is not proof that nothing else is open.
- **`count`:** the number of all tasks or decisions. `items` holds only the first ones.
- **`answers`** and **`evidence`:** only on a decision that can be [answered](#answers-to-decisions). An answered one is left out.
- The optional `nightly` source lists failed checks from the last full run. A fresh empty list means the checks passed.
- **Left out:** trips, which have [their own copy](#offline-copy), addresses of events and the commands of decisions.
- **Slow calendar:** after `CALENDAR_WAIT` the answer goes out without it.
- **For installed apps from before the job queue was removed:** `jobs` is always empty and `hot` is always false, and `GET /api/queue` answers with an empty queue.
  Without them these apps report a lost connection or a newer format. Remove all three when no such app is installed.

### Answers to decisions

The iPhone and the web app (`/security`) send the owner's answer to a decision. The app only keeps it. The Mac [applies it](../security/README.md#answers) with the hourly
`web/push-snapshots`, so it takes up to an hour while the Mac is awake.

| Request | Effect |
|---|---|
| `POST /api/decisions/answers` with `{ id, evidence, answer }` | Keeps an answer that the last scan offers for this evidence. Otherwise 409. `answer: null` takes it back, or gives 409 when the Mac has settled it. |
| `GET /api/decisions/answers` | The answers that wait for the Mac |
| `POST /api/decisions/answers/settle` with `{ settled: [{ id, evidence, problem? }] }` | Deletes each answer. One with a `problem` stays, and its decision shows again with that text. |

The Mac settles after it has sent the new `decisions`, so an applied item does not come back in between. An answer taken back in the
seconds between these two steps is applied all the same.

## Search and commands

Cmd-K on the Mac, Ctrl-K elsewhere or the search button opens [Search.svelte](src/lib/search/Search.svelte). It finds pages, trips, goals, tasks, items,
places and projects, and offers actions that open or create something. `GET /api/search` gives the names once per opening.
The matching runs in the browser, so no typed text leaves it. `schema` and `saved_at` are for the native apps, which keep the answer.

- **Walk inside the latest scan** opens the newest [room](#rooms) with a trained Gaussian splat, even if a newer scan has only a plan.
  Search for “splat”, “3D rooms” or the flat name. Without a trained scan, the action is absent.
- **Investment ideas:** by name and by their words. Holdings stay out, because the apps keep a copy of the search.
- **Tasks:** the open ones and the ideas. Finished tasks stay out, because a task that repeats leaves one behind each time. A task of the vault opens in Obsidian.
- **Goals:** all but the dropped ones.
- **Nothing found:** the search then offers a new task with the typed words.
- **People** are not in the index. The name of a task can still name a person.
- **Creating** opens the form of the area. Nothing is stored before **Save**. The action is missing while the vault owns the records.
  **New wish** opens the form of the wishlist.

## Page memory

[pages.ts](src/lib/memory/pages.ts) keeps the last answers of the page loads in the memory of the open page. A visited page shows its last content at once and then reads it again.

- **Never on disk:** a reload or a closed tab empties it. Only the [offline copies](#offline-copy), the public [map tiles](#the-map) and the trained splat of a room are stored in the browser.
- **Changes:** a write empties it, and an answer that started before the write is not kept. So an old copy never replaces a newer edit.
- **Denied access** empties it.
- **Filters:** Gear, Wishlist, Packing, Places, People and Projects filter the loaded list in the browser. The address still holds the filter.
  The repositories and packages of Tools and the Map search still ask the server, after a short pause in the typing.

## Lists on a wide screen

Gear, Places, People, Projects, Tools and Rooms use the full width. In Gear, Places, People and Tools, a click opens the row
[beside the list](src/lib/ui/Beside.svelte), and the address holds it as `open`. A second click or **Open the page** opens its page, where it can change.
On a narrow screen the first click opens the page.

## Trips

`/trips` holds the plan, ideas, packing list, costs and notes of each trip. The code is in [src/lib/trips](src/lib/trips),
[src/lib/server/trips](src/lib/server/trips) and the routes below `/trips` and `/api/trips`.

**Overview** on the Plan tab says in one line what is still open, and opens in place with the parts of the trip together. The address holds it as `overview`.
[overview.ts](src/lib/trips/overview.ts) works it out from the plan, so it stores nothing. Each part leads to the place where it changes.

| Part | Shows |
|---|---|
| Still open | Nights without a stay, times that do not fit, journeys and stays without a booking, kinds of the shortlist with nothing in the plan yet, and open questions. Only from today on. |
| Bookings and tickets | Items with a code or the state Confirmed, with their sources and links. [A ticket opens its PDF](#tickets-and-arrivals-from-the-iphone). During the trip only what comes next. |
| Packing | What is not ticked, by the place where Gear says it is stored |
| Places | How many are planned, which ones wait for a day or have no position, and the trip on [the map](#the-map) |
| Costs | One total for each currency |

- A part without data and a part that the owner has hidden stay out. A trip that is over has nothing open and no packing.
- A stay that you add by hand does not decide the stays of the shortlist. Choose one there, or mark the others as Out.
- The offline copy has the same overview without the storage places and without links to other pages.

**Stays:** a saved place to sleep, such as a hotel, guesthouse or hut, goes into a day as a stay of one night. `isStay` in [model.ts](src/lib/trips/model.ts) holds the kinds.
**No stay for this night** leads to the stays on the shortlist, if any wait there. **Choose…** in the comparison opens the form that puts one into the plan.
It starts with that night, or with the first open one, and with the open nights in a row. A price that is noted per night stays out of the total.

**Prepare this trip** shows events linked in Explore, their venues and matching trip days. Confirming a link leaves the itinerary unchanged. It stands in the overview and on the Packing tab.
The packing preview matches outfits by date. Review their pieces and storage locations before adding missing items.
Each item enters once. **Undo last addition** removes that batch only if all its lines still match and remain unticked.
The preview stays out of the offline copy. Sample trips and trips with packing hidden omit outfit suggestions.

- **Owner:** a trip with a vault record is read-only while `record_owners` gives trips to the `vault`. A trip that was
  made in the app has no vault record, so the app owns it from its first revision. An import with the ID of such a trip gets status 409.
- **Move the trips to the app or back:** `POST /api/trips/owner`, see [Move the trips](#move-the-trips).
- **Imported trip:** the plan starts from the vault records, which the app never changes. The Notes tab shows each
  imported field and text.
- **Picture:** **Edit the trip** adds one. `picture` in `update_trip` holds the ID of a stored copy, as on the [board](#goals-and-the-board), and an empty text removes it.
  The browser makes the copies without the position, and the original stays in Photos.
- **Names:** `GET /api/trips` answers `{"trips": [{"id", "title", "editable"}]}`, for a tool that adds to a shortlist.
- **Change:** `POST /api/trips/<id>/changes` takes typed operations and the revision that they were made for. A stale
  revision gets status 409, and nothing is stored. Each change adds a row to `trip_plans`. Undo adds an earlier plan as a new revision.
- **Change ID:** `changes` and `restore` take an optional `change_id`, unique for each trip. A repeated ID stores nothing and answers with the trip as it is now,
  which can be a later revision. The change itself always is revision `base_revision + 1`.
- **Revisions:** `GET /api/trips/<id>/revisions` lists `revision`, `summary`, `saved_at` and `change_id`, the newest first.
- **Booking from a mail:** the operation [`add_booking`](#bookings-from-a-mail) adds a leg or a stay with the mail as its source.
- **Create:** `POST /api/trips` takes an optional `id` (a UUID in lower case) and optional `operations`, and stores one
  revision. An ID that was used before gets status 409, also when that trip is deleted.
- **Delete:** `DELETE /api/trips/<id>` hides a trip that was made in the app. `POST /api/trips/<id>/undelete` brings it back whole.
- **Newer release:** after a rollback, a plan with another `format` stays closed. Home, the list and the offline copy work without it.
- **Packing by place:** the packing list groups by bag, category or the place where Gear says the item is stored. The offline copy knows no places, so it leaves out **By place**.
- **Packing:** Gear links to the running trip’s packing list when visible. `trip_packing` holds item IDs, free texts, counts and ticks. It has no revision, because each change sets one line.
- **Day links:** `?day=<id>` keeps the chosen day through reload and the return from the map. A linked item takes priority.
  Without a matching day, the plan opens today or the first day. Previewing Next does not change the chosen day.
- **Directions:** the link beside Next opens Google Maps from the current location. It uses the departure point before a journey
  and the destination while travelling. The browser sends no request for directions before the link opens.
  The times between stops do not deduct travel. A blank day in an undated idea is not a duration.
- **Costs:** amounts in different currencies are never added. An alternative is not in the total.
- **Places:** a stop refers to a place record. An item can have an address without one.

### Ideas and comparing

A trip needs no dates. The Ideas tab holds possible times, the length in days, a shortlist and open questions. Choosing
a first day puts dates on all days. `/trips/compare` puts up to four trips side by side. On a phone each label
stands above its values.

A shortlist entry is one operation, `add_option`, in `POST /api/trips/<id>/changes`. Its shape is stable, so another
tool can send it. It needs `id`, `kind`, `title` and `currency`. The other fields are optional:

```json
{
  "base_revision": 4,
  "summary": "Added Express",
  "operations": [{
    "type": "add_option",
    "option": {
      "id": "any new text", "kind": "train", "title": "Express", "currency": "EUR",
      "url": "https://example.org/offer", "price_minor": 4500, "price_note": "one way", "noted_on": "2030-01-02",
      "location": "Example City", "destination": "Harbour Town", "time": "08:15", "end_time": "12:55", "minutes": 280,
      "state": "quoted", "status": "idea", "note": ""
    }
  }]
}
```

- `kind` is `flight`, `train`, `stay`, `activity` or `route`. A route also has `stops`, each with `name` and `nights`.
- `price_minor` counts the smallest unit of the currency. With `price_max_minor`, the price is a range. `state` is `unverified`, `estimated` or `quoted`, and `quoted` needs `url`.
- The server never opens a link. An unknown field gets status 422, and a stale `base_revision` gets status 409.
- The [model](src/lib/trips/model.ts) has all fields.

[load-trips](load-trips) creates the trips of a JSON file through the API, each one once. Without `--file` it loads
[three sample trips](samples/trips-2027.json) with facts from public pages, each with its source and date:

```sh
web/load-trips http://127.0.0.1:5173     # without an address, it uses ~/.config/sjel/web-url
```

### Bookings from a mail

The [Mail page of the Mac](../mac/Sjel/README.md#mail) sends one operation in `POST /api/trips/<id>/changes`:

```json
{
  "base_revision": 6,
  "summary": "Add Ferry: Lumen Bay → Salt Coast",
  "operations": [{
    "type": "add_booking",
    "date": "2030-05-02",
    "item": {
      "id": "any new text", "kind": "transport", "title": "Ferry", "location": "Lumen Bay", "destination": "Salt Coast",
      "time": "09:05", "end_time": "10:40", "booking": "SC-7KQ2", "cost_minor": 5800, "currency": "EUR", "state": "confirmed"
    },
    "source": { "id": "any new text", "title": "Mail from Salt Coast Ferry", "url": "https://mail.example/t4", "notes": "" }
  }]
}
```

- `kind` is `transport` or `stay`. `item` needs `id`, `kind` and `currency`, and takes the other fields of an item except `source_ids` and `alternative_to`.
  For a stay, `end_days` counts the nights.
- The item goes to the day with `date`, where its time fits. A trip without that day refuses it.
- `source.url` is the link to the mail. The item gets it as its source, so the state can be `confirmed`.
- **Once:** an item from the same link with the same kind, date and time is the same booking, also in another trip. An unknown time matches each one.
  The way back in the same mail is another booking and shares the source.
- `GET /api/trips/bookings` lists the trips that can take one, with their dates, `timezone`, `currency`, `revision` and `booked`: the link and item of each source in use.
  It leaves out read-only and cancelled trips, examples and trips without dates.

### Tickets and arrivals from the iPhone

[Travel](../ios/Sjel/README.md) sends a ticket that it read, and each arrival. Both have the shape of [ticket-v1.json](test/ticket-v1.json), which the tests of the server and of the app read.

- **`POST /api/trips/tickets`** adds each leg as a confirmed item. The PDF stays in the vault. The trip gets only its path.
  - **Its PDF:** wherever the source shows, it is a `sjel://ticket` link ([ticket.ts](src/lib/trips/ticket.ts)). Sjel opens the file from the vault of that device,
    also offline. A browser on a device without Sjel cannot open it.
  - `trip` is the ID of a trip, `new` or `auto`. A named trip grows to include each departure and arrival date. `auto` takes the trip that already has the journey, then the shortest one covering those dates, then a new one.
  - **Same journey:** the same train or flight number on that day, or the same minute without a number. It gets only the fields that it does not have.
    `other_times` in the answer marks a leg whose times differ. The times of the trip stay. Each distinct PDF path links to the journey once, even when all other fields are complete.
  - **Once:** the ID of the ticket is the ID of the change. The same ticket again changes nothing, also after an undo.
  - **Clock:** the zone of the trip or of the phone, when it fits the time of the ticket. Otherwise a zone with only the distance to UTC, such as `GMT+9`.
- **`POST /api/trips/arrivals`** keeps when a leg arrived, beside the plan, so the revision stays. The item shows "Arrived 12:22, 12 min late".
  **Remove** there hides an arrival (`PATCH`, with an undo). The last arrival of an item shows.

### Own fields, kinds and sections

They are in `custom` of the plan, so they have revisions and undo like the rest. The code is in [custom.ts](src/lib/trips/custom.ts).

- **Field:** belongs to the trip, a built-in kind or an own kind. Flight, train and transport share theirs. The values are in `fields` of the entry.
- **Kind:** has a name, an icon and `like`, a built-in kind. The entry stores both, as `custom_kind` and `kind`. All rules
  read `kind`, so an own kind needs no rule of its own.
- **Section:** a checklist or a text as another tab. **Edit the trip** also moves and hides the tabs.
- **Removing:** a field or a kind that is in use stays in the plan with `removed`, and its values stay visible. A field
  goes away with its last value. The type of a field never changes.
- **Again:** a new field or kind offers the ones of the other trips (`GET /api/trips/parts`). It is a copy, so a later change stays in its trip.
- **Imported trip:** once the app owns it, the other fields of the trip note are own fields. The fields of a day note stay text on the Notes tab.

### Google map

With a key, saved on the page `/settings`, a trip links to `/trips/<id>/map`. It shows a day or the whole trip with its stops in order and
the shortlist as another kind of pin, finds places and adds them, and shows the route of a day. Without a key there is no link, and the
address leads back to the trip. The links to Apple and Google Maps, and to directions for a day, need no key.

| Action | Google product |
|---|---|
| Open the map page, after the device agreed once | Dynamic Maps, one load. Another day or a search is no new load. |
| Type at least three letters in the search | Autocomplete Requests, after a pause in typing, with one session for each search |
| Choose a result, or show a place that the app has no position for | Place Details Essentials, only `location` |
| Press "Show the route" | Compute Routes Essentials: no live traffic, at most ten stops between the ends of a request |

- **Stored:** the plan keeps the ID of the place and the owner's own name for it. The positions stay in the memory of the server for less
  than the 30 days that Google allows (`PointStore` in `src/lib/server/trips/google.ts`), and a restart forgets them. They are never in the
  database, a backup, the offline copy or a log. Routes stay in the open page. Positions of the vault's places come from the vault.
- **No Google texts beside the map:** the [terms for Europe](https://cloud.google.com/terms/maps-platform/eea) do not allow it. The search
  replaces the map while it is open, and the map shows only the owner's names.
- **Policy:** `src/hooks.server.ts` widens the content security policy and the referrer policy only for this page. Links to and from it are full
  page loads, because a page keeps the policy that it was loaded with. The page gets no notes, prices or bookings.
- **Key:** `/settings` lists the steps in the Google Cloud console. The key is in the database, so it is also in the backups. The settings page
  never shows it, but each signed-in device can read it on the map page. Limit it to the address of the app and to the three APIs. A budget only warns. The website restriction needs the referrer, so this page sends
  the address of the app, without the path, to other sites.

Tests use a stand-in for Google and send it nothing.

### Offline copy

The [service worker](src/service-worker/index.ts) stores the app files and two pages, each with its own answer:

| Page | Answer | Content |
|---|---|---|
| `/trips/offline` | `/api/trips/offline` | The running or next trip, with its places and packing list, and without the original vault fields |
| `/life/offline` | `/api/life/offline` | The open goals with why, done when, the open steps and the small picture. No funding target, no board |

It also keeps some pages as the server gave them last, each with its data: the [map](#the-map), the [atlas](#atlas), [Projects](#projects), Gear and its wishlist.
`KEPT` in [copies.ts](src/lib/memory/copies.ts) lists them. Each visit renews the copy, at most once a minute. A page with a copy waits three seconds for the server.
Then the copy shows, with the time of its data, until the server answers. The copy of the map holds home and every trip and place, and no person.

**Read-only client contract of the trip:** [example response](test/offline-trip-v1.json), generated from the [invented import](../records-export/sample.json).
`schema: 1` identifies the envelope. `saved_at` is server time in Unix milliseconds. `trip: null` clears the previous trip.
Otherwise the trip has the shape of [TripView](src/lib/trips/model.ts), with `plan.format: 1`. Accept additional fields.
Reject unknown versions before replacing a usable copy. Show the save time even when offline.
Fetch the whole copy again on reconnect. A packing tick or place edit does not advance the plan revision.
A trip revision is an integer. A record revision is an opaque string. Do not compare the two.

- Without the server, the pages of Life open the goals, the kept pages open their copy, and every other page opens the trip, each with its age. The address of a goal opens that goal.
  The copies are read-only. A change is refused, never queued.
- **Refresh:** Home and Life ask for new goals, Life also after each change there. A step that is ticked on another page waits for the next visit.
- A picture leaves the copy when no open goal and no trip uses it. The cache of the browser can hold it longer.
- A new version of the app replaces the copies. A 403 from the server deletes them.
- The copies are not encrypted by the app. They can hold booking codes and what you wrote about a goal, and stay on a device that never reaches the server again.
  To delete it there, remove the website data in the browser.

## Projects

`/projects` leads with the next step of the most important project. Below it stand the open projects, the ones with a next step first. **Closed** lists the done and dropped ones that are records. The repositories of the snapshots are below them.
**Sort** asks about one active record after the other: its priority, or Waiting, Later, Done or Drop. A group shows its first six projects, and the rest opens in place.
With client work, a row of links leads to the page of each [client](#clients).

**Project notes:** each line of `~/.config/sjel/project-folders` on the Mac is `<name> = <folder>`. [notes.ts](notes.ts) reads the Markdown notes there with
`type: project` or `type: workstream` that are not closed, and `push-snapshots` sends them whole, as the snapshot `notes`. Only enable this for the private homelab.

A project is a [record](#records), a note, or both. [all.ts](src/lib/server/projects/all.ts) puts them together for every page:

| Project | State, priority, next step, goal | Text |
|---|---|---|
| A note with `record: <ID>` in its header | The record. The same fields in the header do not count. | The note |
| A note without `record` | The header of the note | The note |
| A record that no note names | The record | The record |

A note whose record does not exist counts as a note without `record`. **New project** makes a record.

- **Groups:** a folder is a group, and the note with the name of the folder leads it. The best `priority` in a group sets its place. A `status` other than `active` stands under **Later**.
  The state `open` of a record counts as `active`. Records that no note names stand under **Without a note**.
- **Picture:** a project shows the picture of an open [goal](#goals-and-the-board) that it belongs to, or that links to it. A group without one shows its first letter.
- **One project:** `/projects/plan/<ID of the record>` or `/projects/plan/<name>/<path>` has the next step, the text and the open tasks: the notes in the `Tasks` folder beside it, and the [tasks of the app](#tasks) that name the project.
  With a [repository](#repositories-of-a-project), it also has the numbers, the open findings, the tools by area, the templates with what is different, and the repositories.
- **Links:** one to another open project stays in the app, one to another note opens Obsidian. Other addresses than `https` stay text, and no HTML of a note reaches the page.
- **Next step and tasks:** **Make a task** adds a task with the words of the step, under **Next**. The step stays. **Edit** offers the open tasks of the project, and one tap makes one the next step.
- **A record** saves its next step and **Edit** at once, with an undo. A new name goes into the tasks that name the project, unless two projects had the old name.
- **A note without a record** uses the [hourly sync](#next-steps) for the next step.
- **The text of a note** always uses that sync. The note on the Mac stays its source.
  **Edit text** is available outside the vault. Preview the change before submitting it. The Mac preserves the header and checks the text again before replacing it.
  If the note changed, review and copy the submitted text before dismissing it. Only one text edit can wait per project.
- **Two folders:** to move a project to another folder, name both folders in the setting.

### Live activity

Projects shows which agents work, the checks on GitHub, the released version and the last commit. **Now** stands above the next step and has only what runs or failed.
Each project has one line. Its page also has the titles of the sessions, the commit, the changed files and the commits that are not pushed.

[push-activity](push-activity) reads this on the Mac and sends it as the snapshot `activity`. `web/push-activity --print` shows it and sends nothing.
It needs `agent-sessions` and a signed-in `gh`. It only reads, and it does not fetch: a commit that another computer pushed shows after the next `git fetch`.

| Field | Source and rule |
|---|---|
| `repos` | The repositories below `~/Developer` that the `stack` snapshot also reads. One without an agent and without a commit for 30 days is left out. |
| `agents` | `agent-sessions` of the last two hours. A worktree belongs to its main repository. A session whose turn is not known is left out. |
| `commit`, `ahead` | The last commit on the default branch of the remote, and the commits that are on no branch of it |
| `checks` | GitHub's answer for exactly that commit. `at` is the time of the answer. A cancelled or stale check gives `missing`. A skipped one does not count. |
| `release` | The newest GitHub release, or a newer version tag that is on the remote branch |
| `jobs` | The LaunchAgents of this repository. `ok` also means that a job has not run since the login. |
| `nodes` | `nodes.json` beside the status address in `~/.config/sjel/apps.json`. Without an answer, an `on_demand` node is `off` and any other one `unknown`. |
| `problems` | The sources that did not answer. The rest is still sent. |

- **GitHub** is asked again for a new commit, while checks run, and when the answer is older than `ANSWER`. The answers are in `~/.local/state/sjel/web-activity.json`.
  Without GitHub, the last answer stays with its time and commit. For another commit than the last one, the page says **Checks not known**.
- **Sending:** a change goes at once. Without one, the Mac sends after `QUIET_MINUTES`, so the age stays right.
- **Age:** [live.ts](src/lib/projects/live.ts) works out the words in the browser each minute. After `LIVE_FOR` the page no longer says that something runs, and it shows the age.
- **Reading it on the server:** `activityOf` in [activity.ts](src/lib/server/activity/activity.ts) returns the data with its age.

### Repositories of a project

[match.ts](src/lib/server/projects/match.ts) compares the names without case, spaces and signs. [workshop.ts](src/lib/server/projects/workshop.ts) puts together what the snapshots know.

- **Match:** the one repository, or the one folder of repositories below `~/Developer`, with the name of the record or the note. A folder brings every repository in it.
  A record with the whole path as its name, such as `own/app`, always matches that repository.
- **Two repositories with the name:** the one in a folder with the name of a folder around the note wins. A note in the folder of a client never gets a repository of somebody else.
- **Several projects in one repository:** a note in a folder with the name of a repository is a part of it. **Edit → Repository** names one by hand, and wins over every name.
  The page of such a project links to the repository, which has the findings, tools and templates of all.
- **No certain match:** the page shows nothing about repositories. This is also so when two open projects have the name of one repository.
- **The repository:** `/projects/<path>` leads with the next step of its most important project. Then come its projects and their open tasks, the findings, updates, tools and templates.
  It links to its client, and to the project of the folder around it.

### Clients

`/projects/client/<name>` shows the projects of one client with their next steps, all their open tasks, the findings with the worst repository first, the shared tools and the templates.

- **Client:** a repository in the group `Client work` or `Clients` belongs to the first folder of its path, such as `Bakery` for `Bakery/apps/site`. For `clients/bakery` it is `bakery`.
- **Projects:** the ones that match its repositories, and the ones without a repository whose note is in a folder with the name of the client. A repository without a project has its own row.
- **Tasks:** a task of the app has only the name of its project. When a project outside this client has the same name, the task does not show here.

### Move to records

[move-projects](move-projects) makes a [record](#records) from the header of each note. Without `--write` it only reports.
Each value that a record cannot hold needs an answer first. The exit code is then 1. `--list` shows each project, and `--json` prints the planned records.
`--answer "<note>:<field>=<value>"` plans with another value than the note has.

| Command | Effect |
|---|---|
| `web/move-projects` | Reports the plan and each thing that stops it |
| `web/move-projects --only <group or note> --write` | Moves one part |
| `web/move-projects --write` | Moves the rest |
| `web/move-projects --back --write` | Returns the selected records to the notes. `--only` works too |

1. A note with an uncommitted change, a next step that waits for the Mac or a missing answer stops the whole run before the first write.
2. The app stores a checked copy of its database.
3. The command makes the records, reads them back and compares each value. A difference stops it before the first note.
4. Each header gets `record: <ID>` and loses `status`, `priority`, `next`, `due` and `summary`.
5. Commit the notes and run `web/push-snapshots`. Until then the pages show a moved project twice.

A run that stopped can run again. Two runs plan the same IDs. The text of a note and its other fields stay where they are. After the way back, the state `idea` is `later`.

**Returning to notes.** Preview with `web/move-projects --back`. A renamed record, record text or fields outside the five above stop the return. This includes goals, repository paths and links. Keep those projects in the app and select the others with `--only`.

The command saves each revision and its fields in a user-only file under `~/Library/Application Support/Sjel/Project moves`. It deletes the matching revision in the app and checks that the record is gone. Only then does it replace the record ID with the fields in the note. It removes the recovery file after reading the fields back.

After an interruption, check the notes and the app. Commit any local edits first. Repeat the command on the same Mac with the same server and note paths. A record still in the app takes precedence over its recovery file. Keep the files until the return finishes. If both copies are missing, use the app backup.

### Next steps

This is for a project without a record. The app keeps a new step and shows it at once. The hourly `web/push-snapshots` writes it into the note on the Mac, so it takes up to an hour while the Mac is awake.
[notes.ts](notes.ts) changes only the line `next:`, and only while it still says what the owner saw. Otherwise the page says why and keeps the text until **Dismiss**.
In a Git repository the change waits there for a commit.
When the step changed while the owner typed, the page shows the newer one first and asks before it replaces it.

| Request | Effect |
|---|---|
| `POST /api/projects/next` with `{ note, was, next }` | Keeps the step. 409 when the last notes do not say `was`, or when the project has a record. `next: null` takes it back, or gives 409 when the Mac has settled it. |
| `POST /api/projects/text` with `{ note, was, body }` | Keeps the text if the snapshot matches and no other edit is waiting. Send `body: null` and `dismiss` with the edit ID to dismiss a failed edit. |
| `GET /api/projects/next` | The steps and optional `texts` that wait for the Mac. The Mac acknowledges each text in `texts` with its note, edit ID and any problem when it settles the steps. |
| `POST /api/projects/next/settle` with `{ settled: [{ note, next, problem? }] }` | Deletes each step. One with a `problem` stays for the owner. |

### Repositories

The address holds the search and the filter, such as
`/projects?q=app&filter=updates` or `filter=findings`.

`GET /api/projects` gives the native apps the list and each project with its updates, findings and tasks in one answer, so
every project also opens [without a connection](../sjel-kit/README.md#homelab). It is read-only. `schema` is 1, and times are Unix
milliseconds. The [example](test/phone/projects.json) has every field.

- **`sources`:** the state of each snapshot, and `at`, the time when it was measured.
- **`null`** for `updates`, `findings` or `tasks` means unknown. An empty list means none.
- **`security`** has the decisions and updates of the Security page. `other_findings` are outside the projects, such as in a Homebrew package.
  Together with the `findings` of the projects they are every finding in the snapshots.
- **`findings.count`** can be larger than `items`, because the scan names only the packages of a technology.
- **Tasks:** a folder in the vault belongs to the one repository with the same name, without case, spaces and signs. A folder without
  a repository, or with several, is its own project in the group `Vault`.

## Journal

`/journal` holds every note of the journal: an entry for today or an earlier day, the last seven days with an entry, a search through all texts, the months by year, the reflections and the rest.
The notes stay Markdown. `~/.config/sjel/journal-folder` on the Mac names their folder, in a vault or in a repository. Only enable this for the private homelab.

- **To the app:** [journal.ts](journal.ts) reads the folder, and `push-snapshots` sends it whole as the snapshot `journal`. A folder that is missing or empty sends nothing, so the app keeps its last copy.
- **An entry** waits in the app, where **Take back** removes it. The hourly `push-snapshots` adds it under `## Log` of its month as `- 2031-03-02 09:05 text`, with more lines indented. It makes the note of a new month.
  [log.ts](src/lib/journal/log.ts) has this form for both sides. **Log to Journal** in the native apps writes the same one.
- **A lost answer:** when an entry reached the app and its words changed before the next try, the page keeps the words and saves them as a second entry.
- **Edit text** replaces the text below the header, by the rules of a [project text](#projects): one edit at a time, and only while the note says what the owner saw.
- **Only on its own page:** the search of the app, the graph and Home do not read the journal.
- **History** groups `Daily/YYYY-MM-DD` by month and `Weekly/YYYY-Www` by year. Previous and next stay in the same series.
  Months link to the yearly review where it exists. Reflections have their own group. All remaining notes appear under **Other notes**.
- **Links** to journal notes stay in Sjel, including old paths under `Archive/Journal/Daily/` and `Archive/Journal/Weekly/`.
  The snapshot can name a `linkVault` for links to other notes after the journal leaves Obsidian.
  A link to an imported item, person, place or trip opens the record by its source path or a unique filename.

### Move the journal out of Obsidian

Back up and compare every note. Retire the old notes before enabling capture import.
Keep the vault folder available to the native apps. The first line of `~/.config/sjel/journal-folder` names the private folder.
The optional second line names the former `Journal` folder directly inside the vault.
A single line keeps the original behaviour.

The hourly job calls [the native importer](journal-native.ts) before applying web edits.
It appends new monthly log entries and copies mood notes, weekly digests and trip journals.
Photos stay in the vault. Native apps still use their capture files, so leave those in place.
Keep `journal-folder.native.json` beside the settings file. Its hashes and counts distinguish retries from repeated entries.
If a native log changed earlier entries or both copies of a mirror changed, the import stops.
Compare the two notes and the last backup before retrying. Keep the import state.
For diagnosis, `bun web/journal.ts <settings> --sync > /dev/null` imports captures without sending a snapshot.
Omit `--sync` for a read-only check. The unredirected output contains the journal.

| Request | Result |
|---|---|
| `GET /api/journal` | The entries and texts that wait for the Mac |
| `POST /api/journal` with `{ id, day, time, text }` | Keeps an entry. The same ID again changes nothing |
| `DELETE /api/journal` with `{ id }` | Takes it back, or gives 409 when the Mac wrote it |
| `POST /api/journal/text` with `{ note, was, body }` | Like `POST /api/projects/text` |
| `POST /api/journal/settle` with `{ entries, texts }` | The Mac wrote these. A text with a `problem` stays for the owner |

## Studio

`/studio` shows the plan of a side business: its steps with what each one waits for, the 3D experiments with pictures, and the open decisions.
The notes stay Markdown in a private repository. The page only reads.

- **Setting:** `~/.config/sjel/studio-folder` on the Mac. Its first line is the folder with `docs/plan.md` and `docs/3d-experiments.md`.
  Each further line is `Name = other words`, and the Mac replaces that name everywhere before it sends. A client without a line here shows with its name.
- **To the app:** [studio.ts](studio.ts) sends only the sections in `SECTIONS` of [plan.ts](src/lib/studio/plan.ts), as the snapshot `studio`. Other sections and notes stay on the Mac.
  A heading that is missing stops it, and the app keeps its last copy. `bun studio.ts ~/.config/sjel/studio-folder` prints what the page gets.
- **A step** is a numbered line with a box. Write `Waits for:` at its end. `step 2` there becomes a link, and step 2 says what it holds up.
- **Pictures:** a line with only `![caption](path)` in the note of the experiments. The first one leads the page.

## Explore

Open `/explore` from Search. Select a record and switch between Graph, Map and List. Map leads to the map with the same record. **Find a path** follows up to four links.
Open `/explore/map` for [the map](#the-map) or `/explore?view=space` for the graph in 3D. The [grouped technology map](#map) still has versions and findings.

- **Life, Technology or All** sets the scope, also as `?scope=all`. In **All**, a finding leads to its package, the project, its tasks and the goal.
  [bridge.ts](src/lib/server/explore/bridge.ts) joins a project record to its explicit `repository` field (and leaves unlinked project records unjoined). A project that is only a note joins the repositories of its own page. Vault tasks without either still match unambiguous folder names, by the rule of `/api/projects`.
  Technology has only the packages with a finding. The filter **Packages without findings too** loads the others.
- **Technology view:** `/explore?by=area` opens with only the projects, templates, technologies and packages. A tool stands in its area, with its packages beside it.
  `/explore?by=folder` puts each tool into the one folder of projects that uses it, or into **Shared tools**. Kind, Area and Folder in the picture, or **Arrange by** in the list, change it in place.
  Devices and findings wait in the filter. Add `&at=<record>` to open one.
- **Used in:** a technology or package shows every project that uses it, by folder, with its versions. The graph lights up the same projects.
  A solid line is a use from the inventory. A dotted one is only possible, and the row names the tool between. The search stops at two tools between.
  [reach.ts](src/lib/explore/reach.ts) has the rules. `Works with` in a note says nothing about a dependency, so it never counts as certain.
- **Tools:** a project shows its tools by area with verdict and findings, and the projects that share the most tools with it. Client work links to its [client](#clients).
- **[Templates](#templates)** show the projects made from them, and what each one added or lacks.
- The device remembers the last scope and the last view (graph, 3D or list) in the cookie `sjel-explore`, so the server draws the page with them.
- The map opens at the section and with the layers that this device showed last ([`view.ts`](src/lib/explore/map/view.ts)). An address with a record or a choice wins. **Show everything** goes back to all records.
  An address with a record, a scope or a view comes first. The cookie never holds a record.
- **Cross-layer impact and goal thread:** selecting any record offers **What this affects** (`1–5` hops across Technology, Life, Things, Places and Finance, highlighting reachable paths in the graph). `?impact=1` opens Explore with it active. Selecting a goal shows its **Goal thread** (Pins → Projects → Tasks → Calendar dates → Funding target, without amounts).
- **Actions:** the details offer what the [model](#actions) allows for the record in its state now, such as Go, Maybe or Not for an event, a due date
  for a task, a trip for a place and the focus for a goal. A tap shows the change in one line. **Save** writes it, and the notice has **Undo**.
  When the record changed meanwhile, nothing is saved and the preview starts again from the new values. People offer no actions here.
- The earlier map with plain outlines is at `/explore?view=outlines` until the owner has compared both. There, pick a year, trip, film or day. Numbers follow scheduled stops. Saved places and alternatives are separate from visits.
  Country outlines come from the bundled Natural Earth data in world-atlas. The browser sends no coordinates to a tile provider.
- Choose **Add link** to connect records. Overlapping dates, similar titles or footage near a stop can suggest a film. Confirm the match to save it. Remove or undo a link in its details.
  The server appends each change to `explore_changes` and checks the previous revision inside the transaction. The original records stay intact.
- `GET /api/explore` and the export omit people. `?technology=all` gives the technology inventory with every package instead. **Show people** loads a separate view from `/api/records/people/explore`.
  A person stands at `coordinates`, or near the centre of `home_base` when only one city has that name. **Where I can stay** shows
  the people with `can_host`. Only an explicit meeting says that you met there. A shared company, interest or skill connects people through a group.
  POST a link change to the same endpoint as the view that showed both records.
- **Events** show with their [verdict](#events). A filled star is Go, a dashed one Maybe. The layer **Events** leaves out Not.
- Use **Saved for trip** for a place you want to keep. Only a confirmed visit counts as a visit.
  **Named destinations** shows approximate city and country centres from titles. An itinerary mention and a nearby area remain separate.
  The interactive graph stays on the web so both apps can use the same graph layout and path search.
  Use the native iPhone map for travel, offline viewing and reviewing links.

### The map

`/explore/map` shows trips, visits, films, places, events, stays, people and home on one full screen map. `/explore?view=map` leads there.

| Mode | Shows |
|---|---|
| **All** (default) | Every chosen layer, with quick chips and the Layers panel |
| **Trips** | One pin and the route of each trip, with its picture. A trip without a position is only in the row below the map |
| **Timeline** | One year at a time, and the playback |

The device remembers the last mode. The address keeps the mode, the record and the chosen day of a trip, and never a person.
A dashed route goes over a stop without a position.

- **Layers** answer a question, such as Where can I sleep. Each one is an entry in [layers.ts](src/lib/explore/map/layers.ts) with its records, look and count.
  The panel, the drawing and the address read it from there. A record without a position is in the list of its layer.
- **Solid is certain, dashed is open:** a dashed mark is a plan, an event to decide or an approximate area. A dashed line was found or suggested,
  or skips a stop without a position. The details name the reason and the source of each link.
- **People** load only when you switch on their layer, through `/api/records/people/explore`. They go away when you hide or leave the page.
  The address never holds a person, and it stays as it is while people are on the map.
- **Address:** `c=<latitude>,<longitude>,<zoom>`, `layers`, `at=<record>` and `year`. The years filter only what has a date.
- **Keyboard:** the arrow keys move the map, plus and minus zoom, `/` focuses search, `L` toggles Layers, N and P go from record to record, `[` and `]` step through the years in the time scrubber, and Escape clears search, selection, or the open panel.
- [Inspector.svelte](src/lib/explore/map/Inspector.svelte) shows the details here and in Explore, with the [actions](#explore).

**Base map.** [MapLibre GL](https://github.com/maplibre/maplibre-gl-js) draws vector tiles from [PMTiles](https://github.com/protomaps/PMTiles) files. Both have the BSD 3-Clause licence.
The tiles are [Protomaps](https://docs.protomaps.com/basemaps/downloads) builds of OpenStreetMap data under the ODbL, so the page names © OpenStreetMap.
The style is [our own](src/lib/explore/map/basemap.ts). The names use the font of the system and the marks are drawn in the browser, so there are no font or sprite files.
The browser asks only this server, at `/api/maps/<name>` with byte ranges and behind the login.

| File in `SJEL_MAPS_DIR` | Area | Size in December 2026 |
|---|---|---|
| `world.pmtiles` | World, zoom 0 to 6 | 45 MB |
| `europe.pmtiles` | Europe, zoom 0 to 11 | 2.8 GB |

Each file is optional, and the page finds every `.pmtiles` file in the folder. Where a detailed one ends, the next one goes on. Without any, the page draws the
Natural Earth outlines and says so. The files are public and can be downloaded again, so they are outside the data folder and its backup.
On the node, put them in `/var/lib/sjel-web/maps` with the folder at mode 755 and the files at 644. No restart is needed:

```sh
rsync --chmod=D755,F644 world.pmtiles europe.pmtiles <node>:/var/lib/sjel-web/maps/
```

**On the device:** WebKit caches no partial answer, so [parts.ts](src/lib/explore/map/parts.ts) stores each part that the map reads in a cache of its own, up to `MOST_BYTES`.
The version of the file is in the key. A new release keeps the tiles, and a new map file replaces them.

**Without a network** the map opens as the device saw it last, and says from when: [Offline copy](#offline-copy). After each start it reads the whole
world in the first levels and the tiles over your places, coming trips first, up to `KEEP_BYTES` in [tiles.ts](src/lib/explore/map/tiles.ts).
Where a closer tile is missing, the map enlarges the one above it. People and local films need the server.

To see it with the sample records: `SJEL_MAPS_DIR=<folder> bun run demo`.

### Graph

Graph shows every record at once, on a plane with a soft area for each kind. **3D** shows the same records in space.
Closer in, the names of the areas give way to groups and then to records.

- **Move:** drag, scroll or pinch to zoom at the pointer, double click to go closer. **Fit** shows everything again. In 3D a drag turns the picture.
- **Links** are faint until you point at a record, select one or find a path. Point at a link to see its reason, day and source.
- **Draw around records**, or drag with Shift, to list what is inside.
- **Search** dims the rest in place. Enter goes to the next match.
- **Filter** holds the kinds, the sources of the links and **Only linked records**. It applies to Graph, Map and List.
  A broken ring is a finding, a ring with a dot is an urgent one. The rings of the overview are faint and get clear with the zoom.
- **Keyboard:** the arrow keys go to the next record, along a link where there is one. Enter selects it and Escape goes back.
  List has the same records and links for a screen reader.
- [layout.ts](src/lib/explore/space/layout.ts) works out the places in a worker. The same records always get the same places.
- [scene.ts](src/lib/explore/space/scene.ts) draws only while something moves. Without WebGL, the page shows a record with its neighbours and says why.
- `SJEL_DEMO_LARGE=1300 bun run demo` adds that many invented packages and 550 records of life.

### Templates

A template is a starting point that projects are made from. Nothing on the Mac records this, so a list by hand says it: `~/.config/sjel/templates.toml`.
`push-snapshots` sends it as the snapshot `templates`. Without the file there are no templates. This invented example has one that is a project itself, and one that is only a list:

```toml
[[template]]
name = "Site starter"
summary = "A small website with a form"
source = "own/site-starter"
projects = ["clients/bakery", "own/garden-site"]

[[template]]
name = "Data service"
uses = ["Beta", "npm:alpha"]
projects = ["own/weather"]
```

- **`name`** is the only required field.
- **`source`** is the project that holds the template. Its tools in the inventory are the tools of the template.
- **`uses`** names technologies as in their notes, and packages by ID. It adds to the tools of `source`.
- **`projects`** and `source` are `<folder>/<name>` below `~/Developer`. A project that the inventory does not have shows too, without a comparison.
- **Mistake:** the app refuses an unknown field and a name that stands twice, and keeps the last list. A tool that the inventory does not have shows as **Not in the inventory** on the template.
- To remove all templates, empty the file and let it be sent once. Without the file, the app keeps the last list.

### Film index on the Mac

1. Run `./send-films` to preview counts. It reads `films` and `delivery` from `~/.config/film/config.toml`.
   To check other folders, run `./send-films <library> <delivery-folder>`.
2. Run `./send-films --scheduled` to update the configured Sjel server. An unavailable folder or missing project keeps the previous index.
3. For hourly updates, create `~/.config/sjel/film-on-web` with `touch`. The snapshot job checks this file during `--refresh`.
   An explicit server address disables automatic film uploads. Remove the file to stop them.
4. If you intentionally removed a project or location, check the preview first. Use `--send` to replace the index after review.

The index covers dated video projects, scans and matching MP4 deliveries. It uses existing scans first.
ExifTool reads GPS tags from other clips and photos. The Mac caches rounded areas by file identity in `~/.local/state/sjel/film-index.json`.
Unchanged runs skip the upload. A failed upload retries on the next run.

The snapshot includes project IDs, titles, months, status, and distinct areas rounded to a tenth of a degree.
It labels coordinates from the latest numbered edit separately from camera locations. Media, filenames and exact GPS stay local.
Choose a local movie for playback. The Mac matches titles and nearby cities offline with
[GeoNames](https://www.geonames.org/) via geonamescache and CountryInfo. It sends only matching entries.

For a location supported by an event, project notes or a landmark, add a `[[location]]` entry to
`~/.config/sjel/film-locations.toml`. Use the exact dated project folder name and a public locality or area.
Only the default film folders and configured server use this file. For example, an invented project could have this entry.

```toml
[[location]]
project = "2030-07 West"
name = "Glass Bay"
lat = 3.14
lon = 12.99
source = "event"
```

Repeat the entry for each place. The only sources are `event`, `notes` and `landmark`. Keep the evidence itself local.
**Named destinations** shows approximate locations rounded to 0.01°. Two films with the same area name and rounded
coordinates share a pin. No camera position or visit is inferred. Invalid entries stop the update.
To remove or move a pin, preview the change and run `./send-films --send` as in step 4.

## Map

`/map` shows the projects, technologies and packages of `stack` and `stars` and how they connect, together with security
updates and open decisions from `decisions`. It has no table and no data of its own. The server gives the
[nodes and their neighbours](src/lib/server/map/map.ts).

- `/map`, `/tools`, `/tools/repositories`, `/tools/packages` and `/security` share one tab bar ([ToolsHead.svelte](src/lib/ui/ToolsHead.svelte)).
- **Groups:** the projects by folder and the technologies by area. A group opens in its place and shows for each entry what it is for,
  how many projects use it, its findings and its verdict. The most used come first. Packages appear only beside what uses them.
- `?filter=` shows only the groups and entries that match, all open: `urgent`, `findings`, `updates`, `undecided`, `adopt`, `trial`, `assess` or `hold`.
- `?view=drawing` draws the same entries as a map to move and zoom, and one entry with lines to its neighbours.
  [scene.ts](src/routes/map/scene.ts) places them. A filter dims what does not match. The links on the page keep the view.
- **One entry** stands between what it works with and what uses it. Each neighbour opens the same way.
- `GET /api/map` gives the native apps every node and link without a layout. A link names its ends by their place in `nodes`.
  `inferred`, `version`, `verdict` and `proposed` are left out when they are false or empty. Another address, [`/api/tools`](#tools), has the details.
- `/map?at=<id>` opens one node, such as `technology:Svelte`, `project:own/app` or `package:npm:vite`.

From Security or the map, open the packages with findings, urgent first. Select a version to see where it runs.
A package link accepts `&version=`. Following its neighbours keeps a link back to that version until you open another package or the whole map.
**Reported here** requires a match on technology, package, place and version in the scan.
**Used in** only says where the package appears. The package totals always cover all versions.
In Packages, **Multiple versions** finds packages with two or more known versions. Expand the row for the places that use each one.

## Atlas

`/atlas` shows the whole setup in five layers: why, projects, parts, what runs, and the machines. A click lights up what belongs to a thing
in every layer. `?off=` works out what stops without a machine or a service, and `?story=` follows one event through the layers.

- **Content:** YAML files in a private folder. The one line in `~/.config/sjel/atlas-folder` names it. `push-snapshots` sends them as the
  snapshot `atlas`. A later file adds to an earlier one, and its texts win. This repository has only the code and an [invented example](samples/atlas.yaml).
- **Mistake:** the app refuses the upload, names the file and the entry, and keeps the last atlas.
- **Now:** an entry with `live:` also shows how it is now, as a small form and in the panel. Projects, parts and areas show the worst state inside them.
  The page asks again every 15 seconds while it is open. **Show how it is now** turns this off on that device.
  A silent source gives "Not known now", never "Fine". A thing without `live:` shows no state.

| `live:` | Asks |
|---|---|
| `here` | The machine that runs this app: temperature, load, memory, failed units |
| `unit:<service>` | A service in the node report, or on another machine of the homelab |
| `node:<name>` | A machine of the homelab |
| `from:activity` | The Mac: whether it has sent its activity lately |
| `job:<name>` | The last run of a schedule on the Mac |
| `daemon:<name>` | A job on the Mac that always runs |
| `agent:<name>` | Open sessions of a coding agent |
| `repo:<path>` | Agents at work, checks on GitHub and open changes of a repository |
| `snapshot:<name>` | The age of a file from the Mac |
| `backup:<name>` | The age of the last copy on the node: `usb-backup` or `mac-copy` |

[live.ts](src/lib/server/atlas/live.ts) measures them. Several entries make a list, and the worst one shows on the map.

[types.ts](src/lib/atlas/types.ts) has every kind, relation and field.

`/atlas/overview` is the same content in one picture: a few boxes in columns, the state of each one, and the one home of each kind of data.
A click lights up what goes in and out of a box.

- **Boxes:** the key `overview` of an atlas file lists the columns and the kinds of data ([example](samples/atlas.yaml)). The lines follow from the
  relations, so nobody draws them. A dashed line is data that has not moved yet.
- **A kind that still moves** has `from` and `next`. Delete both in the change that finishes the move. Then it counts as home.
- **Runs, but is not on the map** names each schedule, service and repository that the machines report and no `live:` entry asks for. Add an entry,
  or stop the thing.

`/atlas/data` shows the kinds of records, how they connect and the [actions](#actions) of each kind.
**Links** counts the links between each pair of kinds and shows which ones no record has yet. It leaves people out.
**Tables** there is a class diagram of this app's database. The tables, columns, row counts and foreign keys come from the database itself, and
the fields of a record from [fields.ts](src/lib/server/records/fields.ts). `ABOUT` in [data.ts](src/lib/server/atlas/data.ts) adds only the
names, and the links that the database does not enforce. A test fails when a table has no entry there. The page shows no value of a record.

## Single web screens

The iPhone and Mac apps show single pages of this app as screens beside their native ones. The [rule](../AGENTS.md#web-or-swift) says when.
[`SjelWebArea`](../sjel-kit/Sources/SjelKit/SjelWebArea.swift) lists the pages, and [`SjelWebScreen`](../sjel-kit/Sources/SjelKit/SjelWebScreen.swift) draws them.

| Page | iPhone | Mac | Why web |
|---|---|---|---|
| Life | More Screens | Native | Goals with the board and the year in one place. Native has the goals and the look back |
| Board | More Screens | Goals → Board | A free canvas of pictures (Svelte Flow) |
| [Journal Notes](#journal) | More Screens | Screens → Plan | Months, search and editing of Markdown. Native logs one line and has the check-ins |
| Calendar | More Screens | Calendar → Week | Week grid. Native shows only today, and duplicates on the Mac |
| [Hours](#hours) | In Calendar, Week Review | Calendar → Hours | Drawing times on a week is still a trial |
| [Timeline](#timeline) | In Calendar | Calendar → Timeline | Four sources on one scale. The same page is a list on a phone |
| [Reading](#reading) | More Screens → Workshop | Screens → Workshop | Compare the same inventory and follow links into the technology graph. Capture and offline retries stay native. |
| Tasks | More Screens or a synced task → Steps and Connections | Tasks → All Tasks or a synced task → Steps and Connections | Edit steps and connections in one place. The native list keeps quick edits and offline use |
| Trips | Travel | Travel → Planner | Ideas, costs, compare, trains. Native shows the trip on the way |
| [Map](#the-map) | Map tab | Sidebar → Map | Vector tiles from our own server, layers with their sources, and links between records (MapLibre). Without the homelab the copy of the page opens, and the native map when the device has none |
| Explore | Library, Map → Graph | Sidebar → Graph | Graph in 2D and 3D, and path search |
| Places | More Screens → Places | Travel → Places | Create and edit |
| People | Library | Sidebar | No native screen yet |
| Rooms | More Screens | Rooms → 3D | Photoreal view (Spark, three.js) and layouts |
| Wishlist | More Screens | Gear → Wishlist | Decide on one wish after the other |
| Finance, Investments | Library | Finance → Portfolio | Compare goal deadlines and portfolio scenarios interactively. The Mac owns the financial records |
| Projects | Library → Projects | Sidebar | Next step, text and sub-projects. Native lists repositories |
| Technology map | Project Links | Atlas → Technology Map | Groups with counts that open in place |
| Atlas | More Screens | Atlas | Own drawing, rarely used |
| Security, Packages | Button on the native page | Native | The iPhone lacks finding details and all places of a package |
| Mac | More Screens | Native | The iPhone has no other view of ports, packages and storage |

A page that is off by default on the Mac waits in Settings → Screens. More Screens is the last row of the Library on the iPhone.

Not shown in the apps, because native is as good or better: Home, Tools, Repositories, Gear.

**Best of Both or Native Only:** Settings → Screens of each app chooses. This table is **Best of Both**. In **Native Only** the apps open the native screen
for the same job instead, from `SjelWebArea.standIn` ([iPhone](../ios/Sjel/Sources/App/LibraryScreens.swift), [Mac](../mac/Sjel/Sources/App/SjelNavigator.swift)).
A page without one leaves the lists, and the search and links still open it. A new page does not compile without this decision.

- **Without the menu:** the apps add `SjelScreen/` to their user agent. The [layout](src/routes/+layout.svelte) then leaves out the menu, the search
  and the choice of light or dark ([embedded.ts](src/lib/screens/embedded.ts)). A browser and an app from before 2026-12-30 get the menu.
  So release the web app before an app that shows a new page.
- **Kept open:** [`SjelWebPages`](../sjel-kit/Sources/SjelKit/SjelWebPages.swift) keeps the last pages of an area alive after their view went, so they show again without a load.
  The map goes last. All go when the system needs the memory. A page reads its records again each time it shows.
- **Record on the map:** the app sends the event `sjel-map-record` to the open map. When the map does not know the record, the app loads `?at=<record>`.
- **Start:** each page opens where the owner left it, until the app quits. A page of another area, which a link opened, is not remembered.
  A link to a record, such as a trip, always opens that record.
- **After a release** the layout loads the new version when the owner comes back to the window, or with the next page.
  It never reloads a page where text waits to be saved or a dialog is open. A search, a filter or a tick does not stop it ([typed.ts](src/lib/ui/typed.ts)). This works the same in a browser.
- **Links:** pages of this app open in the same view. Another site and a `sjel://` link open outside, and only after a tap.
- **File fields** need a picker from the app. The iPhone shows the photo picker, so a page there can ask only for pictures and videos. The Mac shows the file dialog.
- **Without a network:** the map, the atlas, the projects, Gear, its wishlist, Packing and Goals open from the [offline copy](#offline-copy), also in the apps. iOS runs a service worker only for the
  domains in `WKAppBoundDomains` of the app, which `deploy.py` fills from `~/.config/sjel/web-url`. A build without the address keeps no copy.
- **Access:** the device signs in through Tailscale, as in a browser. The view says when the homelab is away or refuses the device.
- **Without a connection** the view shows only that message. A page that must open offline is a [screen](#screens-in-the-apps).

## Screens in the apps

A screen for exploring can be a web page inside the Swift apps. It is one HTML file in [`src/lib/screens`](src/lib/screens) without any other resource.

| Part | Where |
|---|---|
| Page | `GET /api/screens/<name>`, for example [`map`](src/lib/screens/map.html). [`screen.ts`](src/lib/screens/screen.ts) adds a policy that allows only the script in the file |
| Data | The API answer that the app already keeps. The app calls `show(data, id)`. It returns the number of nodes |
| Way back | A link to `sjel-screen://open?id=<id>`. The app opens its own page |
| Copy | The app keeps the page beside the data, so both open without a connection |

- **Try it:** open `/api/screens/map` in a browser. There the page asks for `/api/map` itself.
- **Change it:** edit the file and release the web app. The apps load the new page the next time the screen opens.
- **Break the contract:** raise the number in `<meta name="sjel-screen">`. Apps that do not know it then keep their copy, or show the native map without one.
- Write labels with `textContent`, never as markup. They come from packages of other people.

## Reading

Share a link to Sjel on the iPhone. On the Mac, paste a link into ⌘K and press Return.
The [Mac shortcut](../mac/Sjel/README.md) also accepts a shared URL.
Open **Reading** in Search or from Tools. **Add links** accepts one address per line and previews a batch.

Unread manual saves come first. Search by title, reason, tool or area.
**Reels** and **Bookmarks** are two closed groups below them, because both are large. A search opens them. Keep an entry to compare it and to see it in Explore.
Instagram links go to Reels. A bookmark comes from a list with `web/record links`, and moves up when you save the same link in another way.
**Compare** shows where a match runs, the evidence for it and a test to try.
It uses the [inventory](#tools) and existing alternatives. A star alone does not establish use.
Your selection, citations and listed alternatives take priority. For inferred matches, project use comes before installations and stars.
Try the same task in a named project and weigh the cost of switching.
Search the comparison picker for a different tool. **Not related** hides a suggestion.
**Connect** links a tool or package in Explore. The tool's map page lists confirmed links and exact repository matches.
Keep and Dismiss change only Reading. Add to Radar opens a draft on the Mac.

Saving does not fetch the link. **Get GitHub details** queues a public repository lookup for the next Mac snapshot refresh.
Run `web/push-snapshots --reading` for just those requests. The Mac asks GitHub anonymously for the owner and repository.
It skips known private repositories and refuses redirects. If the lookup fails, retry from the saved link.

Each [record](#records) keeps the submitted URLs and reasons. A repeated capture UUID is safe to retry.
GitHub repository names, DOI and arXiv identifiers match across variants. Articles keep meaningful query parameters and fragments.
The original reason and review state survive a second share. Edit them with **Title and reason**.
**Export links** downloads the records. The database backup also holds graph decisions and undo history.

`web/record links <note or folder>` previews the web links of Markdown notes, and `--write` saves them. A second run sends only new links.
`--skip <pattern>` leaves out addresses or names, such as account pages. [Reels](../reels/README.md) uses it for each new capture.

Use `web/record list reading --all --json` to get an ID.
On the Mac, `web/record bookmark <id> --topic "Existing topic"` previews a Library bookmark.
Add `--write` to create and check it. Existing source URLs are reused.
For [project feeds](../feed-triage/README.md#daily-subscriptions), **Title and reason** links to the source commit for each new project.
To preview one subscription and bring decisions back, see [feed triage](../feed-triage/README.md#send-one-subscription-to-reading).

## Tools

`/tools` lists the technologies, packages and repositories of `stack` and `stars`. A package has its own page: what to do about it,
why it is here, and where which version is. It joins the inventory, the security scan and the Homebrew updates of the Mac. An update or a
finding shows only where the name and the place are unambiguous. Security, Mac and the map lead to it. `GET /api/tools` gives the native apps all three lists
with the details of each row, so every tool also opens without a connection. `null` for a list means unknown.
The [example](test/phone/tools-cases.json) also has the lists that a search and a filter must give.

## Records

Items, places, people, tasks, goals, pins, events, outfits, projects, hours, reading links, applications and books have one format, one editor and one address, for the pages and for the native apps:
`{ id, name, revision, fields, text }`. [fields.ts](src/lib/server/records/fields.ts) lists the fields that can change and their types.
A record can hold other fields, and an edit keeps them. `<kind>` is one of `KINDS` there.
The Swift apps get the same table: after a change, run `bun src/lib/server/records/swift.ts`. A test compares both.

| Request | Body or answer |
|---|---|
| `GET /api/records/<kind>` | `{ schema, kind, editable, records }` with an `ETag`, and a `cursor` when the app owns the kind. With the same tag in `If-None-Match`, the answer is 304 without a body. |
| `GET /api/records/<kind>?since=<cursor>` | `{ delta, cursor, changed, deleted }` for a copy whose tag is in `If-None-Match`. The answer 410 means that the copy does not fit the history. Then load the full list. |
| `GET /api/records/<kind>/<id>` | One record |
| `POST /api/records/<kind>` | `{ id, name, values?, text? }`. The sender makes the ID, a UUID in lower case. The same request again changes nothing. |
| `PATCH /api/records/<kind>/<id>` | `{ revision, values?, name?, text? }`. An empty text in `values` removes the field. |
| `PATCH /api/records/<kind>` | `{ edits: [{ id, revision, values?, name?, text? }] }`. All records change or none. |
| `DELETE /api/records/<kind>/<id>` | `{ revision }`. A record that a trip uses and an item that holds others stay (409). |
| `POST /api/records/undo` | `{ batch }` from the answer of a change |
| `GET /api/history` | The last changes of records and links, without people. With `kind` and `id`, those of one record. |
| `GET /api/events` | A stream that says which kind of data changed, never what. An open page then loads its data again, unless the owner types. |
| `GET` and `POST /api/records/<kind>/owner` | Who owns the kind, and the [move](#import-records) |

- **While the vault owns a kind**, its pages are read-only and every write answers 409.
- **Contacts:** after a verified transfer, [People contacts](../people-contacts/README.md) can remove imported `phones`, `emails`
  and `birthday` with `values.remove_contact_fields`, a list of those keys. Normal revision and undo rules apply.
- **Reminders:** a new `due` moves `remind_at` by as many days, unless the change names a reminder too.
- **Saved places:** `values.save_for_trip` takes one editable trip ID on a place create or edit. It adds a link once. `values.unsave_for_trip` takes it away. The page of a place has both.
  The trip lists the place in `places` and, until scheduled, in `loose`. This changes the place revision, not the itinerary.
  `google_cid` is decimal text, not a JavaScript number. Keep the original `google_url` and geocoding source `osm_url` separate from the website.
- **Projects:** a record holds the state, priority, next step, dates and goal of a project. Its text can stay in a [project note](#projects).
- **Stale revision:** nothing changes, and several records change together or not at all.
- **History:** `record_changes` keeps the row before each change. So a deleted record is still in the database and its backups.
- **A new name of a shelf** also goes into the items that name it.
- **Pages:** `/people`, `/places`, `/events`, `/applications` and `/books` come from [pages.ts](src/lib/server/records/pages.ts). Gear has its own pages.
  `/people?sort=oldest` starts with the person that you did not see for the longest time. `filter=-` finds people without a relation or summary, and places that you have not visited.

### Actions

An agent or a script can change records through named actions. [model.ts](src/lib/server/records/model.ts) derives the kinds, links and actions
from the fields, the links of Explore and [actions.ts](src/lib/server/records/actions.ts). `/atlas/data` shows them.
Each link names its source and whether Explore draws it. The model describes saved scenarios, goals and valuations by type.
Scenario names, balances and notes stay in Finance. Explore reads outfit pieces from Gear references.
Confirm an event venue or a possible trip in Explore. Neither implies a visit.

| Request | Body or answer |
|---|---|
| `GET /api/model` | `{ schema, groups, kinds, links, actions }`. Each kind names its fields, its actions and the address that takes them. |
| `POST /api/actions/<name>` | `{ kind?, id, revision?, values?, preview? }`. The answer is `{ action, preview, changes, revision?, undo }`. |

- **Preview is the default.** It lists each field before and after, and saves nothing. Send `"preview": false` to save.
- **State:** `when` in the model names the states in which an action makes sense. The server refuses it in any other.
  Explore offers each action that can be undone and does not take every field ([offers.ts](src/lib/explore/offers.ts)), so a new one shows up there by itself.
- **Undo:** the answer of a saved change has `undo`, an action with its body that takes the change back.
- **The revision** is the one of the record. For `connect` and `disconnect` it is the one of the link, in `edits` of `GET /api/explore`, or 0 for a new link.
- **People** have their own address, `/api/records/people/actions/<name>`. The other one answers 404 for them.
- Actions use the same functions as the requests above, so ownership, revisions and history are the same.

### From a shell

[record](record) reads and changes these records through the actions. An agent uses it, not the requests above.

```sh
web/record list tasks priority=now
```

- **`fields <kind>`** lists the fields and their choices. `show <kind> <name>` prints one record. The kinds and fields come from the app, so a new kind needs no change here.
- **`set <kind> <name> <field>=<value>`** saves at once. It prints the old values and the command for undo. `--preview` saves nothing.
- **`add <kind> <name> [<field>=<value> ...]`** makes a new record. `picture=<file>` uploads smaller copies, such as for a pin on the board or an item.
  A transparent picture gets a white ground.
  With `--id <UUID>`, a second run changes nothing, so an import can repeat.
- **A refusal:** it needs the whole name of a record, and an ID when two have the same name. A record that changed in between stays as it is.
- **People are not there,** because their records must not reach a cloud model.
- **Without the app** the command fails with exit code 2 and keeps nothing for later.

### Try an action

With `bun run demo 5198`, this shows what finishing an invented task changes:

```sh
curl http://127.0.0.1:5198/api/actions/finish -H 'X-Sjel: 1' -H 'Content-Type: application/json' \
  -d '{"kind": "tasks", "id": "33333333-3333-4333-8333-333333333333", "revision": "<revision of the task>"}'
```

## Tasks

`/tasks` shows every open task under **Now**, **Next** or **Later**, with a search and a menu of projects. A task is a [record](#records) that the app owns.
It is the only task list. Small errands belong here too.

- **Search:** it also looks in the ideas and the finished tasks. Without a result, one tap opens the form of a new task with the typed words.
- **Later** shows its projects, and one is open at a time. A search or a project in the menu shows the tasks at once.
- **Sort** beside **Later** asks about one task without a day after the other. Each answer is one tap or a key from 1 to 9, is saved at once and has an undo (`u`, ⌘Z).
  A task that stays under **Later** does not come up again on this device for `ASK_AGAIN` days ([sorted.ts](src/lib/records/sorted.ts)).
- **Change:** the three dots of a row, **Change…** on the page of an open task, or **Select** for several, open the same [quick changes](src/lib/tasks/ChangeTasks.svelte): list, state, day and project. Several tasks change together, with one undo.
  A move to **Next** or **Later** takes a day away that would keep the task in an earlier list ([moves.ts](src/lib/tasks/moves.ts)).
- **Similar:** the sorting and the page of a task name open tasks that may be about the same thing ([similar.ts](src/lib/tasks/similar.ts)), and so does the form of a new task while you type its name. It is only a hint.
  `GET /api/records/tasks` has the same answer as `similar`, for the native apps.
- **Now** holds what is started, due by today or has the priority `now`. **Next** holds the priority `soon` and what is due in the next seven days.
  Each group has the order of [Home](#home).
- **Goal:** a step of a [goal](#goals-and-the-board) shows the name and the picture of the goal.
- **Ideas:** a task with the state `idea` is written down and not decided. It stands under **Ideas** and never on Home or Today. **Make a task** keeps its ID.
- **Reminder:** `remind_at` is a local date with a time. The iPhone alerts. `due` stays a day.
- **Reminder at a place:** `remind_place` is a [place](#records) with a position. The iPhone alerts on each arrival until the task is done, from the due day on.
  iOS watches the places itself, so the position of the iPhone goes nowhere.
- **Repeats:** `repeat` is `daily`, `weekly`, `monthly` or `yearly`. When the task is done, the server adds the next one in the same change, so one undo takes both back
  ([edit.ts](src/lib/server/records/edit.ts)). It works for every app, also for one that does not know the field.
  - The next day counts from the due day, else from the reminder, else from today. It is always after today, so missed days do not pile up ([repeat.ts](src/lib/tasks/repeat.ts)).
  - A month without the 31st takes its last day, and the month after it has the 31st again.
  - The next one keeps the project, the goal and the note with open steps, and moves the reminder along. It has no priority, so its day decides the list.
  - A cancelled task ends the series. A finished one that opens again takes back a next one that nobody changed.

- **Project:** the task names it, and shows on the page of the project note with that name. A project needs no note.
- **Steps:** a line `- [ ] …` in the text is a box that the page can tick. A link can lead to a web address, a note (`obsidian://`) or a page of the app (`/tasks/…`).
- **Finished:** a task with the state `done` or `cancelled` leaves the lists and stays under **Finished**. **Undo** takes the last change back.
- **Names:** two tasks can have the same name, unlike other records.
- **Notes of the vault:** they stand in the same list, marked **In the vault**, and change only there.
- **Native apps:** `GET /api/today` and `GET /api/projects` hold both. A task of the app has the address of its page, so the iPhone opens it there.

## Events

An event is a [record](#records): a link, a day, a venue and a verdict (`go`, `maybe` or `not`, or empty until I judge it). `/events` lists them with the next one first, and
[Explore](#explore) shows them on the map. `day` and `time` are local at the venue.
`kind` is a word such as `music`, from the page of the event. `reason` says in my words why I judged it so. Both are optional.
The page of an event has the verdict as three buttons. The same button again takes it back.

The server never opens the link, because it has no way out to the internet. The app that receives the link reads the page.

## Applications and books

An application is a [record](#records) for a programme, a scholarship, a job or a talk. `/applications` starts with the next deadline, and **Still open** shows what I did not send yet.
The timeline of the calendar shows an open deadline with the tasks. Essays and research stay in Markdown.

A book is a record with its state, its days and the idea that I carry from it. Its file stays in the library of the vault.

Both can name a goal, and Explore draws that link.

## Recipes

Find **Recipes** in Search or open `/recipes`. Filter by category or search the ingredients, steps and source.
Keep ingredients in `ingredients` and the steps in the Markdown text of the [record](#records).
The editor and `web/record` store smaller copies of the picture without camera or location data. Keep the original with its source.

```sh
web/record add recipes "Mint tea" category=Drinks servings=2 ingredients="Mint leaves and water" text="Steep the mint for five minutes."
web/record set recipes "Mint tea" picture=tea.jpg source="Kitchen notes"
```

## Outfits

An outfit is a [record](#records) that names its `pieces`, which are items of [Gear](#gear). `worn` holds the days, the newest first. The apps have the screen.

## Goals and the board

A goal, and a pin on the board, is a [record](#records) that the app owns. Life shows them:

| Page | What it does |
|---|---|
| `/life` | Goals in focus and later goals. **Plan by year** edits dates and optional euro targets together, with one undo. |
| `/life/board` | Add a picture, line or link. **Choose** links pins to a new or existing goal. **Find a goal** frames its pins and shows the next step. |
| `/life/goals/<id>` | Steps, why, done when, year, pins and searchable links to trips, events, places, gear, projects and rooms. |
| `/life/week` | [Weekly review](#weekly-review): the week as cards, one question each. |
| `/life/review` | **Look back:** each open goal whose year ends or has ended, one by one. It shows what **Done when** says. December counts as the end (`yearsAt`). |

An open goal with a positive `target_eur` connects to **Goal funding** in Explore.
`/api/model` describes this relation. The graph omits amounts. Investments needs a year to include the cost.
Closing a goal removes it from new plans. Earlier saved scenarios retain its original cost and date.

- **Moving pins:** with a finger, a drag moves the view, and pins move only after **Arrange**. With a mouse, a pin always moves. Arrow keys move a chosen pin,
  and the details of a pin have buttons for it.
- **An area is a word** on a goal or a pin. A pin that lands in the field of another area takes its word. [layout.ts](src/lib/life/layout.ts) finds the places.
- **The canvas** is [Svelte Flow](https://svelteflow.dev) (MIT). Only the board loads it.
- **Smaller copies:** the browser makes both copies of a picture before the upload ([picture.ts](src/lib/life/picture.ts)).
  The share sheet of the iPhone does the same in [SharedPicture](../sjel-kit/Sources/SjelKit/Plan/SharedPicture.swift).
- **From the share sheet**, a pin has a shape but no place. The board shows it at a free place until someone moves it.

- **Steps:** a task with the ID of a goal in `goal`. So a step also shows in Tasks and on Home. The next step is the one in progress, else the first by priority and day, as on the iPhone. An idea is listed apart and is never the next step.
  The arrow beside another step makes it the next one: it is then in progress, and the other steps of the goal that were in progress wait again. One undo takes both back.
- **Focus:** `MOST_IN_FOCUS` open goals at most. To swap two, change both in one `PATCH`.
- **Links:** a goal names its pins by ID. A deleted pin leaves its ID in the goal, so undo brings the link back. A page skips an ID without a record.
- **Place on the board:** `x`, `y`, `width`, `height` and `order` mean the same as in [JSON Canvas](https://jsoncanvas.org).

| Request | Body or answer |
|---|---|
| `POST /api/life/pictures` | A JPEG with its longer side up to `LONGEST_SIDE.large`. The answer `{ id }` goes into the field `picture` of a pin. |
| `PUT /api/life/pictures/<id>` | The small copy, for lists and the board |
| `GET /api/life/pictures/<id>` | The large copy, or the small one with `?size=small` |
| `GET /api/life/export` | Goals, steps, projects, pins, the board as JSON Canvas and the IDs of the pictures |

- **A picture never changes**, so a browser keeps it for a year. Its ID is the hash of its content. A change or an undo never deletes the file.
- **No position:** [pictures.ts](src/lib/server/life/pictures.ts) removes the notes of the camera, such as the place and the time, before it stores a file.
- **Readable history:** [export-life](export-life) writes the export into a private folder on the Mac and commits what changed.
  `shell/schedules/install.sh local.sjel.life-export` runs it each night. Log: `~/Library/Logs/sjel-life-export.log`.

### Weekly review

`/life/week` goes through the week card by card. Swipe, press **Next** or use the arrow keys. `?card=late` opens one card.
A card without content does not appear. The last card always does.

| Card | It holds | Answers |
|---|---|---|
| Done | Goals and tasks finished since the last review | |
| Late | Open tasks and projects past their day | Done, Tomorrow, In a week, idea, cancel |
| Next seven days | What is due, its time against the free time, and later deadlines | The same, and a time for a task without one |
| Goals | The one next step of each goal in focus, goals to look back at, and the first gap of the funding plan | Tick or add a step |
| Projects | Active projects without a next step | Write one, or Later |
| Ideas | Tasks that are only an idea, the one that changed last first | Make a task, or Drop |
| Events | Events without a yes or a no in the next `EVENT_AHEAD` days, or without a day | Go, Maybe or Not |
| Trips | Trips on the way or within `TRIP_AHEAD` days, with what is open | |
| System | Failed checks, missed backups, services, security decisions and sources that are old or missing | |
| Changes | All changes since the last review. The first one covers seven calendar days. | **Mark reviewed** |

- **An answer** is a change of the [record](#records), with its revision and undo. A task of the vault only has its link.
- **Mark reviewed** saves a checkpoint per login, also without changes. Undo restores the previous one. New changes stop it until the page shows them.
- **Sources:** each card names its sources with a link and the time of their data. One that is old, missing or not readable says so.
- **No stored copy:** [cards.ts](src/lib/server/life/cards.ts) builds the cards for each request, in a few milliseconds. A copy would only be older.
- **Free time** comes from the calendar when its card opens, and is never stored. It lies inside the [hours](#hours) of the owner, leaves the same pauses as the apps, waits for all calendars and includes overdue work.
- **Films:** link a dated task to a film with **Film deadline** in Explore. The shoot month never sets a deadline.
- **No amounts:** they stay in Investments.

`GET /api/life/week` returns the `cards`, the `review` and the `plan`. Send `revision` and `undo` as JSON with `X-Sjel: 1` to POST the checkpoint.

## Gear

`/gear` shows the imported items: a list, the wishlist with the buying order, a packing list by kind of trip and a page
for each item. [items.ts](src/lib/server/gear/items.ts) reads the same fields as the native Gear screens.

**Filter** also holds the grouping, the pictures view and **Move items**. The number of items shows while a search or a filter is on.

Items change through the [shared editor](#records).

**Pictures:** the field `picture` holds the ID of a [stored picture](#goals-and-the-board), so a new one has a revision and an undo. `picture_source` holds the page that it came from,
and the page of the item names that site. A picture from a shop shows whole, without a cut. To add one from a file:

```sh
web/record set items "Head torch" picture=torch.jpg picture_source=https://maker.example/torch
```

An earlier picture is a file without the field. It shows until the field has a value. One address is only for such files:

| Write | Body |
|---|---|
| `PUT /api/gear/pictures/<id>` | A JPEG, PNG or WebP file, with its type in `Content-Type`. It works for both owners, because it does not change the item. |

`packingItems(db)` gives the packable items with category, weight, bag and kinds of trip to the packing list of a trip.
The list and the wishlist show a small picture. In a group with pictures, an item without one shows its first letter.

**+** on the wishlist logs a wish with its shop link and price, and the list stays open. **Edit** on the page of a wish changes its price.
The list and the wishlist offer no **+** while they show a saved copy.

**Decide on wishes** on the wishlist shows the wishes without a decision one by one, with the owned items of the same kind.
**Buy next** adds the wish to the end of the buying order. **Later** sets the decision `Deferred`. **Drop** retires the item, so it stays in Gear. Each has an undo.

**Try in a room** on a measured item or wish opens a scan. Place it in the local draft or find it there.
Undo reverses placement. Only Save writes a layout. Neither changes the item.

The page `/gear/packing` saves no ticks.

## Rooms

`/rooms` shows a small plan of each scan, the newest one first and large. Its page opens with the trained photos, as in the Mac app, or with the 3D model of a scan without them. The planner moves, turns and puts away
furniture and tries an item by its size. A named layout stores only what differs from the scan. The scan never changes.

**Compare at this spot** keeps the position and turn. The gaps include an estimate above the piece when at least three walls
agree on their tops and bases within 10 cm. The lowest top counts. The original keeps its measured height above the floor,
while the alternative stands on the floor. A dash means a measurement is missing. Measure tight fits on site,
especially under beams or sloping ceilings.

**Free along a wall** lists where a tried piece can stand with its back to a wall, the widest space in front first. The numbers are also on Plan.
A new piece starts at the first one. A place keeps doors, openings and the walking space in front (`WALK`) free, and only something low stands below a window.
When no wall is free, the list names the furniture to move. Fixtures and hanging cabinets count as fixed. The code is in [places.ts](src/routes/rooms/places.ts).

**Side by side** shows two saved layouts, or a layout and the scan, from one viewpoint. Turning or walking in one room moves the other.
The address holds both: `?layout=<id>&with=<id or scan>`. **Cost** adds the prices of the wishes in the layout. Something owned costs nothing,
and a piece without a price is counted beside the sum. The code is in [Compare.svelte](src/routes/rooms/[flat]/[stamp]/Compare.svelte) and [compare.ts](src/routes/rooms/compare.ts).

`PUT /api/rooms/scans` takes one scan. [scan.ts](src/lib/server/rooms/scan.ts) checks it.

| Field | Content |
|---|---|
| `schema_version` | `1` |
| `flat`, `stamp` | The folder names of the scan. The stamp is a day or a time such as `2026-01-31_1830`. |
| `objects` | The file `objects.json` as the iPhone writes it. It has the sizes, but no places. |
| `plan` | The file `room.json` or `structure.json`. The app reads `walls`, `doors`, `windows`, `openings`, `floors` and `objects`, at the top or in `rooms`. |

`web/send-scans --write` sends new scans from the vault. It skips empty scans left by interrupted recordings. Photos and 3D models stay in the vault.
It also sends a compressed copy of each [trained splat](../room-capture/README.md). A new training replaces the copy, and so does another start.

To preview one scan, run `web/send-scans --flat "<name>" --stamp <stamp>`. Use the folder names from the vault.
The command requires the plan, measured furniture file and trained splat for that scan.
Add `--write` to send only that scan and its compressed splat. If the app refuses the plan, the command stops.
If the app already has the same splat and starting view, the command skips compression and the splat upload.

| View | Shows |
|---|---|
| Splat | The trained Gaussian splat. This view opens first when available. From outside, it is cut at the walls and below the ceiling. |
| Overlay | The splat with the outlines of the scan. Furniture that the layout moved or added has a body. |
| Model | The measured walls, floor and furniture in 3D. A tap selects a piece, and then it can be dragged. |
| Plan | The floor plan. The only view that moves furniture with the keyboard. |

All views show the same layout, with the same undo. In **Splat**, **Walk inside** starts where a photo was taken, because the splat is sharp only near its photos.
If the file cannot load, **Retry splat** tries again. Model and Plan remain available.
The starting photo sees the most measured furniture (`find_start` in [send-scans](send-scans)).
In the model, it starts at the free place with the widest view.
The code is in [scene.ts](src/routes/rooms/[flat]/[stamp]/scene.ts), and the geometry in [space.ts](src/routes/rooms/space.ts).

- **Same model as the Mac app:** the `.usdz` of a scan holds the walls and furniture as plain boxes. This page builds the same shapes at the same places from `plan`,
  so the file itself is not sent. [furniture.ts](src/routes/rooms/[flat]/[stamp]/furniture.ts) turns each box into furniture by its word and size.
  The scan does not say which way a piece looks. For a sofa, `send-scans --write` compares the heights of the LiDAR points at both ends of its depth
  and sends the side without the back to `PUT /api/rooms/fronts/<flat>/<stamp>` ([room_points.py](room_points.py)).
  For the rest, `frontOf` in [plan.ts](src/routes/rooms/plan.ts) guesses it from the walls and the tables.
- **Colour of an item or wish:** its body takes the first colour that its field Colour, Material or name gives, in this order.
  [tint.ts](src/routes/rooms/tint.ts) knows woods and colours in English and German. A wood counts before a plain colour, and a value such as `#6f4c36` counts before both.
  Without one, the piece has the colours of its kind. Furniture of the scan always does.
- **Pictures:** [`render-room`](#pictures-of-a-layout) renders a layout on the Mac.
- **Solid colours:** the scene leaves out transparency. Give it no colour from `--fill`.
- **Splat:** `PUT /api/rooms/splats/<flat>/<stamp>?source=<SHA-256 of splat.ply>&start=<x,y,z,yaw,pitch>` takes a SOG file, version 2.
  [Spark](https://github.com/sparkjsdev/spark) (MIT) draws it and does not read version 3. The file is in `media/rooms`, so the backup has it.
  The browser keeps the file of a training (`SPLAT_ROUTE` in [policy.ts](src/lib/server/rooms/policy.ts)). A new training has another address.
- **Policy:** only the page of a room may run WebAssembly and start a worker from a blob ([policy.ts](src/lib/server/rooms/policy.ts)).
  Links to it are full page loads, because a page keeps the policy that it was loaded with.
- **Offline:** the 3D code is larger than the rest of the app, so the [service worker](src/service-worker/index.ts) leaves it out of the offline copy.

- An object gets its place from the plan object whose `identifier` is its `source_id`. Without one it is listed as measured
  but without a place.
- The same scan again answers `stored: false`. Another content under the same flat and stamp answers 409.
- Positions are metres of the scan from above: `x` is its x axis and `y` its z axis.
- [plan.ts](src/routes/rooms/plan.ts) has the geometry: distances, snapping and the checks for overlaps, walls and doors.
- **Compare at this spot** checks a measured item or wish at the centre and angle of the selected piece. The dashed outline on Plan and the gaps
  in centimetres are a preview. The 75 cm walking reference and 90 cm minimum door clearance match the Mac. A gap measures from the middle of a side.
- An unsaved plan stays in the browser until it is saved or discarded.

### Pictures of a layout

`web/render-room` renders a saved layout as still pictures with light and materials. It runs on the Mac, and no picture leaves it.

```sh
web/render-room                                  # the scans and their layouts
web/render-room "<layout>" --before              # a layout, and the room as scanned from the same places
web/render-room "<layout>" --view front --draft  # one view, small and quick
```

- **Views:** `front` and `behind` show the largest changed piece, `room` and `across` the whole room, and `above` the plan. A view without a free place to stand is left out ([views.ts](render/views.ts)).
- **Result:** a new folder for each run in `~/Library/Application Support/Sjel/Renders`. An earlier picture stays.
- **Way:** [model.ts](render/model.ts) writes the room with the furniture of the web page as glTF. [scene.py](render/scene.py) renders it with [Blender](https://pypi.org/project/bpy/) as a Python package (GPL-3.0).
  The first run downloads 255 MB. It takes the [build slot](../shell/README.md#build-load).
- **Colours:** an item or wish has its own colour. Other furniture has the middle colour of its LiDAR points, which is only a guess. `colours.json` in the folder of the capture replaces it for each part, as `web/render-room --help` shows.
- **Invented:** the direction of the sun, the floor boards, and doors and handles of furniture. The shapes are plain, and small things are missing.

## Trains

`/journeys` searches trains through the [search service](../rail/README.md#search-service) on the socket in `SJEL_RAIL_SOCKET`.
When search is unavailable, Trips still offers **Add a train**. Choose an editable trip with Ideas visible.
Enter a line such as `08:15-12:55 Express €45`. It stays an unverified shortlist entry until you act on it.
The sidebar offers search only while the service answers. Pages use the last known state and refresh it in the background,
so a slow service never delays them, and a change shows on the next page. To try it on this Mac:

```sh
python3 ../rail/service.py /tmp/sjel-rail.sock &
SJEL_RAIL_SOCKET=/tmp/sjel-rail.sock SJEL_DEV_LOGIN=me@example.com SJEL_ADMINS=me@example.com bun run dev
```

- **Requests:** `POST /api/journeys` and `POST /api/journeys/stations`. The body holds the stations, so no address and no log does.
- **Device only:** the browser keeps the last result and the last four routes. The server stores nothing. **Clear recent searches** deletes them.
- **Prices:** a missing price is shown as unknown. It never counts as within the budget.
- **Small margin:** the page says so when the recommended train is closer to the deadline than the [margin of the search](../rail/README.md#transfer-estimates).
- **Tickets:** the page names FlixTrain, and it marks a journey that needs [separate tickets](../rail/README.md#tickets).
- **Changes:** the page shows the planned time for a change, and no probability.
- **Shared test file:** `rail/fixtures/search-answer.json`. The Python tests check that the service writes it, and the web tests read it.

## Run on a node

| Job | Command |
|---|---|
| Show the commands of a release | `web/release <node> --dry-run` |
| Build this commit, upload it and start it | `web/release <node>` |
| Go back to the release before | `web/release <node> --rollback` |
| Apply the waiting [answers](#answers-to-decisions) and send the overview files | `web/push-snapshots https://<node>.<tailnet>.ts.net:8443` |
| Refresh and send them each hour | Write the address to `~/.config/sjel/web-url`, then run `shell/schedules/install.sh local.sjel.web-snapshots`. Log: `~/Library/Logs/sjel-web-snapshots.log` |
| Send the [live activity](#live-activity) every three minutes | `shell/schedules/install.sh local.sjel.web-activity`. It uses the same address. Log: `~/Library/Logs/sjel-web-activity.log` |

A release always builds this commit and opens every page of that build. It skips the type check and the tests when `shell/verify-all` passed them in the last day
with the same files and programs. A release needs committed changes in `web/` and `rail/`, and unlocked storage on the node. It also contains the four Python files of
the train search and restarts `sjel-rail` where that service exists. A problem of the search never stops a release. If the new release does not answer,
the old one is started again.

After a good start, [check-live](check-live) checks the file signature of every advertised splat and reads the whole app at the address in `~/.config/sjel/web-url`. When it finds a problem, the release
ends with an error and deletes nothing. The new release keeps running, and the output names the command to go back.

Without a problem, the release deletes old folders in `/var/lib/sjel-web/releases`. It keeps the running release, the one that
`previous` names and the newest `OTHERS_KEPT` of the rest. An upload that failed goes away after `UPLOAD_QUIET_MINUTES`. Both values
are in [release](release). A cleanup that fails prints a line and does not fail the release. A rollback deletes nothing.

A rollback changes the program, not the database. So a released migration never changes, and a new one only adds.

## Unlock after a restart

Each restart of the node locks the storage, and the app then answers 502. [unlock-node](unlock-node) opens it again with a key of this Mac.

| Job | Command |
|---|---|
| Give this Mac a key, once | `web/unlock-node --setup`. It asks for the passphrase of the storage |
| Unlock after each restart while the Mac is awake | `shell/schedules/install.sh local.sjel.web-unlock`. Log: `~/Library/Logs/sjel-web-unlock.log` |
| Show the state | `web/unlock-node --status` |
| Take the key away, for example before you sell the Mac | `web/unlock-node --remove` |

- The key is random and only in the keychain of this Mac. The disk of the node alone stays unreadable.
- It opens the storage once per restart, so a storage that you lock by hand stays locked.
- **A lost Mac:** on the node, `sudo cryptsetup luksDump /var/lib/sjel-disk/data.luks` lists the key slots.
  Remove the one of the Mac with `sudo cryptsetup luksKillSlot`. It asks for your passphrase.

## Backup

The node makes an encrypted [Restic](https://restic.net) backup each night on its USB disk. The homelab repository owns
that part. This Mac keeps a second copy in `~/Library/Application Support/Sjel/Web backup`, in case the node is lost.

| Job | Command |
|---|---|
| Copy it each day while the Mac is awake | `shell/schedules/install.sh local.sjel.web-backup`. Log: `~/Library/Logs/sjel-web-backup.log` |
| Copy it now | `web/pull-backup --now` |
| Show the last copy | `web/pull-backup --status` |
| Test a restore from this Mac | `web/pull-backup --test`. It asks for the recovery passphrase, prints totals and deletes the result. |

- The Mac holds no key, only encrypted files. Without the recovery passphrase nobody can read them.
- The copy never deletes a file. So it grows, also when the node removes old backups.
- Each file is checked against its SHA-256 name. The app's address in `~/.config/sjel/web-url` names the node.

To restore for real, use a new private folder:
`restic -r "$HOME/Library/Application Support/Sjel/Web backup/restic" --no-lock restore latest --verify --target <folder>`

## Settings

| Variable | Meaning |
|---|---|
| `SOCKET_PATH` | The Unix socket. A production build does not start without it. |
| `SJEL_DATA_DIR` | The data folder. It must exist, so that nothing is written beside storage that is not mounted. |
| `SJEL_ADMINS` | The Tailscale logins that may open the app, separated by commas. When empty, every login is refused. |
| `SJEL_DEVICES` | The Tailscale addresses of the devices that may open the app, IPv4 and IPv6, separated by commas. When empty, every device is refused. |
| `SJEL_MAPS_DIR` | The folder with the [base maps](#the-map). Default: `/var/lib/sjel-web/maps`, and `maps` in the data folder for `bun run dev`. |
| `SJEL_STATUS_DIR` | The folder with the node's `status.json` and the backup markers. Without it Home shows no machine. |
| `SJEL_RAIL_SOCKET` | The socket of the train search. Without it `/journeys` has no search. |
| `SJEL_GOOGLE_MAP_ID` | The map ID for the pins. Default: Google's `DEMO_MAP_ID`, which is for testing. |
| `SJEL_DEV_LOGIN` | The login in `bun run dev`. A production build does not contain it. |

## Data folder

| Path | Content |
|---|---|
| `sjel.sqlite` | The records, trip plans, packing lists, settings, and the answers to decisions and next steps that wait for the Mac |
| `snapshots/` | The last valid `decisions`, `stack`, `stars` and optional `tasks` |
| `backups/` | A checked copy of the database from before each migration, each import that adds or replaces records, each move of the trips and each `POST /api/backups`. Nothing deletes them. |
| `media/gear/` | Pictures of items from before the field `picture`. They are copies. |
| `media/life/` | Pictures of the board and of items, each with a small copy. The originals of my photos stay in Photos. |

## Access

Every page and `/api/` address needs a login in `SJEL_ADMINS` and a device in `SJEL_DEVICES`, because a server can be
signed in with the same login. Each write also needs `X-Sjel: 1`. Two things
answer without a login: `/healthz`, and the static files (scripts, the service worker, styles, icons), which hold no personal data.

## Import records

`POST /api/import` takes one JSON bundle. The [importer](src/lib/server/records/import.ts) defines its shape.
The answer counts these records for each kind:

| Count | Meaning |
|---|---|
| `added`, `changed`, `unchanged` | Compared with the stored record of the same ID |
| `missing` | Stored, but no longer in the bundle. An import never deletes them. |
| `refused` | Records of a kind that belongs to the app. The import does not touch that kind. |

The app stores the whole bundle or nothing. It refuses a bundle in these cases:

| Status | Case |
|---|---|
| 409 | A `source` is stored with another ID, or an ID is stored in another kind |
| 422 | A record has the wrong shape, an ID or `source` repeats, or a stop has an unknown place |

An error gives the position in the bundle, such as `people[12]`. It never gives a `source` or a name, because they can name a person.
A field without a column of its own goes to the column `extra`.

The table `record_owners` says whether a kind belongs to the `vault` or the `app`. All start with the vault.
`POST /api/records/<kind>/owner` moves items, places or people with `{ owner, bundle?, accept_missing?, accept_edited?, write? }`. It only reports until
`write` is `true`, and stores a checked copy first. To the app, it needs a new `bundle` that is the same as the stored records. Back to the
vault, it needs the number of records that changed in the app, because the next import replaces them.

From the Mac, [move-records](move-records) does this for items, places or people. It prints totals only.

| Command | Effect |
|---|---|
| `web/move-records <kind>` | Compares the vault with the app. Changes nothing. |
| `web/move-records <kind> --import` | Sends the records of the vault, then compares |
| `web/move-records <kind> --owner app` | The app owns the kind. It refuses while anything differs. |
| `web/move-records <kind> --owner vault` | The vault owns the kind again |

### Move the trips

From the Mac, [move-trips](move-trips) builds the bundle, compares it with the app and uses the API below. It prints totals only.

| Command | Effect |
|---|---|
| `web/move-trips` | Compares the vault with the app. Changes nothing. |
| `web/move-trips import --write` | Sends the trips and the places that they use |
| `web/move-trips switch --write` | The app owns the trips. It refuses while anything differs. |
| `web/move-trips back --write` | The vault owns the trips again |

`GET /api/trips/owner` gives the owner and these totals. `POST /api/trips/owner` moves the trips. It takes
`{ owner, bundle?, accept_missing?, write? }` and only reports until `write` is `true`.

| Total | Meaning |
|---|---|
| `imported` | Trips with a record from the vault |
| `app_only` | Trips that were made in the app. No move touches them. |
| `edited` | Imported trips with changes from the app. While the vault owns the trips, the app does not show these changes. |
| `note_newer` | Of these, the trips whose note was imported again after the last change in the app |

- **To the app:** it needs a new `bundle` and compares it with the last import. A new or a changed trip gives status 409.
  So does a stored trip without a note, until `accept_missing` has their exact number.
- **To the vault:** the notes are the truth again. Every plan stays stored.
- **To the app again:** for each trip in `note_newer`, the note becomes a new revision. The app's own state stays as the revision
  before it. No page lists revisions, so find it in the list of [revisions](#trips) and bring it back with `POST /api/trips/<id>/restore` and `{ base_revision, revision }`.
- **Backup:** before each move, the app stores a checked copy in `backups/` and names it in the answer.

## Export the trips

`web/export-trips` saves `trips.json` and one Markdown file for each trip in a new private folder on the Mac.

`GET /api/trips/export` answers `{ totals, files }`. The files are private: they hold booking codes and the text of the notes.

- `trips.json` has every revision of each plan, the imported notes with their days, packing lists, deleted marks, and the names and
  coordinates of the used places. It copies whole rows and plans, so it also holds fields that a newer release added.
- Each trip has a Markdown file with its present plan, its packing list and the original notes. While the vault owns the trips,
  the plan of an imported trip is what its note says.
- `bun test/rebuild-trips.ts <trips.json> <new data folder>` fills an empty database from the JSON and compares the two. It prints
  totals only. The next import from the vault completes the places.

## Add or delete an area

An area has a folder in `src/lib/server/`, its routes and its own tables. To add one, list its migrations in `AREAS` in
[app.ts](src/lib/server/app.ts). To delete one, remove that line, the folder and the routes.
Trips also has `src/lib/trips`, `src/service-worker`, a row on Home and an entry in the navigation.
