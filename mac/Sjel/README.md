# Sjel for Mac

The native Mac companion to [Sjel for iPhone and Watch](../../ios/Sjel/README.md).
Photo Review and Rooms run without a server or model download. Media uses the bundled music
helper and tools already on the Mac.

## Window look

The window background is system material, so the desktop shows softly through
([GlassWindow.swift](Sources/App/GlassWindow.swift)). Cards are clear glass with some fill. **Sjel › Settings… → Appearance**
sets the window from solid to clear, the card opacity, and **Always dark** for the look of desktop widgets. With **Reduce Transparency** or
**Increase Contrast** in System Settings → Accessibility → Display, the window and its cards are solid.

## Trip

**Trip** shows how to get around on the running or next trip. Select a day in the list to see its legs, stops and stay in time order, with the way from stop to stop: on foot or the lines to take.
Click a way to see its steps. **Shorter order** appears when the planned order makes a detour, and changes only what Sjel shows.
The next booked train shows its live platform and delay. A flight needs its boarding pass: choose **Add Boarding Pass…**.
**Booked** lists tickets that are not part of the trip. Past trips are links to their notes.

The plan comes from the web app, read-only, with a copy on this Mac ([rules](../../sjel-kit/README.md#trip)). When the homelab does not answer,
the copy stays and a line shows its age. **Open in Web App** opens the page where the trip can be changed. The address is the one of [Gear](#gear).
Without it, the plan comes from the trip notes in the vault. Trip, Today, Ask Sjel and the Next Trip widget read the same `TripModel`.
Routes and live trains come from [Transitous](https://transitous.org/api/), which receives the coordinates of the stops.

## Map

**Trip → Map** fills the window with one map of places, trips, films, events and people. The list on the left searches and filters it. A click on a pin or a row
opens its card with **Open**, **Directions** and its links. A place and a person open in their own screen, a trip in the browser. The copy on this Mac also works offline. **People** loads them for this visit only and keeps no file.

## Soundscape

Click the waveform in the menu bar for quick controls. Click the sound name there, in
Today or in the sidebar mini-player to open Soundscape in Sjel (⌘4). Sleep opens there too.
Choose **Pop Out Soundscape** (⌘⌥S) for a separate player you can pin above other windows.
Both views share playback and the sleep session. Closing a window does not stop playback.
Closing the last workspace or Soundscape window leaves Sjel in the menu bar.
Open **Tune** to try the [coastal room](../../soundscape/README.md#coastal-room-and-zen)
or [move playback to iPhone](../../soundscape/README.md#move-playback-to-iphone).
In the popover, **Now** loads the commute and headphones and runs the visualizer.
**Learn** syncs cards when you select it. **Tools** reads saved photo progress and
opens the other tools. Click **Builds and Devices** to check device availability.
The footer shows one review button for security decisions and changes since the last scan.

An in-app update reopens the workspace and player on their previous screens when available.
It remembers the selected tool and Apps & Security tab. Closing the windows before quitting
keeps them closed. A normal launch never starts playback.

If Soundscape was playing, an in-app update can resume it after a brief interruption.
The new build must match the handoff and use the same output. Timers keep their original
deadline. Paused audio stays silent. Wait until sleep, alarms or Flow cycles finish before
installing: these sessions do not transfer. See [SoundscapeKit](../../soundscape/README.md#mac-update-handoff).

## Sony headphones

Connect the headphones in macOS Bluetooth settings. Then select **Headphones → Connect**
in Sjel or **Connect** on the menu bar’s Sony card. Audio and noise control use separate
connections. **Disconnect** in Sjel closes only the control channel.

Sjel reads the current mode before it enables the controls. After a change, check
**Headphones report** for the mode the headset returned. To test, switch from Noise
Cancelling to **Walk · Ambient 14** and back. If the headphones do not reply, reconnect.

The WH-1000XM4 uses [Sony MDR v1](https://github.com/ncr/omarchy-headphones/blob/main/PROTOCOL.md).
[SonyMDR.swift](Sources/Sony/SonyMDR.swift) defines the service UUID and combined noise control
commands. Sjel does not guess a serial channel or send v1 commands to v2-only devices.

### Sound and microphone

The sound card works with all Bluetooth headphones, also without **Connect**.

- **Call mode** means that the headset microphone is on. Bluetooth then sends speech quality, which sounds muffled. The card names the app that records.
- **Codec**, **Link** and **Signal** come from the macOS Bluetooth log, because no public API has them. Sjel reads the log only while the page is open.
  The format can change with a macOS update, and the values then say **Unknown**. Only an administrator account may read this log.
- **Link** counts the packets that the Mac gave up in the last minute. Each one is missing from the sound. It needs sound to measure.
  Packets **sent again** still arrive. Many of them at a strong signal point to interference or a second device on the headphones. A drop inside the headphones does not show here.

**Keep this Mac’s microphone when Bluetooth headphones connect** is on by default. macOS makes a new headset the default microphone, and Sjel then selects the one from before.
It acts only in the first seconds of a connection, so you can still choose the headset microphone later. It does not change an app that has its own microphone setting.
If another app keeps choosing the headset, Sjel stops and says so. Change the input order in that app.

## Settings

**Sjel › Settings…** has these tabs:

- **General:** the macOS permissions and the installed app. Search for either in ⌘K to open Settings.
- **Appearance:** window glass, Always dark and card opacity. The percentage shows the preview’s actual opacity. Light mode and solid windows keep the saved dark-mode value until you move the slider.
- **Today:** Today spacing, accent, backdrop and adaptivity settings.
- **Screens:** which tools the sidebar, the tabs in the toolbar and the menu-bar popover list. Rare ones start switched off. `SjelTool` has the table.
  **Native Only** opens the native map and the native screen for each web page that has one. The other web pages leave the lists and the Workspace menu, but ⌘K and links still open them. Each way keeps its own switches.
- **Calendars:** which calendars Today and its widget show. A new calendar shows by itself. Birthdays start switched off. The iPhone has its own choice in **Settings → Calendars**.
- **Connections:** Gmail, the Sjel web app and [API keys](../../shell/README.md#api-keys) for Sjel, terminals and agents. Press ⌘K and choose **Connections & Keys**. A saved key stays in Keychain. Sjel never reads its value back.

**Check** beside the web app tests the configured server at `/healthz`. It does not read your records.
**Open Settings** opens the server’s own page for the Google Maps key. The key stays on the server.
Gmail shows the verified Google account saved in Keychain. **Check** tests read access without loading messages.
See [Mail](#mail) to connect or sign out.

## Permissions

Choose **Settings…** in the menu-bar popover or **Sjel › Settings…** (⌘,). Settings shows the
current macOS status for Photos, Calendars, Bluetooth and bedtime notifications. Use
**Request Access** for the system prompt or **Open Settings** to change an existing choice.
For Bluetooth, try connecting from **Headphones** if Sjel isn't listed yet.

**Today** (⌘0), **Map** and **Graph** stand on top of the sidebar. Below them are **Plan** (Travel, Tasks ⌘9, Calendar ⌘2, Goals ⌘8, Events, Mail),
**Home** (Soundscape ⌘4, Gear, Rooms ⌘5, People, Finance, Photos ⌘1, Media ⌘6) and **Workshop** (Apps & Security ⌘7).
Rare tools start switched off: Documents ⌘3, Projects, Homelab, Ports & Services, Atlas and AI Agents. The [settings](#settings) turn them on. An open tool shows its row anyway.
**Map** is [a page of the web app](../../web/README.md#the-map). Without the homelab and in Native Only it shows the native map of the saved records. Some rows have tabs: Week Review in Tasks, the Planner in Travel, Outfits and Wishlist in Gear, 3D in Rooms, and in Finance the Portfolio, the Investments page of the web app. More tabs come with their screens, such as Places or the Board. Some screens are [single web screens](../../web/README.md#single-web-screens).
Apps & Security has tabs for Needs You, Projects, Stack, Security and Inventory. Inventory reopens its
last list. Each list has one line per item. Click a line for its details and actions in the inspector. The Workspace menu and ⌘K open each tool directly.
In Apps & Security, Gear, Services, payment sorting and trip photo pickers, ⌘F focuses the filter.
Returning to a page can show its last result while Sjel refreshes it.
**View › Zoom In** (⌘+) and **Zoom Out** (⌘−) change the size of all pages. **Actual Size** is ⌘⌥0, because ⌘0 opens Today. In the Stack map, these keys zoom the map.

**Capture to Inbox** and **Log to Journal** are Shortcuts, Spotlight and Siri actions, the same
as on the iPhone ([rules](../../sjel-kit/Sources/SjelKit/VaultCapture.swift)). Neither opens a
window. Typing text in ⌘K offers the same capture.

**Reading** opens from ⌘K or **Settings → Screens → Workshop**. Paste one public web link into ⌘K and press Return. Add a reason if useful and choose **Save**. After an offline save, reopen Sjel when connected to send the link. If the server refuses it, open **Reading** to retry or discard the local copy.

For the Share menu, create a shortcut that receives URLs and passes its input to **Save to Reading**. The optional **Reason** can be **Ask Each Time**. A GitHub repository in Reading can open **Add to Radar** on the Mac. Review the draft before saving it.

The installed app tile can be dragged into a System Settings list that accepts app bundles;
**Show in Finder** reveals the same file. Photos, Calendars, Bluetooth and notifications are
managed by macOS prompts and switches, not by dropping an app. Sjel doesn't ask for
Accessibility or Full Disk Access for these features.

## Today

Press ⌘0. Today arranges its cards by the moment, with fixed rules from
[`MomentComposer`](../../sjel-kit/Sources/SjelKit/MomentComposer.swift). The same situation always
gives the same screen. **Now** holds one lead card, if something is pressing: a booked train or
flight within the hour, an event within 90 minutes, or an urgent security decision. **Next** ranks
the other cards in two columns: priorities, Needs you, the next event, the player. A quiet line at
the end names the first event of tomorrow and missing Calendar access. After 21:00 the player
offers **Wind Down**. In the morning, when nothing plays, it offers a focus block. The rules and
thresholds are in the [SjelKit README](../../sjel-kit/README.md#moments).

At most one button is prominent. It belongs to the first card, in the composer's order, that offers an
action. Finance gets it only when no other card does
([TodayPrimaryAction](Sources/App/TodayPrimaryAction.swift)). A waiting update is a toolbar button
on Today and a bar in the other sections.

Click **Music imports** in the **More** menu of the Today toolbar to open the queue when no batch is running.
During a Music import, a card counts verified songs in the current batch.
Click it to open **Media → Spotify Queue**. If the worker stops early, the bar shows
why. If you watch the batch finish, Today briefly shows **Batch complete**, then hides the card.
Opening Today reads the worker's local state file without starting the CLI.

**Background tasks** lists the commands that [`shell/background`](../../shell/README.md#background-tasks) runs, with their
progress. A failed or stopped task shows the reason, with **Resume** and **Dismiss**. A finished or stopped task leaves after 24 hours.
A failed one stays until you dismiss it, which also deletes its log. Stop a running task with the command.

The event card shows the next appointment of today. For a physical destination, **When to leave**
requests the travel estimate. It does not run when you open Today. The other events of today and
tomorrow are listed below it.

**Priorities** joins the [tasks of the web app](../../web/README.md#tasks) with the open and in-progress task notes in the
personal vault’s project task folders. Overdue tasks come first, then priority and due date. A missing priority inherits the
project’s priority. Click a task, then use the keyboard:

| Key | Action |
| --- | --- |
| J, K or the arrow keys | Select the next or previous task |
| X or the circle | Set `status: done` |
| D | Switch between `open` and `doing` |
| S | Hide the task on this Mac until tomorrow |
| Return or the arrow button | Open the note in Obsidian, or the task’s page in the browser |
| ⌘Z or **Undo** | Write the previous values back |

The context menu also sets or clears `due:` and cancels a task. Sjel writes only `status` and
`due`, as the vault’s Task rules define them. It refuses an edit when the note changed after
Today read it. A task of the web app also changes without a connection: Sjel keeps the change and sends it
with the next refresh. If another device changed the same value first, Sjel saves nothing and says so. Snooze never writes `due:`, because `due:` holds real deadlines only.

Below the tasks, Priorities lists Apple Reminders that are open and due by tonight, overdue
first ([TodayReminders](Sources/App/TodayReminders.swift)). The first time, **Show Reminders due
today** asks macOS for access. The circle marks a reminder done in Reminders; ⌘Z reopens it.
Small to-dos live in Reminders.

**Needs you** combines [security decisions](../../security/README.md#output) with reminders.
The count beside the title adds up each row, so the security rows match the sidebar badge.
If the latest full check failed within 48 hours, **Nightly checks** lists the failures. **Show log** opens [the gate report](../../shell/README.md#build-load).
**Walk me through** opens Needs You at the first decision, one step at a time.
A gap in coverage adds a recovery action. Urgent security decisions and missing coverage cannot
be snoozed. Open **Apps & Security** for the affected projects, advisories, checks and manual
steps. Open **Handled automatically** for background work, upstream waits and report-only items.
The full installed-software inventory loads when you request it, not to draw Today.

**Weekly sweep**, in the **More** menu of the Today toolbar, shows the same list in full: every source, open or clear. It adds the weekly
sources Today leaves out: an unfinished photo batch, the vault inbox and project updates. The
sweep ignores Today's snoozes. Counting project updates runs `security/projects_overview.py`,
so only the sweep does it. Both views read one model,
[`DecisionQueue`](Sources/App/DecisionQueue.swift).

**Finance** sits below the moment cards. It shows the stale accounts and the oldest one's age,
the first [next action](../../finance/README.md#overview), the uncategorized row count, last
month's spending with the change against the month before, and the next recurring charge. A
month not checked against a statement shows "unverified". Today runs
`uv run --directory finance python finance.py overview --json` when it opens and on refresh, at
most once per `FinanceOverviewStore.todayMaxAge`, and keeps the last good result if a run fails
([FinanceOverview](Sources/App/FinanceOverview.swift)). It is the only process that opening
Today starts. The figures stay in the window: Sjel does not log them or pass them to widgets,
Spotlight or a model. **Copy Import Command**, in the context menu of the Finance panel, copies the `ledger-import` line of the first
stale account, to run from the repo root. Click **Finance** to open the [Finance section](#finance).

Play or pause Soundscape directly. Today hides the sidebar player, so the control shows once.
**Scenes** includes Commute and Sleep. Use ⌘K to find command-line tools.
**Summarize locally**, in the same menu, reads Needs You and the next leg
of the [trip](#trip). **Ask Sjel** in the command palette also answers questions about local
projects. Both use local rules and the same decision count and coverage warning as Needs
You. Neither sends questions, project names, trip details or findings to a model.

## Stack

**Apps & Security → Stack** answers which technology to use for a job. `sjel://mac/stack/<name>` opens one technology.

- **List** groups the technologies by area. The search reads the name, the use and the alternatives, so "search text" finds ripgrep.
- **Graph** shows the selected technology between what it connects to and the projects that use it. Tab and the arrow keys move
  between the nodes, Return opens one. Without a selection it shows the areas.
- **Connections** puts one project, tool or package in the middle, with what it connects to around it. A click on a neighbour moves on to it, and
  **Open** shows its page. The search finds another start. The data comes from the homelab, with a copy on this Mac.
- **My Set** groups the repositories by the purpose in the technology notes: chosen ones first, then used ones, then up to five starred ones.
- **Packages** lists every package, tool, app and plugin with its projects, versions, verdict and open findings.
  An arrow behind the count opens the decision in Needs You. A count without an arrow has no open decision, for example because it is snoozed.
- **Map** places GitHub stars, own repositories, forks, contributions and everything in use by topic. Colour marks what is in use, and
  the shape marks what is mine, forked or contributed to. Click a dot for its uses and its similar repositories, with the words that they
  share. Drag or use two fingers to move. Pinch, or use a mouse wheel, to zoom. ⌘+, ⌘− and ⌘⌥0 also zoom, and the arrow keys go to
  the next dot. **Add to Radar…** saves a judgement in the vault. [`security/stars.py`](../../security/README.md#repository-map) makes the list.
- The inspector links to the projects, the security findings and the note in Obsidian. A question mark behind a verdict means that
  an agent proposed it.
- **No note yet** and **Problems** at the end of the list say what the notes leave out.

The notes in the vault own the judgement. [`security/stack.py`](../../security/README.md#technology-list) adds the rest. Sjel runs it when you
open the tab, on **Refresh** and after a scan.

## Finance

Choose **Finance** in the sidebar, the Workspace menu or ⌘K, or click the Finance card on Today.
Six tabs fill the window, in two columns when it is wide enough. Sjel remembers the last tab. You can
correct data and add bank files here. Sjel never suggests or places an order and never moves money. The [Finance CLI](../../finance/README.md) owns every figure and rule.

| Tab | Shows | Command |
| --- | --- | --- |
| Overview | Proposals that wait for you, net worth, its split and its line over time, income and spending per month, open decisions and old data | [`proposals`](../../finance/README.md#proposals), [`worth-history`](../../finance/README.md#net-worth-over-time), and all below |
| Accounts | Account map, accounts by bank, data sources with their age and next step | [`plan`](../../finance/README.md#plan), [`networth --detail`](../../finance/README.md#net-worth), [`sources`](../../finance/README.md#sources), [`overview`](../../finance/README.md#overview) |
| Investments | Target and actual share of each class, companies with leverage, price charts with planned steps, gains, certificates, price falls | [`targets`](../../finance/README.md#targets), [`risk`](../../finance/README.md#risk), [`guide`](../../finance/README.md#guide), `networth --detail` |
| Taxes | Exemption orders, interest, losses, sale plan | [`tax-year`](../../finance/README.md#tax-year), [`sale-plan`](../../finance/README.md#sale-plan) if the accounts file names a plan |
| Spending | Money flows, payments to sort, months, top categories, upcoming charges | [`flows`](../../finance/README.md#flows), [`edit payments`](../../finance/README.md#edit), `overview`, shared with Today |
| Plan | Decisions with their options, investment rules, pending bills | `plan`, `guide`, [`edit values`](../../finance/README.md#edit) |

- **Incomplete** means that an account is stale or missing. **Next** on Overview lists the reasons.
- **Account map:** click a place to highlight its links and see its accounts. A dashed line ends, a dotted line is planned.
  **Show List** gives the same as text. Edit the map and the decisions in `plan.toml`.
- **Target and actual:** the bar is the share that you hold, the mark is your target. Click a class for its holdings.
  **Give a Class** sorts a holding in. The card names the decisions that your plan still lacks, and no amounts to buy.
- **Over time** shows recorded data only. A dashed line goes on with an older value.
- **Companies** are ranked by exposure, so a certificate counts with its leverage. The portfolio table uses market value.
- The price falls are a simple model, not a forecast. The sale plan is an estimate.
- Each command fails on its own: its card shows the error and **Retry**, and keeps the last good result.
- **Open Overview in Rex**, in the toolbar, opens the full terminal report.

### Add files and correct data

- **Add files:** drop CSV or PDF files anywhere on the page, on any tab, or click **Add Files** (⌘O).
  [`inbox`](../../finance/README.md#drop-files) imports each file that passes its checks. The result lists every file.
  A file with an open question shows the fields for it. For a card, type what you owe. A minus means a credit.
- **Sort payments**, on Spending, lists the payments without a category, largest first. **All payments** also lists the sorted ones.
  Choose a category or type a new one, such as `Food: Bakery`. If the merchant has more unsorted payments, you can sort all of them. The form shows how many and their total.
- **Edit values:** the rules and pending bills on Plan, the pencil beside a planned step on Investments, and the pencil beside a hand-entered value on Accounts.
- **Proposals:** an agent can propose a change. Its card on Overview shows the reason and each value before and after.
  Nothing changes until you click **Accept**. Sjel refuses it when the data changed since the agent read it. Undo also works for **Accept** and **Reject**.
- **Numbers** can use a comma or a dot for decimals. Sjel refuses `1.234`, because it has two readings.
- **Undo:** the bar at the bottom takes back the last change. **Recent Changes**, in the toolbar, lists the earlier ones. Only the newest can be undone.

Sjel saves one change at a time and then reloads only the figures it affects. A change reaches the command as a file with
0600 permissions, which Sjel removes when the command ends. [FinanceEditor](Sources/App/FinanceEditing.swift) runs the changes,
[FinanceIntake](Sources/App/FinanceIntake.swift) keeps the files and answers of one drop, and
[FinanceAmountInput](Sources/App/FinanceAmountInput.swift) reads the numbers. Tests pass a `FinanceEditor.Client` and never start the command.

### Loading

The commands run when you open the section, at most once per `FinanceOverviewStore.todayMaxAge`,
and on **Refresh**. The figures follow the privacy rule of the [Today card](#today).
`sjel://mac/finance` opens the section.
The code is in [FinanceView](Sources/App/FinanceView.swift) and the `Finance*Tab.swift` files beside it.
[FinanceMapLayout](Sources/App/FinanceMapLayout.swift) places the map and
[FinanceSankeyLayout](Sources/App/FinanceSankey.swift) the money flows.

## Photo Review

1. Open **Sjel** from `~/Applications` and start **Photo Review**.
   Choose a smaller batch in the size picker for a quick pass. The picker applies
   to the next new batch, not a saved batch. If you haven't granted Photos access in
   Permissions, Sjel asks when you start the scan. Hidden items and Shared Albums are excluded.
2. Start in **Suggested**. Use **Similar groups** to compare variations of a moment
   and **References** to judge screenshots and possible reference images for usefulness,
   even when they also belong to a comparison group. Confirmed Photos bursts stay together.
   Whole-library review groups visually similar shots within 120 seconds; album review
   widens that window to the same calendar day, still within one batch (not across
   batches), so pick the largest batch size (**200 items**) when culling an album.
   One-click **Keep Suggested & Discard Rest** is available only on confirmed bursts
   and tight-window visual matches, not same-day album groups.
   To clear a large album, choose **Lowest score first** in **Review Albums…**. Sjel scores
   every still once with Apple Vision (`VNCalculateImageAestheticsScoresRequest`), keeps the
   scores in `scores.json` next to the session, and pages the album weakest first. Similar
   shots then rarely share a batch, so use **Newest first** for burst and similar-group work.
   Each card shows its score from 0 to 100. **Check image quality** collects stills at 35 or lower.
   Vision's keeper and quality hints are suggestions, not decisions. Blink and smile
   hints come from CoreImage `CIDetector` running on the analysis preview, so small
   faces in group shots are unreliable. Use **All** to
   browse without the suggested order. Videos have duration, not a quality score.
3. Use the arrows to move, **K** to keep, **H** for **Undecided**, **T** for **Keep for now**,
   **D** to flag a discard, **S** to skip, and **⌘Z** to undo a batch mark. Use **Compare Group…**
   or **Space** for zoom and side-by-side review. In group review, **Keep Lead & Next**
   marks only the left-hand candidate; **Next Group** moves on without another mark.
   Compare plays available video and Live Photo motion inline. If necessary, opt in to
   **Fetch iCloud previews** and reload. For screenshots and reference images, **Extract Reference
   to Vault** runs accurate Apple Vision OCR, drafts a title, summary and tags on-device via
   `FoundationModels` (with a local fallback), saves a Markdown note to `Inbox/` without
   overwriting existing notes, and can mark the photo `Discard?` in the active batch.
4. Open **Review Later…** to revisit temporary keeps from any batch. Give an item an optional
   review date to move it into **Due for review** on that day, or leave it in **No date set**.
   The main screen counts only items due for review.
   There are no notifications or automatic removals. **Remove from Queue** leaves Photos and
   any batch mark unchanged; **Undo Queue Change** can undo a queue edit in the current window.
   Queued items are not included in album handoff while they are set aside.
5. **Preview Albums…** is a separate, explicit handoff for batch marks. **Review discards
   in Photos** is off by default. If you enable it and confirm, Sjel puts the candidates
   in a new unshared album. Albums sync to your devices if iCloud Photos is on. Sjel never
   deletes assets or changes an existing album. Delete candidates only in Photos, if you choose.
6. **Continue review** resumes the saved batch after quitting. Before **Next older batch…**
   or **Restart from Latest…**, the finish summary counts the marks that would be replaced,
   the items held in Review Later, and any eligible for album preview. **Continue without
   album** never changes Photos. If the next batch can't be saved, the current batch and
   its undo history stay in place.

`~/Library/Application Support/Sjel/PhotoReview/` holds the active batch in `session.json`
and the independent queue in `review-later.json`. On first launch Sjel moves a leftover
`Smiverk/PhotoReview/` folder there. The queue stores Photos IDs, capture time,
media type and review dates; it doesn't copy originals, store thumbnails, or sync.

### Review a folder

In **Photo Review → Review Folder**, choose a directory of local loose files. **Single-Level Pairs**
steps through one folder in batches and compares within each batch. **Indexed Tree** recursively
indexes subfolders into a persistent local JSON index (reusing SHA-256, capture date, GPS, and
visual/audio match keys for unchanged files) to find duplicates across folders. **Event Clusters**
groups loose videos (and optionally stills) by day, time gap, and GPS proximity. Explicit opt-in
**Import to Photos…** uses `PHAssetCreationRequest` to copy selected files into Apple Photos while
preserving capture dates and GPS without deleting or moving the source files. **Reviewed — Keep Both**
hides a pair until you choose **Show reviewed**; it never removes either original. Reopen the
same folder to resume. If its inventory changes, review restarts at the first batch and keeps
marks for unchanged pairs. The small progress files are local application support state.

Same-stem RAW/JPEGs and sidecars stay with their group; matching Live Photo content identifiers
also link renamed still/movie components. Companion names are shown with the comparison, not
used as proof of duplicates. The reviewer does not need Photos access or import anything.

- **Same file bytes** means a whole-file SHA-256 match. Matching preview pixels or a Vision match is weaker: capture metadata, originals and sidecars can still differ. The comparison shows capture timestamps when present and a Vision quality hint for stills.
- Video review samples from the start and across the clip. Matching every sampled time requires agreement in both Vision and the decoded frame pixels. Matching frames do not prove the videos are interchangeable; a separate label compares a short decoded audio sample when available.
- Video previews apply the track's orientation. If an old clip has no correct orientation metadata, use **Rotate Preview**. This rotates only the display. **Open Original** opens the local file for playback.

### Trip journals

1. In **Photo Review → Trip Journal**, choose an existing plan under `Atlas/Events/Trips/`.
   Sjel starts with its dates, if set. Use **Photo Sources…** to adjust dates or add regular
   Photos albums. The grid combines the sources without showing the same Photos asset twice.
2. Compare similar shots, then use **Add to Journal** (or **J** in the grid). Use **Next Batch**
   to keep going. Each trip's shortlist and batch stay on this Mac across launches; **Library Review**
   and its Keep/Undecided/Discard marks are separate.
3. Open **Shortlist → Check Originals**. The preview shows what's new by day, what's already
   attached, and which originals aren't ready. The first check is local only. Use **Download &
   Recheck** if an original needs iCloud, or explicitly choose to save only the ready photos.
   When GPS points to one saved place nearby, you can opt in to a journal link. The places come from the web app, or from their copy on this Mac.
4. **Save to Journal**, then **Open in Obsidian**. The note goes to
   `Journal/Reflections/<trip> — Trip Journal.md`, with originals in its local
   `Assets/<trip> — Trip Journal/` directory. The gallery groups photos in the plan's calendar
   time zone when supplied, otherwise in the Mac's time zone at first import. Saving again skips
   identical originals. It won't overwrite a manually edited generated gallery, change the
   trip plan or map, edit other journal text, or modify the Photos library.

Embedded metadata, including GPS, stays in the byte-for-byte originals. Live Photo motion and
alternate originals are included when Photos provides them; standalone videos aren't selected.
`trip-photos.json` records original names, hashes, and the capture dates and locations reported
by Photos (not the complete Photos library record). Formats such as HEIC get a separate JPEG for display when macOS can decode
them. Otherwise the journal links directly to the original. The exported originals and locations
are saved in your iCloud-backed vault.

## Document Review

Choose **Documents** in the sidebar or Command Palette and open a PDF. Compare adjacent
pages, review any proposed cuts, and inspect page text, filing hints, and on-device
`FoundationModels` filing suggestions (suggested date, counterparty, target folder, and
export filename, with a local fallback). Scanned pages use local Apple Vision. Export verified
searchable copies or copies without added OCR; the original stays put. See
[Vault intake](../../vault-intake/README.md) for limits and the optional export fallback.

## Mail

**Review → Mail** turns mails into records and clears the inbox. `sjel://mail` opens it. [`mail-triage`](../../mail-triage/README.md#mail-review)
prepares the list with fixed rules, and you confirm each action.

1. Choose **Load Mail**. Sjel reads the newest `MailReview.limit` inbox threads with their text through `gwscli`. Only this action loads messages.
   The mails stay in memory. Sjel sends them to no model and never sends a mail.
2. Check the suggested result: **Task**, **Event**, **Gear**, **Booking**, **Note** or **Nothing**. Correct the fields and save.
   A task and an event keep the mail as their link. Gear and a note keep it in the text. A booking [goes into a trip](#bookings).
3. **Archive** opens when the result is saved or when you choose **Nothing**. **Keep** leaves the mail in the inbox.
   **Move to Trash** is in the **More** menu and says why it is closed for a mail.
4. **Archive** confirms one Inbox label change per selected message. **Undo Archive** confirms the reverse for messages that moved.
   Neither choice grants lasting permission. If an action fails, the error names the last step you can undo.
   After **Load Again**, undoing an archive checks the restored mail for existing records before offering to save it.

Letters and arrows control Mail when the message list has focus. In a field, they edit the text.

| Key | Action |
| --- | --- |
| Escape | Return to the message list and keep the draft |
| J, K or the arrow keys | Select the next or previous mail |
| T, E | Open the task or event form. If that form is already open, save it |
| ⌘Return | The main button: save, then archive |
| A | Archive |
| ⇧K | Keep |
| ⌘Z or **Undo** | Take the last step back. An archived mail returns to the inbox, and a saved record goes. A note stays in the vault |

A mail shows as plain text, without pictures and links. A login mail shows no text at all. When a record already has the link of a mail, the page says so and saves
no second one. Without the homelab, a record waits on this Mac and goes out with the next connection.

Choose **Settings → Connections → Sign In…**. Allow Sjel to use the Google Desktop client in Keychain.
Choose the Google account in your browser and review access to your email address and Gmail.
Google's [modify permission](https://developers.google.com/workspace/gmail/api/auth/scopes) includes sending. Sjel only reads, labels, archives, trashes and restores mail.
Sjel checks the browser reply and account, saves the refresh token in the local Keychain and [checks read access](../../mail-triage/README.md#mail-review).
No terminal needs to stay open. The app renews access when needed. **Reconnect…** keeps the saved account.
**Sign Out…** removes this app's sign-in and clears the review and its undo history. Google retains the grant.

For initial setup, use a [Desktop OAuth client for the Workspace CLI](https://developers.google.com/workspace/guides/workspace-cli).
Keep its secret in a local generic password item in Keychain.
In `~/.config/sjel/gmail-client.json`, set `clientID` to the public Desktop client ID.
Set `service` and `account` to that item's Keychain identifiers. Keep the secret out of the file.
The [browser flow](https://developers.google.com/identity/protocols/oauth2/native-app) uses PKCE and a temporary loopback listener.
Sjel passes only a short-lived access token through a pipe. The terminal CLI keeps its own sign-in.

Choose **Load Mail** in Mail when ready. The sender rules must be in `~/.config/sjel/mail-triage.json`.

### Bookings

A booking becomes a leg or a stay of a trip, with the mail as its source. The form shows what the [rules](../../mail-triage/README.md#mail-review)
could read. Correct it, then choose **Add to Trip**.

- **Trip:** Sjel proposes the trip whose days hold the booking. Of several, the shortest one counts. Choose another trip or **Keep as a Task** in the same menu.
  A trip takes only a booking on one of its days.
- **Without a trip on that day** or without the homelab, the booking waits as a task, with its day and price.
- **Clocks:** when the trip has another time zone than this Mac, each time of a leg names its clock. The clock of the trip comes first, so check the way there.
- **Result:** the page names the trip and links to the booking in the planner. **Undo** takes it out again while nothing else changed the trip since.
- **Once:** Sjel finds a mail that is in a trip already and does not add it again. One mail gives one booking here. Add a way back in the same mail in the planner.

## Calendar Review

1. Open **Calendar Review** and choose **Scan Calendars**. macOS asks for full Calendar access
   because reading events requires it. The review covers today and the next 89 days, using
   the accounts already connected to Apple Calendar. Confirm that the Google calendars you
   expect are listed; Sjel doesn't connect to Google directly.
2. **Calendars** groups events by calendar and account. **Duplicates** flags personal one-off
   events with the same title, start and end. These are suggestions, not proof of duplicates.
3. In **Move Preview**, choose two editable calendars you manage in one account and enter a
   title fragment. Recurring events, guest events, invitations and flagged duplicates are
   excluded. This previews only; it doesn't move, edit, delete or create anything.

4. **Obsidian Preview** compares the scan with frontmatter in the vault's **Atlas/Events** folder.
   It skips proposals, undated notes and tasks. A title and schedule match is enough to avoid
   proposing another copy. Missing times or conflicting matches go to **Needs Review**.
   **Travel Changes** also checks explicit confirmed Flight and Train tables in planned trip notes.
   It matches service code (flight or train number) and both times; it flags a possible stale booking only when the
   table explicitly says which flight or train it replaces. Use **Check in Google Calendar** to
   search for the flagged service code in your browser. Apple Calendar can still display
   an item deleted from Google. The link sends only the service code, and only if clicked.

Use this table form in a planned trip (leave **Replaces** blank unless confirmed; replace `Flight` with `Train` for rail legs). Include
the local UTC offset at each airport or station; these are not interpreted as Mac-local times.

```markdown
| Flight | From | To | Departs (ISO 8601) | Arrives (ISO 8601) | Replaces |
|---|---|---|---|---|---|
| XX 125 | Origin | Destination | 2027-01-12T19:50+00:00 | 2027-01-12T22:10+01:00 | XX 124 |
```

The review doesn't read booking email, infer replacements, or change anything.

A planned note with no existing match is **Ready to Add** only with an explicit
`calendar_sync_id` (a unique UUID) and a complete schedule: `calendar_all_day: true` for
date-only plans, or timed `date_start` and `date_end` plus an IANA `calendar_time_zone`.
Existing Obsidian event links may carry that UUID as `calendar-sync-id` to survive a note rename.
A ready result is a preview, not a queued write.

**Compare .ics…** is separate from the 90-day scan. Choose local `.ics` files and select the
connected calendars to check (for Google, select its calendars by account label). Sjel
reads small windows around the exported dates. It checks UID and schedule first, then title
and schedule; multiple possible matches or a UID with a different schedule are ambiguous.
Recurring instances, cancellations, unsupported time zones and `DURATION` events need review.
Dates without a time zone use the Mac’s time zone. An all-day export with an equal start and end
is compared as one day and marked in the results. Not found means no match in those local
windows; it does not prove an event is missing from Google’s server. Limits: 30 files, 4 MB per
file, 500 events total. Nothing is imported or changed.

In **Shortcuts**, Sjel's **Compare Calendar Exports** action uses the same comparison.
Open Sjel and grant Calendar access first. Add the action to a shortcut, pass the `.ics`
files, and explicitly select the target calendars. The action returns counts only. To run a
configured shortcut from a terminal, use `shortcuts run "Name of your shortcut"`; for dynamic
files, connect Shortcut Input to the action and pass files with `--input-path`.

Sjel keeps the reviews in memory and doesn't save event details or the move rule.

### Calendars and contacts from the terminal

[`apple-data`](apple-data) reads the calendars of this Mac, creates or changes a single event after a preview, compares `.ics` files and
finds a contact by name. It needs no installed app and no sign-in of its own. `./apple-data --help` lists the commands.

- macOS asks once for access, in the name of the terminal app. `./apple-data status` shows the answer without asking.
- Apple Calendar does not tell who owns a shared calendar. So the command can change events in every calendar with `canChange`, also
  in one that another person shares with write access.
- `create` refuses an event that the calendar already has, so a repeated command does not add it twice.
- The command shows only the calendars that are switched on for the account in Calendar.

`./apple-data --test` checks the rules without a real calendar or contact.

### Direct Google Calendar access from the terminal

Agents use `apple-data`. This command stays until 2027-01-09 (private notes), to compare both.

Use [`google-calendar`](google-calendar) when Google is the source of truth. It does not
require the installed Mac app, Apple Calendar, Shortcuts or Accessibility access. Run
`./google-calendar --help` from this folder; it builds a signed macOS command using local
Xcode tools and the same code-signing identity as Sjel.

**Connect as the account owner.** [Enable Calendar API](https://console.cloud.google.com/apis/library/calendar-json.googleapis.com)
if it isn't already enabled in the project. Create a dedicated **Desktop app** [OAuth client](https://console.cloud.google.com/auth/clients).
For a new single-user project, choose [Personal mode](https://console.cloud.google.com/auth/overview/personal)
to avoid the seven-day token expiry of external **Testing**. Leave existing clients and their grants intact.

```sh
./google-calendar connect
./google-calendar calendars
```

Paste the **Client ID** at the prompt, or save it ahead of time with `./google-calendar configure CLIENT_ID`
so reconnects can skip that prompt. Configure stores only the public ID in a separate Keychain
entry; it does not authorize the account. `401 invalid_client` on the Google sign-in page means
Google did not recognize that ID; recopy it from the client in the correct project. Enabling
Calendar API is a separate step and does not create an OAuth client.

Approve calendar-list and event reads, plus event writes **only on owned calendars**.
Confirm the correct Google account in the consent screen. If Google requires the Desktop
client secret, repeat with `connect --with-client-secret` and enter it at the hidden prompt,
not in a command, chat, or file. The command stores the refresh token and optional secret
in Keychain. `./google-calendar disconnect` revokes the grant and removes its Keychain entry.

- `events` reads the next seven days on your primary calendar. Use `--calendar`, `--from`
  and `--until` to read a specific calendar and bounded range.
- `compare --calendar CALENDAR FILE.ics ...` reuses the same parser and matcher with Google
  data, returning counts only. Repeat `--calendar` or explicitly use `--all-readable` instead.
  The request sends calendar IDs and date windows, not file contents, titles or UIDs. A miss
  means no match near the exported date on the checked calendars, not a full-history search.
- `create` and `update` first return a **preview**. Check it against the requested change,
  then rerun the exact command with `--apply` and the preview's `applyToken`. It checks calendar
  ownership, binds the token to the proposed values and uses `If-Match` on edits so a newer event version is
  not overwritten. It does not modify guests, recurring events or events organized by
  others. No delete, move, import or bulk write command. Use an exclusive end for all-day
  events and an explicit UTC offset for times.

`./google-calendar --test` exercises the client against synthetic responses, without
credentials or live calendar access.

## Rooms

In **Rooms**, choose a flat’s `Areas/Housing/<flat>/Scans` folder in the Obsidian vault.
Sjel lists the dated iPhone scans, counts detected walls, doors, windows and
objects from `room.json`, and opens `room.usdz` in Preview or the flat note in Obsidian.
It doesn’t edit, index or copy scans. If a file is only in iCloud, download it in Finder and
refresh.

The Mac and iPhone share the Swift format for `objects.json`. It records width, height and
depth in metres. The reader accepts older sidecars with implicit metre units and the
historical `roomplan-capture/v1` draft. Duplicate IDs, invalid dimensions or incompatible
units produce a diagnostic on that scan and suppress furniture matching. A valid empty list
displays “No furniture detected.” The validation rules adapt the archived Sjel
`crates/roomplan-contract` at revision `4d313984`.

**Furniture** lists the objects RoomPlan detected, from `objects.json` (iPhone scans) or
`draft.json` (the scan imported from the original Sjel). For each object, **Link item…** proposes owned
items with a similar footprint (`width_cm`, `depth_cm`). Fittings such as the oven or sink
get no proposals. Picking an item sets `location` to the flat note and `scan_object` to
`<flat>/<scan>/<object>` in that item. Nothing else in the item changes, and
nothing is linked without a pick. **Unlink** removes `scan_object` and keeps `location`.

**My items** shows your own 3D models in the room. A linked item with a `.usdz` in
`Atlas/Items/Assets/<item>/` stands at the position of its object, on the floor and in its real
size. Its RoomPlan box is hidden. Sjel turns the model by 90° when that fits the box better.
It cannot know the front, so use **Rotate 90°** to correct it. The rotation is an app setting and
does not change the item. The list also shows which linked items have no 3D scan yet.

**Inside** puts the camera at eye height in the room. Drag to look around. Move with W A S D or
the arrow keys, and change the height with Q and E. Esc goes back to the view from outside.

### Photoreal view

The iPhone records photos during a room scan. The Mac trains a Gaussian splat from them.
Captures are private and large, so they stay in `~/Library/Application Support/Sjel/Captures`
([format](../../rooms/Sources/RoomsKit/CaptureFiles.swift)) and never go into the vault.

To extend an existing splat, choose **Add Apartment Scan** on the iPhone with **Photos** on.
Save the scan, unlock the phone and wait for the plan to appear on the Mac.
Select the flat in Rooms and choose **Refresh Apartment**. You can leave Rooms while it runs.
Sjel [aligns the scans](../../room-capture/README.md#add-a-walk-to-an-existing-splat) and skips training when the inputs match.
It syncs only the combined plan and compressed splat to the configured private web app.
Open **Captures** for progress, **Cancel** or **Show Scan**. **Retry Sync** sends the result without training again.
The toolbar reload button only reads the local plans.

For the first training or a manual import:

1. Open the **Captures** tab in the Rooms inspector.
2. Click **Pull from iPhone** to copy all captures. The circular arrow reads the list again.
3. Click **Check** to see problems before you train. Warnings appear in orange below the capture.
4. Click **Train**. You can leave Rooms while it runs. **Cancel** stops the trainer too.

These buttons use `room-capture/room_capture.py` and `web/send-scans` from the checkout. **Tool output** shows the log.

A trained room gets a display picker:

- **Model**: the RoomPlan model.
- **Photoreal**: the splat.
- **Both**: the splat with the RoomPlan edges on top. Use it to judge the alignment.

Inside a photoreal view, the camera starts near a recorded viewpoint when suitable poses are available.
Wide windows narrow the vertical angle to keep more of the view within the photographed area.

The splat has no separate objects. Measurements, fit checks and links always use RoomPlan. Your
own item appears together with the photographed one. Sjel shows at most `SplatPLY.defaultLimit`
splats. It leaves out the faintest ones and says so. RealityView darkens a splat, so
[RoomScene](Sources/Rooms/RoomScene.swift) corrects the colours. Check that correction again after a
major macOS update.

### Gear

**Gear** shows the items of the [web app](../../web/README.md#records), with a copy on this Mac and their files from `Atlas/Items/Assets`.
The address is in `~/.config/sjel/web-url`. `SJEL_WEB_URL` overrides it. With a test vault in `SJEL_VAULT`, only `SJEL_WEB_URL` counts.
**Group: Room** groups them by `location`, then by the shelf or box in `container`.
An item without a room takes the room of its shelf. **No Room** shows the items that still need one.

Click an item to edit its details, with **Room** and **Shelf or box**. ⌘-click or ⇧-click selects several items. Choose a room or a
shelf in the bar at the bottom, then **Move**. **Undo** (⌘Z) takes the move back. A move made offline has no undo.

**Wishlist**, **Packing** and **Packing & Wish…** work as [on the iPhone](../../ios/Sjel/README.md#gear).

### Rebuild an item in higher detail

In **Gear**, select an item whose scan photos are on this Mac. **Rebuild in Higher
Detail** builds the model again with **Medium** or **Full** detail. It saves
`<item> <date>_detailed.usdz` beside the iPhone model. Sjel then shows the detailed model. It never replaces a file, so one item gets at most one
detailed model per day.

## Media

**Playlist**: Open Music on this Mac. Paste a YouTube video or Spotify track
link, or choose a local audio file. **Paste Link** starts review; if you paste into the
field, press Return or click **Review Link**. Check the track, choose an existing
playlist, and click **Add to Music**. Sjel reuses a verified local track when it can.
Spotify supplies track details, not audio: when no verified copy exists, confirm a
possible local match or supply the matching audio yourself. A Music subscription isn’t needed.

The playlist picker requires the local `interceptor` CLI and macOS Automation access to
Music. Sjel checks the destination and track again before adding, avoids duplicate
playlist entries, and leaves the current playback queue alone. If Music has the target
playlist queued or can’t identify its queue, choose **Controls → Stop** in Music before
retrying. Pausing isn’t enough. Local imports keep the original file and embedded tags
and artwork. New YouTube imports use available source artwork. If an import can’t be verified, check Recently Added before retrying.

**Spotify Queue** shows verified local files, pending playlist work, and recent results
from [the Music worker](../../music/README.md#queue-songs-for-one-background-worker).
Open Music and connect Proton VPN. Choose a queue, then click **Start next batch**. Sjel limits
the request to the songs still available and the unused daily allowance across all queues.
Choosing a queue does not start a download. **Resume** continues the existing request and
recovers a pending import. **Stop** clears the remaining request after the current song.
Finish or stop the batch and resolve any pending file before switching. Register each queue
once with `music/music queue setup --name` in the checkout.

**DJ Set** imports a set as cuts into its own playlist in the Music folder **DJ Sets**
through `music set` ([Music](../../music/README.md#import-a-dj-set)). Paste the link and click
**Find Tracklist**. Sjel reads the chapters, the description and the top comments, and fills in
the set name and DJ from the video. Choose the style folder, check the tracklist, and click
**Import Set**. **Stop** ends a running step.

When the video has no tracklist, **Identify with Shazam** downloads the audio into the music
cache and sends a 12-second sample every 30 seconds to the Shazam catalog. One song over several
samples becomes one track. A start time is where the first sample places the beginning of the
song, so it is an estimate: correct it before you import. Shazam matching needs the ShazamKit
App Service on the App ID `io.github.larsboes.sjel.mac` in the developer account
([Apple](https://developer.apple.com/help/account/configure-app-services/shazamkit)). Not tested
yet with the App Service turned on.

**Video** and **Audio File** still save to a folder without importing into Music.
Choose a link or drop a local file, then review the output name and destination. Video takes a
YouTube video or an Instagram reel or post, logged out and without cookies. A blank name gives
`youtube-<id>` or `instagram-<id>`, so a second save of the same link stops at the existing
file. Instagram links save to `~/Movies/Reels` unless you pick a folder; that folder must exist.
The [reels CLI](../../reels/README.md#download-a-reel) uses the same folder and names.

Every link download needs Proton VPN connected (`MediaWorker.downloadVPN`). Video checks it
itself; the YouTube audio paths get the check from `music/music`. Without the VPN, the
download stops before any request and shows the reason.

`sjel://media?url=<link>` opens Media → Video with the link filled in. Nothing downloads until
**Save Video**. To get it in the Share menu, make a Shortcut that receives URLs from the Share
Sheet and opens `sjel://media?url=` followed by the URL-encoded input.
Audio saves as tagged M4A; online video saves as MP4 and local video is copied unchanged.
Nothing is overwritten.

Only save media you’re allowed to download. Sjel doesn't read browser cookies, sign in,
accept playlists as input, install dependencies, or use the vault or Photos library as a
source or destination. Online downloads need `yt-dlp` and FFmpeg; audio inspection and
preparation also use `ffprobe` and system Python. If a site can’t supply media, choose an
authorized local file instead. Let an active job finish or cancel it before quitting.

## Apps & Security

Lists installed apps with their code signature, Homebrew packages with available updates, and
launch agents. The Security Scan tab and the daily brief read the same [report folder](../../security/README.md#output)
as `security/scan.py`. The dashboard and verdicts stay in `Areas/Digital/Security/` in the vault.
The app runs no scanner of its own. **Run Scan** runs the script, **Review Findings**
opens a Rex pane with `security/review --no-scan`, and **Dashboard** opens the vault note.
**Needs You** shows incomplete results if the scan has errors or the digest is missing or incomplete.
Use **Run Full Scan** to refresh the evidence without applying updates. A targeted rescan moves
the scan time but not the scope times, so the "Scanned …" line then also names the oldest scope.

During an autopilot run, Needs You shows the current step, its number, the elapsed time and the
time left by the last run's duration. It reads the autopilot's progress file, so a scheduled run
shows too. The list stays readable; its buttons wait for the run to end. Several manual fixes in
one project share one card: the reason appears once, and **Prepare All with pi** prepares the
branches one after another.

**Projects** and **Security** show one line per row. Click a row for its evidence and actions in the inspector.
The scan digest decides what is under **Action Needed**. **Other Findings** lists what can wait.

A target's inspector has **Verdict…**. The sheet shows the version, the bundled
packages with their fixed versions and the usage evidence from `remediate.py verdict-draft`, and
**Use the facts above** copies them into the reason. **Reopen when <version> changes** pins the
verdict: a scan of another version reopens the target. The agent buttons (**Review Findings**,
audits) are split buttons: a click starts the default agent, and the menu starts pi, Claude Code
or agy and makes that agent the new default.

Verdicts that lapsed for the same reason (the revisit date passed, or a new version is installed)
share one entry. Open it to see each one, or click **Go Through** to start the walk-through at the
first. Urgent findings and changed signatures keep their own row.

### Navigate, inspect and walk through

Every place has a `sjel://` link ([routes](../../sjel-kit/README.md#routes)). **Back** and
**Forward** in the toolbar (⌘[ and ⌘]) step through the places you opened. Clicking a package
name in Projects opens `sjel://mac/packages/<name>`. The inspector column then lists every
project with an open update of that package: versions, who acts and why, the advisory and the
release notes. Clicking a Needs You row opens the decision in the inspector, with why
it needs you, what to do, the evidence and its actions. A project opens as `sjel://mac/projects/<name>`
and a target in Security as `sjel://mac/security/<name>`, so Back returns to the item before. A link to a target
under **Action Needed** opens its finding. A link to an item that a filter hides changes the filter. A path bar above the page (for example
Today › Mac › Projects › zod) leads back up. Closing the inspector returns to the page.

**Walk Me Through** on Needs You shows one decision at a time, with its own actions and one line
of what to do. **Skip** (→) leaves the item in Needs You and goes on, **Previous** (←) goes
back, and Esc ends the walk-through. An item you settle leaves the list, so the same step then
shows the next one.

### Ports & Services

**Ports & Services** runs [`security/services.py`](../../security/services.py) on open and on ⌘R. It lists
listening ports, launch agents, Login Items and Homebrew services, and the processes that are running.

Each refresh reads [macOS authorization](https://developer.apple.com/documentation/servicemanagement/smappservice/statusforlegacyplist%28at%3A%29)
for launch agents and daemons. **Allowed** can appear beside **Stopped**. Permission and activity are independent.
**Permission unknown** means macOS could not identify the service or returned an unfamiliar status.
Expand a helper group to inspect individual paths and actions. Searching shows matching helpers directly.
Sjel groups its own jobs by the program that runs them. Group counts refer to jobs, not app switches.

**Open Login Items** opens System Settings even when Sjel cannot list Login Items.
If macOS restricts the [background inventory](../../security/README.md), Sjel asks System Events for **Open at Login**.
If you denied access, enable System Events for Sjel in **Privacy & Security → Automation**, then press ⌘R.

**Memory by App** sums resident memory and CPU per app over its processes (`AppUsage`, the largest
`TOP_APPS`). **Dev Processes & Attention** also shows two kinds of process:

- **Program deleted:** the process's program file no longer exists. The tool was probably removed while
  the process kept running.
- **Agent-started:** a child of a Claude Code background shell (`AGENT_SHELL_MARKERS`) that has run longer
  than `AGENT_CHILD_HOURS`. Probably a forgotten dev server.

**Stop** sends SIGTERM after a confirmation. `services.py stop` checks the process name again and refuses
macOS and Sjel processes. Quit apps in the app itself.

### Hardware guard

While Sjel runs, it pauses background work when the Mac runs on battery, and resumes it
afterwards. macOS manages the temperature, so heat pauses nothing. [`security/hardware_guard.py`](../../security/hardware_guard.py) owns the rules
(`RULES`, `LOW_CHARGE`) and sends SIGSTOP and SIGCONT. `HardwareGuard` reports
the power source on each change and every minute. It skips the check while
the Mac is on AC power and has nothing paused. It posts a
notification when it pauses or resumes work.

| Condition | Pauses |
|---|---|
| On battery | The local LLM runner (Ollama) and the Music queue worker, with their child processes |
| On battery below `LOW_CHARGE` percent, until `RESUME_CHARGE` | The above, plus processes started by agent shells |

It pauses only these process trees, and never Sjel, macOS processes or its own callers. It records each
process it paused and resumes only those, so a PID that names a new process stays untouched.
Quitting Sjel resumes everything. `python3 security/hardware_guard.py status` prints the
current pause and its reasons.

### Package maintenance

**Inventory → Global → Homebrew** lists updates with their risk. Tick packages for **Upgrade Selected**, or open
one to snooze its update. Each upgrade shows a preview first.
Run `brew update` to refresh metadata before reviewing the list. Upgrade Homebrew's npm
through the `node` formula: installing npm itself globally into the Homebrew prefix replaces
Homebrew's copy, and a later Node upgrade overwrites it.

**Global** also lists what other package managers own, next to Homebrew:

- **uv Python:** interpreters under `uv python dir`. **Uninstall…** runs `uv python uninstall <key>`.
  Homebrew and system Pythons are not listed; their owners manage them.
- **App Store:** `mas list` and `mas outdated` (`brew install mas`). Without `mas` the group is empty.
  **Open App Store Updates** appears when an update is available; Sjel does not install App Store updates.
- **Extensions:** Zed extensions, VS Code and Cursor `extensions.json`, and the main vault's Obsidian
  plugins with their enabled state. Manage them in the editor; Sjel only reveals the folder.

An app gets **Uninstall Cask…** only when Homebrew reports that the cask installs the app at that path.
Any other copy gets **Move to Trash…**, which moves only that copy. When a cask has the same app, the inspector says why it offers no cask uninstall.

To review reclaimable space separately from dependency removal, run
`HOMEBREW_NO_AUTOREMOVE=1 brew cleanup --dry-run`. Use `brew autoremove --dry-run` to review
formulae Homebrew considers orphaned. That list does not account for scripts, binaries, or
other package managers outside Homebrew.

### Storage Review

In **Apps & Security → Storage**, choose **Scan Storage**. The report shows free space on
the home volume and ranks selected locations by allocated bytes: installed app bundles,
OrbStack’s backing disk, Xcode storage, caches, pictures, local tool state and Trash. Each row
names the owner. Its inspector explains what you would lose, and offers **Reveal** or the app or documentation
that owns cleanup. Review app data, personal files and retained copies separately from
rebuildable caches. The scan never deletes anything. Only [Clean Up](#clean-up-storage) moves something, and only to the Trash.

**Map and List.** The map opens first, because it answers two questions at once: which locations are large, and what comes back
by itself. The list ranks the same locations and explains the changes. Sjel remembers your last choice.
The area of a tile is its size. Its colour and symbol say what removal means (`StorageRemoval`): comes back, check first,
install again, could be lost, or managed by macOS. Space that comes back is teal and stands out. The names above the map
show the size of each group, and a click keeps one group. Tiles without room for a label share one **smaller** tile
(`StorageTile.minimumArea` and `limit`), which opens on a click.

- Point at a tile for its size, owner and change since the last saved scan. Click it for the inspector.
- Double-click a folder, or press Return, to see what lies directly in it. Escape, **Back** or the path above the map goes back up.
- The arrow keys move to the tile beside. VoiceOver reads one button per tile.

Sjel measures a folder when you open it, with the scanner of the report, and keeps the result until the next scan.
Escape stops it. It does not enter links, other volumes, folders that are only in the cloud, or apps and photo libraries.
Folders in `StorageScanner.privateNames`, such as `.ssh`, are not listed or measured there. A line below the map
counts what is left out.

**What grew.** The schedule `local.sjel.storage-history` saves the sizes every day at 12:00 in `~/.local/state/sjel/storage/history.jsonl`
(`StorageHistory.keptDays`). Load it with `shell/schedules/install.sh local.sjel.storage-history`. A later scan shows what changed since the last saved day, and how much
of the used space no listed location explains. The daily job may read less than the app, so a folder counts only when both scans missed the same number of places in it. After a new
location list changes the boundaries between rows, the first comparison shows only the change in free space.
**Unattributed change** includes folders that the scans could not compare.

The total is for the listed locations, not the whole disk or a promise of reclaimable space.
Known cache subfolders are excluded from the parent total; file hard links are counted once.
Sparse files use their allocated size. macOS permissions and skipped mounts can leave a scan
partial; the report shows those gaps. APFS clones and snapshots can keep blocks allocated after
removal. Cloud files are not downloaded.

**Left by a removed tool** rows are data folders of tools in `ToolFootprint.known` whose program
and app are both gone, for example `~/.codex` after the Codex CLI is uninstalled. The header counts
them in the list; search "removed" to find them. Sjel only reveals the folder. Add a row to the table when you
remove a tool that leaves data behind.

**Ignored by git** rows are folders that git ignores in the repositories under `~/Developer`:
build output, `node_modules`, virtual environments and local review runs. Git's ignore rules pick
the folders; Sjel keeps no list of names. `StorageScanner.repositoryRoots` and `repositoryDepth`
set where Sjel looks for repositories, and rows below `ignoredMinimumBytes` are left out. Check
the repository's docs before you remove one: some hold review results that are not rebuilt.

**Add a location.** The app, terminal and daily job read [storage.json](storage.json) from this project.
Add a row with a unique home-relative path, name, owner, kind and guidance. Use a kind from
[`StorageKind`](Sources/AppInventory/StorageScanner.swift). Do not use absolute paths, links or parent steps.
Missing folders are optional. An invalid list produces a scan warning in the app. The CLI refuses to save that scan.
The list only grants measurement, never deletion. A nested row subtracts its bytes from its parent.
Small ignored folders stay in the nearest visible total.

From a terminal, [`storage-report`](storage-report) runs the same scan without the app. It
compiles the scanner sources into `.build/sjel-storage-report` on first use and after a source
change. `./storage-report` prints the largest rows; `--limit 0` prints all of them; `--json`
prints every row with its kind, guidance and scan gaps, for agents. `--days 7` compares with last week, and `--save` saves the scan.
Use `--config FILE` to try a different location list without editing the shared one.

`./storage-report --clean-up` prints the [clean-up lists](#clean-up-storage), also with `--json`. It moves nothing.
`--minimum-mb` sets the smallest duplicate.

For cleanup, [preview Sjel builds](../../shell/README.md#build-cleanup) separately.
Use the owning tool for everything else. A local Photos original does not prove or disprove an iCloud upload.

### Clean Up Storage

**Storage → Clean Up** lists what you may no longer need. Pick rows, choose **Move to Trash…** and confirm. Nothing is picked for you.
**Undo** moves the last items back while they are in the Trash. The space becomes free when you empty the Trash.

| List | What is in it |
|---|---|
| Apps not opened for months | Apps whose last use in Spotlight is older than `StorageCleanupRules.unusedDays`. An app without a date is counted below the lists, because unknown does not mean unused. |
| Old installers | Disk images, installer packages, zip and xip files that lie directly in Downloads or on the Desktop. They arrived, and were last opened, more than `installerDays` ago. A zip file can hold your own files. |
| Duplicates | Files of at least `minimumDuplicateBytes` with the same content. One copy always stays. |

**Left out:** Apple apps, running apps, apps with **Keep**, `~/Library`, hidden folders, files that are only in the cloud, private folders,
Git repositories, vaults, everything inside an app or a library, names with "backup", and every location in [storage.json](storage.json).
To protect another folder, add it there. If Sjel cannot read that list, it shows no items.
Homebrew has to remove its own apps, so Sjel only counts them and links to **Cleanup**.

**Sizes** are what the removal of that one file frees. APFS says how much of a file no clone shares (`StorageScanner.ownBytes`).
A clone or a hard link frees nothing, so it is not offered. On a volume that does not say this, the row has "may share its space with another file".

**The scan** reads files only when they have the same size and the same first and last part. It runs at background priority on one thread and does not
download anything. **Stop** ends it, and it goes on while you look at another page. Before a move, Sjel checks each item again.
What changed since the scan, runs now or has no other copy left stays where it is.

## Agents

**AI Agents** (under **System**) shows whether Claude Code, Pi and Antigravity are wired as
`agents/README.md` in the private overlay describes. It runs `agents/check-setup --json` there and
lists problems first. When an agent's user prompt differs from the source in
`agents/overlay/prompt/`, **What Apply changes** shows the diff and the
primary button applies it to exactly those agents. **Edit** opens the prompt source or the
proposals note. The skill grid lists the skills each agent loads; skills that only some agents
load come first. **About Me** edits `agents/overlay/prompt/profile.md`,
the facts every agent and web assistant gets about you. Save records the review date; **Copy
Web Instructions** copies the block for Gemini, claude.ai and ChatGPT. `sjel://agents` opens the view.

## Build and install

Requires Xcode, XcodeGen and uv. `build.sh` runs `build.py`, a standard-library Python script
that uv starts with an installed Python 3.12 or newer; it never downloads one. With
[xcbeautify](https://github.com/cpisciotta/xcbeautify) installed (`brew install xcbeautify`),
the build shows only warnings, errors and failed tests, and test runs end with a pass, fail and
skip count from the result bundle in `.build/`. Sjel supports only the newest macOS ([supported platforms](../../README.md#supported-platforms)).

```sh
cd ~/Developer/sjel/mac/Sjel
bash build.sh --test
../../shell/release --mac   # the only normal way to install
```

The Mac updater shows the [release plan](../../shell/README.md#preview-a-release) before starting a build.
Cancel to leave the apps alone. If the pushed commit changes, preview again.
Installing a ready Mac build and retrying the Watch use existing builds without another preview.

`shell/release` runs `build.sh --install` in the release checkout. In any other checkout, `--install` is refused
([rules](../../AGENTS.md#release-the-apps)). The built app names its `SjelRelease` and `SjelCommit` in `Info.plist`.

`--test` runs the package tests, the `SjelTests` bundle in `Tests/`, then the installer tests
in `Tests/test_build.py`. `--test-app` leaves out the package tests. `--test StorageCleanupTests` runs only the named test classes of the app.
The [build slot](../../shell/README.md#build-load) runs one build at a time. macOS manages temperature.
Only fast mode runs the separate `TEST_GROUPS` concurrently. The bundle links
the code of the Debug app (`Sjel.debug.dylib`) and does not launch Sjel. Add a test as a
`@Test` function in `Tests/`. A new file needs `@testable import Sjel`; no file list to update. Run `bash build.sh` to build the Release
app and widget before you call a UI change done.

Run `bash build.sh --test MailKeyboardTests` in `mac/Sjel` to check Mail shortcuts.
The tests send keys to a hidden window with the [sample inbox](../../mail-triage/tests/sample-queue.json).
They check typing, Escape, list navigation and draft retention without Gmail.

`MusicInboxTests.liveMusicLibrary` reads the real Music library and is skipped by default.
Run it with `TEST_RUNNER_SJEL_MUSIC_LIVE=1` (or a Spotify link as the value) in front of the
`xcodebuild … -only-testing:SjelTests/MusicInboxTests test` command from `build.py`.

Xcode registers each app that it builds with macOS. `build.py` removes these copies from the register after each build, because a `sjel://` link
could otherwise open a second Sjel. A build in the Xcode app does not do this: run `bash build.sh` once after it.

The installer signs and registers `~/Applications/Sjel.app` with Hardened Runtime enabled, without opening it or
changing the Dock. It uses the Mac’s sole Apple Development identity if one is available,
otherwise an ad hoc signature. Set `SJEL_SIGN_IDENTITY` to override.
`--install` refuses while a Sjel night runs on this Mac ([night guard](../../soundscape/README.md#night-guard)).
If Sjel runs, `--install` asks it to quit (as Cmd-Q does), and the update helper installs the build
and reopens Sjel. The command returns once the new build runs; the helper logs to
`~/Library/Logs/sjel-update.log`. The installer preserves
the previous copy on update and prints its path. It refuses to replace an app with another
bundle ID. On a Mac that still has the app installed before 2026-12-11
(`io.github.larsboes.smiverk.mac`), quit it, move it to the Trash, and move the JSON files from
`~/Library/Group Containers/52Q4FQ5XN8.io.github.larsboes.smiverk` to the
`52Q4FQ5XN8.io.github.larsboes.sjel` container before the first launch.

Sjel enables Hardened Runtime (`ENABLE_HARDENED_RUNTIME=YES` and `codesign --options runtime`) with only the
entitlements its features require (`application-groups`, `automation.apple-events`, `device.bluetooth`,
`personal-information.calendars`, and `personal-information.photos-library`; no JIT, unsigned-memory, or
library-validation exceptions). After installing a Hardened Runtime build, run a live check on:

- **Music & Spotify Queue (`Media`):** refresh Music playlists, inspect a Music Inbox match, and check Spotify Queue status (verifies Apple Events to Music and child `music/music` / `osascript` subprocesses).
- **Sony Headphones (`Headphones`):** connect over Bluetooth RFCOMM and toggle ANC/Ambient mode (`device.bluetooth`).
- **Photo Review & Calendar Review:** scan Photos and Calendars (`personal-information.photos-library`, `personal-information.calendars`).
- **Apps & Security:** refresh installed apps (`SecStaticCode` signature inspection), Homebrew list, and a scoped security scan / remediation preview (`brew`, `uv`, `python3` subprocesses).
- **Widgets & Soundscape:** confirm the menu bar, desktop widget (`SjelWidget.appex`), and global hotkeys still communicate over the App Group.

The `Sjel` scheme and `Sjel.app` install path are stable. Set `SJEL_DISPLAY_NAME` in
`project.yml` or prefix a terminal build with `SJEL_DISPLAY_NAME='Your Name'` to change the
system-facing label without changing the bundle ID, install path or state.

Sjel offers an update when `main` has app commits that the installed build does not have. Unfinished files do not count.
From the menu bar, **Rebuild & Relaunch** makes a release with `shell/release --build` while the app is still open.
**Install & Relaunch** installs a release that is already built. Both actions verify and stage
the selected build before quitting, then install that copy and reopen it in the background. If
installation fails after quitting, the updater tries to reopen the previous app. See
`~/Library/Logs/sjel-update.log` for the handoff.

**Workspace → Builds & Devices** checks for an iPhone and Watch when the card appears.
Use **Refresh Devices** after connecting or unlocking a device. Sjel does not poll for devices
when the card is closed; **Check Updates** checks the Mac build instead.

The app links the `PhotoReviewKit` package from `photo-review/` and `SoundscapeKit` from
`soundscape/`. The standalone Photo Review pilot still builds without persistent marks or
album actions. The generated project and build output are ignored. Tests use synthetic calendar, scan and media data, check subprocess capture
with verbose child output, and verify local M4A tagging when FFmpeg is available. The
installer fixture signs a synthetic app and checks deferred relaunch without registering
or opening it. Tests do not access live calendars, the Photos library or YouTube.

Mac, iPhone and Watch use the [original Sjel hedgehog artwork](../../assets/sjel-icon.svg).
The Mac build bundles the checked-in [rounded macOS icon](Resources/SjelMark.icns).
iPhone and Watch use identical opaque PNGs in their app icon sets. The platform icons were
copied from Sjel Archive and do not require the archive or an icon renderer to build.
