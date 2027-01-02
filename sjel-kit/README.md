# SjelKit

The Swift package that the Mac and iPhone apps share: the look, the link format, the moment rules and the client
of the [web app's records](../web/README.md#records). Mac security and project state stays on the Mac.

| Part | File | Job |
|---|---|---|
| Routes | [SjelRoute.swift](Sources/SjelKit/SjelRoute.swift) | Reads and writes every `sjel://` link. Gives each place a parent and a breadcrumb trail. |
| History | [NavigationHistory.swift](Sources/SjelKit/NavigationHistory.swift) | Back and Forward over routes. |
| Ticket | [TicketLink.swift](Sources/SjelKit/TicketLink.swift) | Reads the link to the PDF of a ticket in the vault. It opens no other file. |
| Moments | [MomentComposer.swift](Sources/SjelKit/MomentComposer.swift) | Picks and orders Today's cards from a `MomentContext`. |
| Today | [TodayFeed.swift](Sources/SjelKit/TodayFeed.swift), [TodayBoard.swift](Sources/SjelKit/TodayBoard.swift) | The homelab's day with a copy on the device, and what each place on the iPhone's Today says. |
| Records | [RecordStore.swift](Sources/SjelKit/RecordStore.swift) | Reads and changes the web app's records, with a copy on the device. |
| Trip | [HomelabTrip.swift](Sources/SjelKit/HomelabTrip.swift) | Reads the running or next trip of the web app, with a [copy on the device](#trip). |
| Homelab | [SavedAnswer.swift](Sources/SjelKit/SavedAnswer.swift) | Reads projects, security, tools, the map and the search index of the web app, with a [copy on the device](#homelab). |
| Screens | [ScreenChoice.swift](Sources/SjelKit/ScreenChoice.swift) | Which screens the lists of this device show, and **Best of Both** or **Native Only**. In Native Only, `SjelWebArea.standIn` of each app names the native screen of a web page. |
| Tokens | [SjelTokens.swift](Sources/SjelKit/SjelTokens.swift) | Surface and text colours, spacing steps and corner radii. |
| Accent | [Accent.xcassets](Accent.xcassets/AccentColor.colorset/Contents.json) | The accent colour that both apps compile. |
| Components | [SjelComponents.swift](Sources/SjelKit/SjelComponents.swift) | `SjelCard`, `SjelRow`, `SjelChevron`, `SjelChip`, status pill, range pill, the prominent button style and `sjelCount` plurals. |

## Look

[Design](../docs/Design.md) says how a screen should look and feel. These rules are about the parts.

- **Content stays readable.** Put it in a `SjelCard`. The card is opaque unless a window sets `sjelCardOpacity`,
  as the Mac app does over its translucent window. Content with its own size uses `sjelCardSurface()`.
  Keep glass for navigation and controls.
- **The iPhone's pages have a backdrop.** `sjelBackdrop(hour:)` puts it behind a page, and each `SjelCard` there becomes a tile.
  `SjelBackdrop` follows the time of day and is content-free colour. Its tiles use `sjelTileSurface()`, which is translucent and not glass. Text and accent contrast is tested on every backdrop colour, with and without a tile.
  Reduce Transparency and Increase Contrast replace both with the plain canvas and card.
- **A form or a plain list is a `SjelForm`.** It has the backdrop and the rows of a tile.
- **Related rows share one tile.** `SjelGroupPage` puts `SjelGroup`s of `SjelGroupRow`s on the backdrop, as in the iPhone's Library and Search.
- **The card stays neutral.** Show a status on an icon or a `SjelStatusPill` inside the card.
- **Appearance:** Settings → Today controls Today spacing, accent and backdrop. Clock uses fixed hours.
  Solar estimates seasonal daylight at a fixed latitude, without location access. Plain removes the colour gradient.
- **One accent.** Teal is the default. On the Mac, `sjelAccent()` respects System Settings → Appearance first.
  Do not set a root `.tint`: it fills the Mac's plain bordered buttons.
- **One prominent button per screen.** On the iPhone, use `.buttonStyle(.sjelProminent)`, so its label stays readable in dark mode.
- **Supporting text uses `SjelText.secondary`.** Its contrast is tested against every surface.
- **Surfaces resolve themselves.** Each `SjelSurface` has light, dark and increased-contrast values.
- **A choice in a row of choices is a `SjelChip`**: filters and sounds.
- **Mac buttons are glass** (`.glass`, `.glassProminent`), except on glass, as in the command palette.
- **Soundscape's views use SjelKit.** Its audio engine does not, because it has no views.

## Today

- **`TodayFeed`** is the answer of the web app's [`/api/today`](../web/README.md#today-on-the-iphone). `SavedAnswer` loads and keeps it, as it does for every
  answer. A failed request or another format keeps the copy. A refusal (403) deletes it.
- **`SavedAnswerModel`** holds one answer for the screens, for Today as `TodayFeedModel`. It asks again when the answer is older than `maxAge`. After a failure it waits `retryAge`.
- **An old source** keeps its items and their time. Machines and services are not kept, because an old state misleads.
- **`DeviceCalendar`** reads today and tomorrow from the calendars of the device, for the app and its widgets. It leaves out declined events and the calendars that `CalendarChoice` hides, at first only the birthdays.
- **`TodayBoard`** joins the feed with the phone's own facts, without I/O. A booked journey replaces the same calendar event.
  It ages the nightly report on the device too. After 36 hours the last result reads as out of date.
  A node's own answer replaces the web app's report about it. `notice` says once why homelab data is missing or old.

## Records

`RecordStore` keeps a copy of each kind that a screen loads, so the screen also opens without a connection.

- **A change without a connection waits** in `outbox.json` and shows in the copy already. `refresh` sends it.
- **Another device changed the same record:** changes to other fields are kept together. A change to the same field is not saved.
  A change that had to wait then goes to `problems`, for the owner to decide.
- **A lost answer** is safe. The same change or new record is never saved twice.

The [contract check](../shell/record-contract) starts a temporary web app with sample data and runs `RecordStoreServerTests`.
From the repo root, build the web app if its code changed. Then run the check.

```sh
shell/build-slot bash -c 'cd web && bun run build'
shell/build-slot shell/record-contract
```

## Plan

[`Plan/`](Sources/SjelKit/Plan) holds the pages for tasks, events, goals and the week review, with their rules. Both apps show the same views.

- **`RecordBook`** holds the records of one kind for a screen. Each change says what it did, and the bar offers **Undo**. Several records can change together, with one undo. **`PlanBooks`** holds one book for each kind.
- **`PlanHours`** is when the owner works and has time, from the web app's [`/api/calendar/hours`](../web/README.md#hours) with a copy on the device. **`FreeTime`** looks only inside
  it, for **Find Free Time** and the Week Review. A task of the job can go into the work hours instead. **Change My Hours** opens the page.
  **Find Free Time** checks visible calendars and the chosen destination, even when hidden. **Add** checks again before saving.
- **`PlanCapture`** reads a day, a time, a reminder and a link from the words of a capture field. The owner sees the result as chips before saving.
  On both devices “New idea in Sjel” gives Siri the kind directly. “Capture in Sjel” accepts an “Idea:” or “Note:” prefix and otherwise saves a task.
- **[SharedItemQueue](Sources/SjelKit/Plan/SharedItem.swift)** sends Reading shares in file creation order. A retry sends the same UUID. A separate share of the same URL sends its own reason. The server matches links across devices. A refusal goes back to the editor. After an offline save, the refused copy waits in **Reading** for a retry or discard. The share sheet fetches the linked page only when the owner chooses **Event**.
- **`EventPageReader`** loads an event page on the device, without cookies or scripts. It reads the schema.org data, else the title.
- **`EventAdvice`** gives an open event a hint: Go, Maybe or Not, with its reasons. It uses fixed rules, on the device. `Points` holds the weights.
  - **`EventFacts`** is what it knows: the calendar of the next `days` days, the running or next trip, and the saved places of the kind `home`. None of it goes to the server.
  - **A hint needs a ground:** similar events with a verdict (the same venue, kind or words of the title), a clash, or a limit. Without one the line says "Too little to judge".
  - **Go also needs a free calendar.** One similar event is never enough for it. The distance is a straight line, not a travel time.
  - **The reason of a Not counts:** "too far", "too expensive" or "no time" says nothing about the taste. The first two set a limit for later events. `Obstacle` lists the words.
- **`TasksPage`** works as [the page of the web app](../web/README.md#tasks): **Later** by project, **Sort**, **Select** and the same quick changes (`PlanMove`, the same table as [moves.ts](../web/src/lib/tasks/moves.ts)).
  A project in the menu shows its next step above its tasks, and a new task goes into it. The hint about similar tasks comes from the web app and stays in the copy.
  **Steps and Connections** in the task menu opens that task on the web without leaving the list. A row with notes also has a shortcut.
  Closing it refreshes tasks and projects. While offline or waiting to sync, use the native editor.
- **`LifeGoals`** chooses the next step: the task in progress, else the first active one. At most `LifeGoal.mostInFocus` goals are in focus.
  A card in focus names the project of that step and its time in the calendar, or offers **Find Free Time**.
  `DeviceCalendar.plannedTasks` finds the time by the link that `SlotSheet` writes into the event.
- **`ReminderImport`** copies lists of Apple Reminders once. It never changes Reminders.

[`Explore/`](Sources/SjelKit/Explore) holds the map: `ExploreSnapshot` reads the graph, `MapLayer` chooses what shows, and `ExploreClusters` joins pins that would cover each other.
**People are private.** Only `withPeople` loads them, only after a tap, and no file keeps them.

## Trip

`TripCopy` is the web app's [offline trip](../web/README.md#offline-copy).

- **The file is the whole answer**, with the time when the homelab made it. An unknown version, a failed request or a page
  that is not from the web app leaves it as it was. `trip: null` replaces it. The answer 403 deletes it.
- **Times:** [`HomelabTrip`](Sources/SjelKit/HomelabTrip.swift) reads each time on the clock of its place. A time that the plan does not
  have, or whose zone the device does not know, stays unknown. Only a leg with both times and both ends becomes a `BookedLeg`, which Sjel can track.
- **Order of a day:** [`DayOutline`](Sources/SjelKit/TripDay.swift) sorts stops and legs with a known time. An entry without a time stays
  behind the entry before it in the plan. The check-out is first and the coming night's stay is last. No way on foot crosses a leg.
  Legs from tables head the day when no entry of the plan has a time.
- **Imported trips** keep their Train and Flight tables in the text of the plan. Those rows count as legs, unless an item is the same journey.
- **Tickets:** [`TripLeg.merged`](Sources/SjelKit/TripLeg.swift) adds the tickets that no trip has yet and shows no journey twice.
  [`TicketStore`](Sources/SjelKit/TicketStore.swift) keeps each ticket on the device before it [goes to the homelab](../web/README.md#tickets-and-arrivals-from-the-iphone).
  A refused ticket waits for the owner. Every other failure is tried again. A saved ticket gives its leg the PDF and the seat until the day after the journey.
- **One model:** each app has one [`TripModel`](Sources/SjelKit/TripModel.swift) for all its screens, so none shows another plan. It joins the
  homelab trip with the tickets of the device, and the past trips and cover photo of the vault. Without an address of the homelab, the plan comes from the vault.
- **Changes:** [`TripEditor`](Sources/SjelKit/TripEditor.swift) sends one typed change at a time ([rules](../web/README.md#trips)).
  [`TripModel`](Sources/SjelKit/TripEditing.swift) offers **Move to** another day in the context menu of a stop, and then loads the trip again.
  - It notes each edit in `trip-edits.json` before it sends it. After a lost answer, `settle` asks the homelab whether it has the edit. Nothing is sent again by itself.
  - [`BookingDesk`](Sources/SjelKit/TripBooking.swift) adds a [booking from a mail](../web/README.md#bookings-from-a-mail) through the same editor. It reads the trips first, so a booking
    whose answer got lost is found and not sent again.
  - Undo works after a restart, and only while the trip still has the revision of that edit. So it never removes a change of another device.
  - A conflict keeps the edit until the owner sends it again or discards it. A refused edit is not kept.
  - The answer 403 deletes the saved edits. The open ones stay, because only this device has them. An unreadable file stays as it is, and then no change is sent.
- **Change of trains:** the next leg shows the minutes to the train after it ([`ConnectionStatus`](Sources/SjelKit/ConnectionStatus.swift)). For a train, only the delay at its
  departure is known, so the line says "Maybe".
- **Widget of the iPhone:** `NextLegSnapshot` holds all next legs, so the widget goes on without the app. It drops a platform or delay that is too old.

[The tests](Tests/SjelKitTests/HomelabTripTests.swift) read the web app's example answer. `SampleTripServer` stands in for the web app.

## Homelab

`SavedAnswer` loads one answer of the web app and keeps it in a file as it came. Only a complete answer in a known format replaces the
copy, and the answer 403 deletes it. A failed request leaves the copy, whose `savedAt` gives its age.

| Answer | Content |
|---|---|
| [`HomelabProjects`](Sources/SjelKit/HomelabProjects.swift) | The [projects](../web/README.md#projects) with updates, findings, tasks, the decisions of the security scan and the age of each source |
| [`HomelabMap`](Sources/SjelKit/HomelabMap.swift) | The nodes and links of the [map](../web/README.md#map), with `neighbours`, `part` and `search`. Each app draws it itself. |
| [`HomelabTools`](Sources/SjelKit/HomelabTools.swift) | The [tools](../web/README.md#tools): technologies, packages and repositories with their details and filters |
| [`HomelabSearch`](Sources/SjelKit/HomelabSearch.swift) | The names of the [search](../web/README.md#search-and-commands), and the search in them on the device. It has no people. |

- **Three levels:** `glance` is one line, and nil when nothing needs attention. `short` has the few entries that matter, and `groups` has all.
- **`DecisionControl`** sends the answer to a decision, or takes it back. The [web app](../web/README.md#answers-to-decisions) keeps it for the Mac.
- **Same rules as the web app:** the search ranking, the neighbours on the map and the lists of tools are tested with the cases in `web/test/phone`.

For a new `HomelabAnswer`, read the real response in [`everyAnswerOfTheWebAppFitsItsReader`](Tests/SjelKitTests/RecordStoreTests.swift).
Add the route to `STARTS` in [`shell/affected`](../shell/affected) so a server edit selects the [contract check](#records).

## Section use

[`SectionUse`](Sources/SjelKit/SectionUse.swift) counts each switch to a section, per day. The counts stay in the app's
user defaults and are not synced. A launch does not count, so the section that opens first is undercounted.

```sh
defaults read io.github.larsboes.sjel.mac sjel.sectionUse        # Mac
d=$(mktemp -d); xcrun devicectl device copy from --device "$IOS_UDID" --domain-type appDataContainer \
  --domain-identifier io.github.larsboes.sjel --source Library/Preferences/io.github.larsboes.sjel.plist --destination "$d/p.plist"
plutil -extract 'sjel\.sectionUse' json -o - "$d/p.plist"          # iPhone
```

## Routes

Each app maps a route to its own screen. A route that an app does not show opens Today on the
Mac and keeps the current tab on the iPhone.

| Link | Place |
|---|---|
| `sjel://today` | Today |
| `sjel://soundscape`, `sjel://headphones` | Soundscape. Headphones: the Sony controls on the Mac, the Headphone Alarm on the iPhone. |
| `sjel://soundscape/sleep` | Tonight's sleep sound and wake time: the Sleep page of Soundscape |
| `sjel://reflect`, `sjel://reflect/checkin` | Reflect, and its check-in form (iPhone) |
| `sjel://vault`, `sjel://transit` | The Library of the iPhone, and Travel in it |
| `sjel://bike` | The Bike page inside Travel (iPhone) |
| `sjel://photos`, `sjel://calendar`, `sjel://documents`, `sjel://rooms`, `sjel://gear` | Review tools, Rooms, Gear |
| `sjel://mail` | The [mail review](../mac/Sjel/README.md#mail) of the Mac. The iPhone opens Today. |
| `sjel://web/<area>` | One page of the [web app](../web/README.md#single-web-screens), such as `sjel://web/life`. [`SjelWebArea`](Sources/SjelKit/SjelWebArea.swift) has the names. In Native Only it opens the native screen for the same job, where there is one. |
| `sjel://web/<area>/<id>` | One record of that page, such as a place. The iPhone opens the page without the record. In Native Only the native screen opens, with the record where it can choose one. |
| `sjel://tasks`, `sjel://task/<id>`, `sjel://capture`, `sjel://week` | Tasks, one task, the capture field and the week review |
| `sjel://events`, `sjel://event/<id>` | Events, and one event |
| `sjel://goals`, `sjel://goal/<id>` | Goals, and one goal |
| `sjel://outfits` | Outfits |
| `sjel://map?record=<kind>:<id>` | The map. The record is optional, such as `event:<id>`. |
| `sjel://homelab` | Homelab: a sidebar tool on the Mac, a sheet on the iPhone ([HomelabKit](../homelab/README.md)) |
| `sjel://media?url=<link>` | Media, with the link in the Video tab |
| `sjel://mac/<section>` | `needs-you`, `projects`, `stack`, `security`, `inventory`, `services`, `agents` |
| `sjel://mac/packages/<name>` | One package. A scoped name keeps its slash: `sjel://mac/packages/@types/node`. |
| `sjel://mac/projects/<name>`, `sjel://mac/security/<name>` | One project, one scanned target. The name keeps its slash: `sjel://mac/projects/own/alpha`. |
| `sjel://mac/stack/<name>` | One technology, by its name in the list: `sjel://mac/stack/TypeScript%207`. |
| `sjel://decision/<id>` | One decision, by the stable ID from `decisions.json` |

`sjel://security`, `sjel://services` and `sjel://agents` are older links and stay valid.

## Moments

The composer follows fixed rules, so the same context always gives the same cards. No model ranks
or hides a card. Open decisions always show. An urgent decision, a departure within
`departureLeadMinutes` or an event within `eventLeadMinutes` can lead. Only one card leads.
The constants at the top of `MomentComposer` set the thresholds. A `homelab` moment shows only
when `MomentContext.homelab` is set, that is when a node needs you. A critical one can lead.

A `trip` moment shows when `MomentContext.tripUnderWay` is set, from the planned departure to the planned
arrival. It leads, unless a connection leaves within 30 minutes. Only the iPhone sets it. It does not know delays.

### Adaptive moments

With `MomentContext.rest` set, Today adapts to sleep. Each app fills it from
[RestSummary](../soundscape/Sources/SoundscapeKit/Sleep/RestSummary.swift): Apple Health first,
then the night log. The moments suggest times and open the sleep plan. They never arm an alarm.

| Moment | When | What it says |
|---|---|---|
| `recovery` | After a night shorter than `sleepNeedHours − shortNightMarginHours`, until 18:00 | A power nap slot, then the earlier wind-down time |
| `windDown` | From `windDownHour`; 60 min earlier after a short night, 30 min with sleep debt, earlier before an early start | The reason it is early |
| `focus` | At the Mac; with an event later today, in `gapFocusHours` | Blocks that fit before the event minus `focusBufferMinutes`: 50 min, or 25 after a short night or without sleep data |
| `earlyStart` | From `eveningHour`, for a departure tomorrow before `earlyDepartureHour` | Wake time (departure minus ready time) and bedtime for `sleepNeedHours`. Replaces the departure card. |
| `week` | Sunday from `eveningHour`, Monday before noon | The week's average, the change from the week before, rated wakes, one suggestion |

## Test

```sh
swift test --package-path sjel-kit
```

`bash shell/verify-all --all` runs the same tests.
