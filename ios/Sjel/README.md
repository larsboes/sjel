# Sjel for iPhone and Watch

The iPhone app scans rooms and items, captures notes and photos, and plays Soundscape with the
sleep alarm. Notes go to the Obsidian vault in iCloud Drive. Tasks and ideas sync with the web app.
The Watch companion handles wrist motion, heart rate and wake taps.

The iPhone has its own uses and does not mirror the Mac. Mac security, packages and decisions
stay on the Mac.

| Tab | Holds |
|---|---|
| **[Today](#today)** | What is next, then calendar with the next trip, homelab with what needs you, tasks, me (sleep and check-in) and inbox |
| **Map** | One [map](../../web/README.md#the-map) of trips, films, places, events and people to stay with. Its bar opens the **Graph** of the same records |
| **Sound** | The artwork with Play, tonight's sleep times and every sound as a picture. **Start** shows from three hours before bedtime. The headphone alarm shows while headphones are connected, and stays in the player and under Travel |
| **Library** | Plan (travel, tasks, goals, events), Home (gear, rooms, people, finance) and Workshop (graph, projects, security). **More Screens** holds the others, such as the inbox, the journal and the [homelab](#homelab-and-projects). **Choose** there, or Settings → Screens, moves a screen into the Library. `LibraryScreen` is the table. Some are [single web screens](../../web/README.md#single-web-screens) |
| **Search** | Every page by its name or another word for it, gear by name, brand, room and shelf, and projects, flats, trips and places by name. It runs on the iPhone |

- **Travel results** open the selected place or trip. Back returns to the same search. Saved places and the running or next trip
  open from the copy on the phone. Other trips open their exact page in the web app and need a connection.
- **Rooms:** Search and Spotlight open a flat by name. Back leads through Rooms to the Library. A Spotlight result for a flat that is gone opens Rooms.
  For a trained [walkthrough](../../web/README.md#rooms), open **More Screens → Rooms in 3D**, or search for “splat”.
- **Moments:** [SjelKit](../../sjel-kit/README.md#moments) picks and orders them by rules that the Mac shares. The
  phone gives it booked trips, sleep and homelab alerts, and Today adds the homelab's events, tasks and decisions.
- **Capture (+)** on Today and in the Library: [Photo & Scan](#photo--scan), Note, Dictate, Import Ticket and Check-in.
- **Native Only:** Settings → Screens chooses between **Best of Both** and **Native Only**. Native Only opens the native map at once, and the native page for each web page that has one.
  The other web pages leave the lists, but the search and links still open them. Each way keeps its own switches.
- **Settings** on Today: appearance, vault folder, calendars, Apple Health, reminders and homelab alerts.
- **Inbox** files, archives or deletes notes, and each action has **Undo**. A deleted note goes to `.trash/` in the vault, below its old path.
  **Recently Deleted** brings it back. The note that collects the quick captures can only be read there.
- **Tasks:** the circle on Today finishes the task in the saved copy, even offline. Sjel sends it when connected.
  **Undo** reverses that tick even if another screen made a later change.
- **Needs You:** a decision with [answers](../../security/README.md#answers) has a button for each, with **Undo** (`DecisionAnswers`). The Mac applies
  the answer within the hour while it is awake. If it refuses, the decision is back with the reason.
- **Links:** `SjelRoute.place` (`AppNavigator.swift`) maps each [`sjel://` link](../../sjel-kit/README.md#routes) to a tab, page or sheet. A link for a
  Mac-only place keeps the current tab. `--open-tab <host>` opens the same places at launch.
- **Homelab:** open the Homelab tile on Today, or Homelab under More Screens, to see the machines and the [MacBook](../../homelab/README.md#macbook-card)
  and the server nodes. The laptop does not trigger server alerts when it sleeps.
- **Private values:** the homelab hosts, the places and the road section in Travel come from `~/.config/sjel/apps.json` on
  the Mac ([example](apps.example.json)). `deploy.py` puts the file into the app's Info.plist in base64, which is not
  encryption. After a change, install the app again. Without the file, the app builds and those views say what is missing.

## Reflect and travel alarms

- **Library → Reflect:** open a check-in’s menu to edit or delete it. A correction updates the mood log and widget cache.
  It does not rewrite the original monthly journal entry or Apple Health sample. If a check-in changed elsewhere, refresh before editing again.
- **Travel → Wake me** opens the headphone alarm for the tracked booking. Tap the leg to set the timer.
  It uses scheduled arrival, not live delays. Check the output and wake time. An arrival watch needs a separate location choice.
- **Sleep → Sleep history** opens the records directly from the plan.
- **Sleep → Last 30 nights** shows the hours of each night and the average. Tap a bar to read its night.
  Apple Health wins over Sjel's own log. Naps do not count, and a night without a record has no bar.

## Today

One thing leads: the next departure, event, urgent decision or rest moment. Below it each tile keeps its place and shows one value.
A tap opens a tile in place with its few items and the way to the full page. One card is open at a time, at first the leading one.
When an event leads, its card holds the rest of the day and there is no calendar tile. [`TodayBoard`](../../sjel-kit/README.md#today) decides what each tile says.

- **From the iPhone:** trips, sleep, inbox and check-in. They need no connection.
- **From the calendars of this iPhone:** the events, also without a connection. Without access, the calendar of the homelab counts. **Open Calendar** can ask for access.
- **From the homelab:** what needs you and tasks, through [`/api/today`](../../web/README.md#today-on-the-iphone).
  **Needs You** groups failed nightly checks in one row. A tap opens the report on the web. A fresh pass clears the row.
  The app shows its saved copy at once. It asks again when it becomes active, on pull to refresh, and every few minutes while Today is open.
- **Old or unknown:** one line above the cards gives the age of old data, and names the places when others are current. A tile without data says "Unknown", never "Nothing".
- **Without the homelab** the best thing that the iPhone knows leads, such as the next trip. One line says why, with **Try Again**.
  No answer from any node does not lead, because the phone's connection is the likely cause.
- **Until the trip notes are read,** the lead is the last saved one, with its time.

In a debug build, `--ui-testing --ui-today <day> --ui-today-at 09:41` shows an invented day at that time.
[`TodayFixture`](Sources/App/TodayFixture.swift) lists the days.

## Homelab and projects

- **Projects** shows the tasks, updates and security findings of each project. **Security** shows what to decide, what to update and every finding.
- **Tools** lists the technologies by area and verdict. One opens in place with its reason, its projects and a way to the map.
- **GitHub** lists your own repositories, the starred ones and those in use, with stars, filters and a search.
- **Map** shows one project or tool with up to eight neighbours, and a tap moves on to one of them. The list has all neighbours. It opens first with VoiceOver and at the largest text sizes.
- **Without a connection** each page shows its saved copy with its age. The copies stay in the app's own folder.

In UI tests, [`SampleHomelabServer`](../../sjel-kit/Sources/SjelKit/SampleHomelabServer.swift) answers with invented projects and tools.

## Capture and other tools

- **Room:** RoomPlan scan of one room (default) or several rooms combined with
  `StructureBuilder`. A single room saves `room.usdz` (parametric model), `room.json` (the
  CapturedRoom data) and `objects.json` (detected furniture, read by the Mac app). Scanning
  additional rooms saves `structure.usdz`, `structure.json`, `room.json` and a merged
  `objects.json` with room-labeled unique IDs to
  `Areas/Housing/<flat>/Scans/<yyyy-MM-dd_HHmm>/` and adds a line to the flat note's `## Scans`
  section.
  - **Library → Rooms → a flat → Start Guided Scan** uses the [Mac guide](../../room-capture/README.md#guided-walks) for a trained apartment.
    Choose a suggested angle. The dot marks a previous camera position. Aim at the ring.
    1. Turn on Photos. Show a familiar corner until the phone recognizes the saved AR map.
    2. Check your path before moving. Follow the distance, height and tilt cues. Pan slowly across each target.
       The count advances after a photo saves. Choose **Next angle** or **Skip** to move on.
    3. Include the floor and at least four walls in two directions. Tap **Done** and **Save Room**.
    4. Connect and unlock the paired iPhone near the Mac. The Mac checks alignment and syncs the updated apartment automatically.
       Pull down in the flat to check progress. If the map cannot match, go back and use **Add Apartment Scan**.
  - **Add Apartment Scan** starts a separate walk in **Library → Rooms → a flat** after the first scan.
    **Continue Latest Scan** opens the saved rooms for editing.
    1. Turn on Photos with the camera button. Include the floor, corners and walls from your earlier scan.
    2. Move slowly. Overlap views and scan each wall from two heights. Prompts use camera movement to estimate blur and gaps.
    3. Tap **Done** and save the room. Wait for the plan to reach your Mac through the vault.
    4. Connect and unlock the iPhone. On your Mac, open Rooms and choose **Refresh Apartment**.
       The [Mac tool](../../room-capture/README.md#add-a-walk-to-an-existing-splat) checks alignment before training.
  - Sjel records up to `FrameSelector.maxFrames` photos with camera poses in one session.
    Turning Photos off pauses recording and keeps the photos already taken.
  - The photos of all rooms form one Nerfstudio dataset in the coordinates of the scan. A removed or retaken room
    loses its photos. Sjel keeps the dataset only when the scan is saved, in
    `Documents/Captures/Rooms/<flat>/<scan stamp>/`. [`CaptureFiles`](../../rooms/Sources/RoomsKit/CaptureFiles.swift)
    owns the format.
- **Item:** Object Capture of one item, reconstructed on the iPhone (reduced detail). Saves
  `<item> <yyyy-MM-dd>.usdz` to `Atlas/Items/Assets/<item>/`, where Gear finds it by the name of the item.
  The photos move to `Documents/Captures/Items/<item>/<yyyy-MM-dd_HHmm>/`, so the Mac can build a more
  detailed model. They stay even when the iPhone cannot build or save its own model. Only leaving before the
  capture is complete deletes them.
- **Raw captures:** these room and item photos stay in the app container, outside the vault and the iPhone's
  iCloud backup. **Library → Rooms → a flat → Raw Captures on This iPhone** shows their size and lets you delete them.
  The Mac copies them with `devicectl`. Only the plan and compressed splat go to the private web app.

- **[Photo & Scan](#photo--scan):** photograph items, shelves, documents and codes one after another, and sort them later.

- **Quick Note:** type a note or dictate in English, German, or the device language. Tap
  **Stop & Transcribe** to append the transcript to the draft, then review it before saving to
  `Inbox/`. Apple SpeechAnalyzer runs on-device. The first use of a language may
  download its model; the app does not upload your audio. Temporary recordings are removed
  after transcription or cancellation. Typing always works without microphone permission.

- **Soundscape & Sleep:** the generative player and the sleep alarm on one screen. Sleep wakes me
  at the end of a sleep cycle inside a wake window, from Apple Health history and phone movement.
  An AlarmKit system alarm backs it up. Details in [Soundscape](../../soundscape/README.md#sleep).
  The player also supports [Mac playback transfers](../../soundscape/README.md#move-playback-to-iphone)
  and [quieter music near a booked arrival](../../soundscape/README.md#transit-arrival).
  The Watch app (`Watch/`) adds wrist motion, heart rate and a wrist tap for the last 30 minutes.
  The Soundscape widget rises in the Smart Stack from 45 minutes before a booked leg until
  arrival, during the bedtime wind-down, and for an active Flow focus block. The app plans these
  windows (`Sources/App/RelevanceDonations.swift`) and saves them to the App Group for the widget.

- **Capture:** the Control Center widget opens the capture field. Shortcuts and the Action button can save directly.
  Say “New idea in Sjel” to file the answer as an idea. “Capture in Sjel” reads the kind from the words.
  **Capture to Inbox** adds a bullet under `## Quick capture` in
  `Inbox/Inbox.md`. **Log to Journal** adds `- yyyy-MM-dd HH:mm text` under `## Log` in
  `Journal/Monthly/<yyyy-MM>.md`. If that month's note is missing, it first creates the note from
  `Resources/Templates/Monthly.md`. See [capture rules](../../sjel-kit/README.md#plan).

- The **Map** tab shows [the map of the web app](../../web/README.md#the-map). Without the homelab it shows the [copy of the page](../../web/README.md#offline-copy), or the native map of the saved records. That one is also at **More Screens → Offline Map**. There: Filter by year or search by name.
  The chips over the map show or hide places, trips, films, events and people. Close pins become one circle with a number.
  An event is green for Go and orange for Maybe. An event that is over, or that you said Not to, does not show without a year.
  Choose a trip for its numbered stops, or a single day. The dashed lines show stop order. A film can also have approximate filming areas.
  On a film, **Choose Movie in Files** previews a local or iCloud movie that you choose. It saves no copy or file link.
  In **Map Options → Review Film Links**, open a film for the suggested matches and their reasons. **Manage Links** on a trip,
  film or place also lets you search, add, remove and undo links while online. A place saved for a trip is not a recorded visit.
  Approximate destinations use a dashed circle. Links show their source. Only scheduled stops get route numbers.
  **My Location** asks once per tap. The chip **People** loads them only while you explore. **Can stay** shows only people you can stay with. Leaving the page hides them.
  The phone saves the answer of `GET /api/explore` for offline use. People stay out of that copy. The list also works without map tiles.
- **Trip plan:** the running or next trip comes from the [web app](../../web/README.md#offline-copy). Hold a stop to move it to another day. Sjel shows the copy on the iPhone
  at once and loads it again when the app opens or when you pull down in Travel. A line shows the age when the copy is old or the homelab
  does not answer ([rules](../../sjel-kit/README.md#trip)). A time names its city when that clock differs from the one of the iPhone.
  A day shows its legs, stops and stays [in time order](../../sjel-kit/README.md#trip).
  Travel adds the way from stop to stop from [Transitous](https://transitous.org/api/), which receives the coordinates of the stops.
  **Past trips** opens the note in Obsidian.
- **When to leave:** in the last hours before a booked train, Today counts to the time to leave. Apple Maps gets the current position and the station, and gives the time on the way.
  Add the time at the station in **Settings → Today → Station buffer**. Sjel does not ask for the location here. Allow it once with the location button in Travel.
- **The vault beside it:** the shared [`TripModel`](../../sjel-kit/README.md#trip) adds past trips and the cover photo. The old note of the homelab trip, known by its ID,
  adds no plan and no legs. It is no stand-in when the homelab is not reachable. Only a build without `~/.config/sjel/web-url` reads the plan
  from the notes: `date_start`, `date_end`, the day notes with their links and the places that name the trip.
- **Now and Needs You widgets:** Now shows what leads Today and what follows. Needs You shows the open decisions and failed nightly checks. Both load `GET /api/today` themselves,
  also while Sjel is closed, and iOS decides how often. They share the saved answer with the app through the App Group.
  - `NowTimeline` in SjelKit works out one entry for each time when something changes, so the widget moves on without a load. Data older than `NowTimeline.currentFor` shows its time.
  - The Lock Screen shows only the kind and the time, such as "Next event 10:00". A journey shows its route. On the Home Screen, titles are marked as private for iOS.
- **Next Leg widget:** the next leg on the Home Screen and the Lock Screen, from the saved legs. It works offline. It changes to another plan only
  after the app opened.
- **Tickets:** open **Travel → Import Ticket** and choose a PDF or paste the text of a mail, or use the **Import Ticket** action. Sjel reads the legs on the iPhone and
  [puts them into the trip of the web app](../../web/README.md#tickets-and-arrivals-from-the-iphone).
  **Trip** offers the trips near these days, a new one, and **Automatic**: the shortest trip that has all days, otherwise a new one.
  - Without the homelab, the ticket waits in the app and shows in Travel. It goes out when Travel loads again. A refused ticket shows its reason with **Try Again** and **Discard**.
  - The PDF goes to `Atlas/Events/Trips/Tickets` in the vault. Sjel writes no trip note. It still reads the Train and Flight tables of old notes there
    (the table format is in [Sjel for Mac](../../mac/Sjel/README.md)).
- **Track Trip** keeps a Live Activity current while Sjel runs, also after a relaunch: it refreshes a train every
  minute from [Transitous](https://transitous.org/api/), and a flight every 5 minutes from its boarding pass. The
  Live Activity counts down to the expected arrival. **Arrived** saves the time in `Arrivals/homelab-legs.json` in the app's Application Support folder
  and sends it to the trip, at once or when Travel loads again. When Sjel cannot read that file, Sjel leaves it as it is and the trip goes on.
  - **Boarding passes:** Sjel can't read Wallet, because iOS gives an app only the passes signed
    with its own pass type ID. Open a `.pkpass` in Sjel from Mail or Files, or pass it to the
    **Import Ticket** action. Sjel reads the pass's semantic tags. If a pass has none, it reads the
    IATA barcode and asks for the times. It adds a flight and keeps the pass in the app
    container, never in the vault, because the pass holds an authentication token. For live gate
    and delay, Sjel asks the airline's pass web service for the current pass, as Wallet does. A
    pass without a web service gives the schedule only. Code: `Sources/Transit/BoardingPass.swift`.

- **Save Reel:** share a link and type a short note. Saves a Markdown note with its properties
  in `Inbox/Reels/`, without opening Obsidian.

The private note `Projects/LifeOS/Vault/Vault.md` sets where a scan goes. Both scans
need an iPhone with LiDAR (a Pro model).

## Gear

The items are [records of the web app](../../web/README.md#records), with a copy on the iPhone. Their photos and 3D models are in the vault.
`deploy.py` puts the address from `~/.config/sjel/web-url` into the app. Without it, Gear is empty.
A change without a connection waits and is sent later ([rules](../../sjel-kit/README.md#records)).

**Library → Gear → All Gear** opens the gallery. Search also finds **Gear Gallery**, packing and wishlist.
Tap the Gear row for capture, 3D scans and **All Gear**. Tap an item to view its 3D model or to scan it. **Select** sets the room and shelf of several
items at once. **Undo** takes the move back. A move made offline has no undo. The Mac shows the same groups and chips ([RoomsUI](../../rooms/README.md)).

- **More Screens → Outfits** suggests a set for today and keeps your own sets. **Use It** opens the picker with the idea. **Wear It** saves the day.
  **Pieces without a photo** names one piece after the other, those worn most first. Take the photo, check the piece without its background, tap **Keep**.
  The photo goes into the vault, as from Photo & Scan. The web app does not get it.
- **Wishlist** starts with **Buy Next** in the order of `priority`. **Watching** has a shop or compare link. The rest follows by category.
  Chips show the wishes of one plan note. The menu of a wish opens its shop.
- **Packing** shows the owned items that you can pack, by bag. Choose one or more kinds of trip. The ticks and the choice are the same on the Mac.
- **Details** in the menu of an item changes its status, wish and packing fields.

## Photo & Scan

One screen for everything that a camera can capture. Open it from Capture (+), or from Rooms or Gear in the Library.

1. Take photo after photo, or add photos from the library. Nothing needs a name.
   On an iPhone with LiDAR, **Room** and **3D Item** start the guided scans. **Document** scans several pages as one document.
2. Open the tray at the bottom right. Sjel has sorted the photos by kind, on the iPhone only.
3. Tap **Save … Ready** for the rows with a check mark, or **Save All**.

| Kind | Saved as |
|---|---|
| Item, code | A new item in Gear, with the photo in `Atlas/Items/Assets/<name>/` |
| Shelf | The same. **Split into Items** makes a row for each item on it, and those items get the shelf as their `container`. |
| Document | A PDF in `Inbox/Documents/`. **Add to Existing Item** puts it on an item instead. |

- **A check mark** needs a label that Vision gives with high precision, a name made only of words seen in the photo, and one object.
  Everything else says that it is a guess. A photo without any result says so and gets a dated name.
- **Duplicates:** the tray asks when an item or an earlier row has the same code or a similar name
  ([rules](../../rooms/Sources/RoomsKit/ItemDuplicateMatcher.swift)). **Save All** without an answer makes a new item with a numbered name.
  Adding to an existing item never changes its values. It fills only an empty `location` or `container`.
- **Cut Out Background** saves the item without its background as the first photo, beside the whole photo. The switch in the tray's menu is remembered.
- **Merge** joins rows of one thing, for example an item, its barcode and its receipt.
- **Room and shelf** go on one row, on selected rows or on all. The last choice is offered the next time.
- **Drafts** stay in the app container (`Library/Application Support/CaptureDrafts/`), encrypted while the iPhone is locked and outside
  its backup. A row leaves only after Sjel has read the saved files back, or when you delete it. A failed save keeps the row and its reason.

The rules are plain types without UI: `PhotoClassifier`, `CapturePlan` and `ShelfSplit`. `CaptureFixture` holds the invented photos of the UI tests.

## Build and install

```sh
cd ~/Developer/sjel/ios/Sjel
../../shell/release --phone  # the release on the iPhone, plus the Apple Watch when it is reachable
bash deploy.sh --link        # install link over Tailscale, for when the iPhone is not on this network
bash deploy.sh --build-only  # unsigned, no physical device or install
bash deploy.sh --test ExploreTests AppNavigatorTests  # only these XCTest classes, without an install
bash deploy.sh --test        # Python tests, then SjelTests on Simulator
bash deploy.sh --ui-test --changed  # the flows of the changed pages (FLOWS in deploy.py), or SHORT for shared code
bash deploy.sh --ui-test --since-release  # the flows of everything since the last release, and those that failed last time
bash deploy.sh --ui-test     # every flow on Simulator. Add test names to run only those.
```

The flows take about five minutes, so no merge and no release waits for them. The nightly run (`verify-all --all`) runs every flow, so a broken page can show up a day later.
After a larger change of a page, run `--ui-test --changed` yourself.
A changed helper that only its UI test file can use, `private` or inside a flow, runs the flows of that file. A helper that other files can use runs every flow.
A flow that passed does not run again for a day while the files of the app stay the same. An ended run therefore continues where it stopped.
Flows that failed last time go first. With `--changed` or `--since-release`, a failure ends the run, because a fix changes the app and every flow would run again. A complete run goes on
and shows every failure.
`--again` repeats every flow, for example to find one that fails only sometimes.

The flows wait in the [build slot](../../shell/README.md#build-load) for the build and again for each group of `FLOW_GROUP` flows.
Other builds can go in between. Each group has its own result, `.build/SjelUITests-1.xcresult` and so on.

Test on the simulator first. The real iPhone and Watch are for the final install.

Xcode finds devices on the local network or by cable. Tailscale access to the phone is not enough:
[one report](https://dev.to/kvnpt/how-to-remotely-iterate-deploy-your-sideloaded-ios-apps-over-tailnet-jak) says a phone
that is only on the tailnet shows as unavailable. This was not tested here.
Check `python3 ios/Sjel/device_discovery.py` from the repo root.

`deploy.sh --link` works over the tailnet instead. It builds the signed app and prints a page address.
Open the page on the iPhone with Tailscale on, then tap **Install**. The link ends one minute after the download,
or after 15 minutes. The Mac must stay awake. The build keeps its development signing, so it installs only on
devices in the team's profile. A new device needs one normal deploy first.
The link cannot check for a running night, so do not tap **Install** during one.
[install_link.py](install_link.py) serves the page through a foreground `tailscale serve`, never on the internet.

For “No Accounts”, sign in again under Xcode → Settings → Accounts before retrying.
Never install during an active night or nap.

`deploy.sh` runs `deploy.py`, a standard-library Python script that uv starts with an installed
Python 3.12 or newer. With xcbeautify installed, a run in a terminal shows only warnings, errors
and failed tests. Sjel for Mac gets the raw log, because it reads the `error:` lines.
Devices get a Release build, because Debug runs the audio engine unoptimized
(measurements (private notes)). Tests use Debug.

`shell/release` runs `deploy.sh` in the release checkout ([rules](../../AGENTS.md#release-the-apps)). In any other checkout,
an install or a link is refused. For `--link` and `--watch-only`, run the script in `~/.local/state/sjel/release/sjel/ios/Sjel`.
The connection to the Watch often drops (`CoreDeviceError 4000`), so the script tries that install
three times. If it still fails, unlock the Watch and run `bash deploy.sh --watch-only`, which skips the build.

The script and the Mac app’s **Builds & Devices** card use the same Xcode device inventory.
Discovery times out after 10 seconds. With more than one iPhone paired, it takes the one that has Sjel.
For a first install on another iPhone, or with two Watches, set `IOS_UDID` and `WATCH_UDID` to choose the targets; `xcrun devicectl list devices` shows their IDs.

Pair a new iPhone or Watch with the Mac once. Since iOS and watchOS 27, the iPhone does not
hand its Watch to Xcode:

1. Sign in to the developer account in Xcode → Settings → Accounts. Without it, signing cannot
   add a new device.
2. Open Device Hub (Xcode run destination menu → Manage Devices…), click **+**, and keep the
   dialog open.
3. On the device, turn on Settings → Privacy & Security → Developer Mode and stay on that
   screen until Device Hub shows the device.
4. Run `deploy.sh`. It registers a new device with the team for signing. A new Watch first
   refuses the app (`0xe8008012`); the script then runs one `SjelWatch` build aimed at it,
   which registers it, and installs again.

`Sjel.xcodeproj` is generated from `project.yml`; the signed build is in `.build/DerivedData`.
Install over the previous version to keep app data. The bundle ID is `io.github.larsboes.sjel`
and the app group is `group.io.github.larsboes.sjel`. Before 2026-12-11 both said `smiverk`, so
the renamed app installed next to the old one. The Soundscape sleep files were copied from the
old app's data container with `xcrun devicectl device copy from/to` and compared byte for byte.
HealthKit, location and notification permissions and the vault folder are granted again in
the new app.
Set `SJEL_DISPLAY_NAME` in `project.yml` or prefix `deploy.sh` with
`SJEL_DISPLAY_NAME='Your Name'` to choose the iPhone and Watch labels without changing their
install identity. The `Sjel` scheme and product names remain stable.

Run the device-discovery and deploy tests (`tests/test_*.py`) and app unit tests (`SjelTests`) with `bash deploy.sh --test`.
Unit and UI tests use the newest installed iOS runtime available to the active Xcode.
They reuse an iPhone on that runtime or create one if none is available.
Each run builds and tests against the same simulator ID. It waits for the build to pass before starting the simulator.
Both commands wait for it to finish booting at normal priority.
The [build slot](../../shell/README.md#build-load) serializes Xcode jobs. macOS manages temperature.
Sjel tracks simulator use across worktrees, including the gaps between UI test groups.
The last test session shuts down the simulator if Sjel started it. A simulator you started stays open.
With the English speech model installed on a Mac, `bash tests/check-quick-note-transcription.sh`
checks the same transcription code with synthetic speech. Test the microphone and permission
flow separately on an iPhone.

On first start, tap **Choose the vault folder** and pick `Obsidian/Vault` in iCloud Drive.

### Read a crash report

Copy the iPhone's crash reports to an empty folder without Xcode's UI:

```sh
xcrun devicectl device copy from --device "$IOS_UDID" --domain-type systemCrashLogs \
  --source / --destination "$(mktemp -d)"
```

Open the newest `Sjel-*.ips`. The installed app has no symbol table, so its own frames show only an
address. The build keeps the names in a dSYM. Look one up with the load address (`base` under `usedImages`) and the
address of the frame (`base` + `imageOffset`), both in hex:

```sh
atos -arch arm64 -l <load address> <frame address> \
  -o ~/.local/state/sjel/release/sjel/ios/Sjel/.build/DerivedData/Build/Products/Release-iphoneos/Sjel.app.dSYM/Contents/Resources/DWARF/Sjel
```

The next release build replaces that dSYM. To read an older report, build its tag again. For the Mac app, use
`mac/Sjel/.build/DerivedData/Build/Products/Release/Sjel.app.dSYM` in the same checkout.

## VanMoof S3 / X3

Open **Travel → Bike**. Enter the encryption key and user key ID from your
own bike’s export, save them to this iPhone’s Keychain, then wake the bike and scan. The app
does not sign in to VanMoof or upload keys, audio, or bike data to a server. Close other bike
apps if they are connected.

- **Gears:** Switch between Automatic and Manual while parked. With the original electronic
  shifter, double-press Boost to shift up; hold Bell and double-press Boost to shift down.
- **Assist:** Japan 24, EU 25, and US 32 km/h are always listed when connected. Sjel
  doesn't use the iPhone’s region to hide profiles. Confirm the profile is permitted for
  your bike where you ride. The bike can reject changes; Sjel does not bypass firmware
  region locks, alter the wheel size, or offer a 37 km/h mode.
- **Bell:** Pick or record a clip up to five seconds, preview on the phone, and upload while
  parked with the app open and at least 20% bike battery. Bluetooth writes do not prove the
  sound plays: press the bike’s bell before riding. The upload overwrites Foghorn / Ping.
  **Restore built-in Bell** selects a separate factory sound; it cannot recover the previous
  contents of the overwritten slot. Keep an audible, road-appropriate bell selected.

The `Sjel` Xcode scheme runs the bike protocol, audio conversion, and session tests against a
simulated bike transport. They do not test over the air. On a real bike, connect with the owner key,
change a permitted profile and shift mode while parked, then power-cycle and reconnect to check
that both persisted. Test the handlebar shifting in a safe area. If you are willing to replace
Foghorn / Ping, upload a short clip, press the bike’s bell, and check **Restore built-in Bell** by
pressing it again.

Protocol references: [VanMoofKit](https://github.com/SvenTiigi/VanMoofKit/tree/d258b2575115f11ccfcfbcb8ecf6dd3c740c30fc) (MIT),
[YABA](https://github.com/stevendoerr-lachance/yaba/tree/3945d9fe1b401c423930abd37e3eb04781228d4e) (MIT,
shifter/profile fields), and [Mooovy](https://github.com/mjarkk/vanmoof-web-controller/tree/97a3f959df1fdaa98836ce1dfac0513961e60369)
(LGPL-2.1, bell container and transfer). Sjel implements the protocol with Apple frameworks
and does not bundle those projects.

## Share sheet

**Sjel** stands in the share sheet of each app that shares a link, text or pictures. If it is missing, turn it on under **More**.

- Share a link and tap **Save** for **Reading**. Add a title or a reason if useful. Find **Reading** in Search or **Library → More Screens → Workshop**.
- Sjel keeps a link sent as text even when the app adds a preview picture. If the server refuses an offline save, open **Reading** to retry or discard the local copy.
- Choose **Event** to read event details on the iPhone and mark **Go**, **Maybe** or **Not**. A link can also become a **Task**, an **Idea** or a **Board** pin. Plain text starts as a **Task**.
- Up to ten pictures go to the board at once, with one line that says why. Sjel sends smaller copies without the place and the time.
  The originals stay in Photos.
- The same link is saved once. A new verdict goes to the event that is there.
- Each item is first written to the App Group and then sent to the web app. Without a connection it stays there, and Sjel sends it when it opens.
  [`SharedItemQueue`](../../sjel-kit/Sources/SjelKit/Plan/SharedItem.swift) has the rules.

### Shortcuts

Import a file from [the Save Reel exporter](../../apple-home-probe/README.md#export-a-shortcuts-file-experimental)
or create a shortcut with Sjel’s **Save Reel** action. In shortcut details, turn on
**Show in Share Sheet** and set the input type to **URLs**. In the action, set **Link** to
**Shortcut Input**, set **Note** to **Ask Each Time**, and turn off **Show When Run**. The action
must point to the currently installed Sjel app, not an old Workbench bundle. Test the new
shortcut from the iOS share sheet before replacing the old one; use **View More → Edit Actions**
to favourite the working shortcut.

For events, tasks and ideas, use **Sjel** in the share sheet. The action **Add Event from Link** stays for your own shortcuts.

For **Save Quote**, import the text share-sheet export or add Sjel’s **Save Quote to Vault**
action to a shortcut that receives **Text**. Set **Quote** to **Shortcut Input** and
**Attribution** to **Ask Each Time**. Use the selection menu’s **Share** action; sharing an entire
page normally passes its URL, not the selected text.

## Limits

- A rescan is a new dated folder; earlier scans stay.
- A failure while recording photos never stops the room scan. The scan then has fewer photos or none.
- `StructureBuilder` can move the rooms of a structure against each other. `capture.json` holds one transform, so
  Sjel saves the one that most walls and objects agree on, with the worst offset in `alignment_error_m`. If a
  room is more than `RoomAlignment.tolerance` off, the scan screen says so. Scan and save such rooms one by one
  for a splat that fits.
- Whether RoomPlan leaves LiDAR depth on for these photos is unverified. Without it, the seed points come from
  ARKit's sparser feature points. To check after a scan, read the `room-capture` log category in Console.
- Closing Sjel while it builds an item model loses the model and the photos.
- The Simulator has no camera, and Vision returns no labels or cutouts there. The recognition limits are estimates until real photos were checked.
