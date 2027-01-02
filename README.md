<p align="center"><img src="ios/Sjel/Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png" alt="Sjel mark: a cream hedgehog on teal" width="96"></p>

<h1 align="center">Sjel</h1>

<p align="center">Personal apps and automation for one iPhone, one Mac and a homelab.<br>
Trips, goals, rooms, money, sleep and the upkeep of the machines, in apps shaped around one person.</p>

<p align="center">
  <a href="#try-it">Try it</a> ·
  <a href="#what-it-does">What it does</a> ·
  <a href="#how-it-fits-together">How it fits together</a> ·
  <a href="#tools">Tools</a> ·
  <a href="#make-it-yours">Make it yours</a> ·
  <a href="docs/Vision.md">Vision</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/life-dark.jpg">
  <img src="docs/images/life-light.jpg" alt="The Life page: three goals as picture cards, each with its next step">
</picture>

Sjel is built around its owner's own setup and in daily use. You can read it, fork it and send changes.
It is not a finished product, and there is no support. All pictures here show invented records.

## Try it

The web app runs with invented records on any computer with [Bun](https://bun.sh). It needs no account, no homelab and no vault:

```sh
git clone https://github.com/larsboes/sjel
cd sjel/web
bun install
bun run demo
```

Open <http://127.0.0.1:5180>. The records are in a temporary folder that goes away when you stop the demo.

The iPhone, Watch and Mac apps need Xcode and your own Apple developer team. Read [Make it yours](#make-it-yours) before you build them.

## What it does

| Area | What you get |
|---|---|
| **Today** | The next departure, event or decision first. Everything that needs no attention stays quiet. |
| **[Trips](web/README.md#trips)** | A plan for each day with ideas, packing, costs and train connections. It points out overlapping times and nights without a stay. |
| **[Map and graph](web/README.md#explore)** | One map and one graph of trips, places, films, events, goals and gear, with the reason for each link. |
| **[Life](web/README.md#goals-and-the-board)** | Goals with a next step, a free board of pictures, and a look back at the year. |
| **[Rooms](room-capture/README.md)** | Scan a room with the iPhone, plan its furniture, and walk through it as a Gaussian splat. |
| **[Soundscape](soundscape/README.md)** | Generated sound for focus and sleep, with a smart alarm on the iPhone and the Watch. |
| **[Finance](finance/README.md)** | Checks bank exports against a ledger, and shows net worth and investments. It places no orders. |
| **[Mac upkeep](mac/Sjel/README.md)** | Storage, updates, security findings, photo review and mail in one app. |

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="docs/images/trip-dark.jpg">
  <img src="docs/images/trip-light.jpg" alt="A trip plan: the days on the left, the stops of one day in the middle, costs and open problems on the right">
</picture>

## How it fits together

```mermaid
flowchart LR
  phone["iPhone and Watch"] <--> web
  mac["Mac app"] <--> web
  browser["Browser"] <--> web
  tools["Mac tools"] --> web
  tools <--> vault
  phone <--> vault
  mac <--> vault
  web[("Web app on the homelab<br>holds the records")]
  vault[("Obsidian vault<br>holds the knowledge")]
```

- **The web app holds the records** and checks each change. It runs on one homelab node behind Tailscale.
- **The Swift apps** do what native does best: sensors, sound, sleep, widgets and what must work offline. They show some web pages as their own screens
  ([the rule](AGENTS.md#web-or-swift)).
- **Each tool stands alone.** It builds and runs with its own dependencies. There is no shared build layer and no manager on top.

Start a new screen on the web so the same view works on both devices.
Use native code when a device API, offline capture or a measured performance advantage calls for it.
Keep validation, sync and undo on the server. [Web or Swift](AGENTS.md#web-or-swift) covers the choice.

### Where data lives

The [Obsidian](https://obsidian.md) vault keeps knowledge. Everything else moves to Sjel one kind at a time, and stays in the vault until then.
Each kind has one home:

| Data | Home | In the vault |
|---|---|---|
| Gear | The [web app](web/README.md#records) | Photos and models used by the apps |
| Places and people | The [web app](web/README.md#records) | Links to records |
| Trips: plans, packing lists and costs | The [web app](web/README.md#trips) | Trip notes and assets used by native features |
| Tasks with steps or a date | The [web app](web/README.md#tasks) | |
| Links to read and publications to follow | [Reading](web/README.md#reading) and the [private subscription file](feed-triage/README.md#daily-subscriptions) | Knowledge, saved articles, papers and books |
| Ledger and finance settings | `~/Library/Application Support/Sjel/Finance`, as CSV and TOML ([Finance](finance/README.md)) | Statements, decisions and the note `Ledger.md` |
| Projects and plans | A private repository, shown by the [web app](web/README.md#projects) | |
| Content of the [atlas](web/README.md#atlas) | The private repository | |
| Personal settings | `~/.config/sjel` ([private values](shell/README.md#private-values)) | |
| Journal | Markdown in the private repository, shown and edited in the [web app](web/README.md#journal) | Native capture files and trip assets |
| Documents and coursework files | Local Documents, grouped by subject. Credential papers stay in confidential storage. | Course notes, learning assets and links |
| Reading copies of papers and books | Library in the vault | Files and notes |
| Recipes and event proposals | [Web records](web/README.md#records) | Sources and supporting assets |

To move another kind, the owner decides first. Then extend the backup, compare the tool's results before and after,
and update this table and the Vault Contract in the same change.

Retiring an old system means moving the information worth keeping to its owner, not recreating the old app's database.
A successful export does not prove that the copy is complete or recoverable, so delete the old source in a separate step.
The vault's `Resources/Rules/Inbox rules.md` → **Retire a source system** has the checks, and `Document rules.md` beside it owns the filing formats.

Private media, app state and machine reports stay outside Git. Secrets stay in the keychain.

## Tools

**Apps**

| Tool | What it does |
|---|---|
| [Sjel for iPhone and Watch](ios/Sjel/README.md) | Today, map, sound and sleep. Scans rooms and items, and captures notes and photos |
| [Sjel for Mac](mac/Sjel/README.md) | Trips, rooms, photo review, mail, media, storage and security. Finds out [why the disk is full](mac/Sjel/README.md#storage-review) |
| [Web app](web/README.md) | Stores the records and shows them in the browser and inside the apps |
| [Apple Home Probe](apple-home-probe/README.md) | Inspects Apple Home, and previews or applies explicit HomeKit changes |

**Swift packages that the apps share**

| Tool | What it does |
|---|---|
| [SjelKit](sjel-kit/README.md) | The look, the `sjel://` links, the rules of Today and the client of the web app |
| [Soundscape](soundscape/README.md) | The sound engine and player, with sleep and the smart alarm |
| [RoomsKit](rooms/README.md) | The files of room scans, the vault inbox and Handoff |
| [HomelabKit](homelab/README.md) | The status of the homelab nodes |
| [LearningKit](learning/README.md) | Learning cards and review progress |
| [Photo Review](photo-review/README.md) | Photo culling, also as a standalone pilot |

**Travel, mail and reading**

| Tool | What it does |
|---|---|
| [Rail](rail/README.md) | Compares German train journeys against an arrival deadline, with punctuality statistics and Sparpreis fares |
| [Travel](travel/README.md) | Imports Google Saved lists, and matches Timeline visits on the Mac |
| [Mail triage](mail-triage/README.md) | Previews Gmail cleanup, and ranks mail that needs review with a local model |
| [Feed triage](feed-triage/README.md) | Ranks RSS and Atom items against your interests, and saves what you keep |
| [Reels](reels/README.md) | Turns Reels shared from the iPhone into notes |

**Vault, documents and records**

| Tool | What it does |
|---|---|
| [Vault intake](vault-intake/README.md) | Reads PDFs as Markdown, reviews and splits scans, and previews imports |
| [Vault backup](vault-backup/README.md) | Encrypts the vault on the Mac and sends nightly snapshots to the homelab |
| [Drive publish](drive-publish/README.md) | Publishes selected notes to a private Drive folder for agents on the go, brings what they save into the vault inbox, and [moves documents out of the vault](drive-publish/README.md#documents-out-of-the-vault) |
| [Obsidian plugins](obsidian/README.md) | Local plugins and reviewed patches |
| [Records export](records-export/README.md) | Turns vault notes into the import file of the web app |
| [Item records](item-records/README.md) | Compares the old iCloud Gear records with the old notes |
| [People contacts](people-contacts/README.md) | Moves phone numbers, emails and birthdays to Google Contacts |
| [CV builder](cv/README.md) | Renders targeted PDFs from one private master |

**Home, money and media**

| Tool | What it does |
|---|---|
| [Room capture](room-capture/README.md) | Copies captures from the iPhone and trains a Gaussian splat of a room on the Mac. [`web/render-room`](web/README.md#pictures-of-a-layout) renders a planned layout |
| [Finance](finance/README.md) | Checks bank exports, subscriptions and holdings, and compares contribution scenarios |
| [Music](music/README.md) | Builds tagged songs and albums for a local Music library |
| [Gatherings](gatherings/README.md) | A Karaoke library as a Cloudflare Worker, which keeps its data and secrets there |

**Upkeep**

| Tool | What it does |
|---|---|
| [Shell](shell/README.md) | Terminal setup, Homebrew list, schedules, [build cleanup](shell/README.md#build-cleanup) and the repo gate |
| [Security](security/README.md) | Scans repositories, apps and installed software for known vulnerabilities and leaked secrets |
| [Discord](discord/README.md) | Checks the identity and permissions of one server bot |
| [Assets](assets/README.md) | The app icon |

## Make it yours

1. **Tools.** Install them on the Mac with `brew bundle --file shell/Brewfile`. To use one tool only, follow its README instead.
2. **Settings.** Personal values are in `~/.config/sjel`, not in the code. Copy the example of each tool that you use
   ([list](shell/README.md#private-values)). Sjel copies this folder to your iCloud Drive. Turn that off with `shell/private-values off`.
3. **Vault.** The tools use the iCloud vault named `Vault`. Set `SJEL_VAULT` to use another one.
   The Mac app opened from Finder or the Dock does not see this variable and always uses `Vault`.
   Several tools write into the vault, so try them on a test vault first. They expect these folders:

   | Folder | Holds |
   |---|---|
   | `Atlas/Items`, `Atlas/Places`, `Atlas/People` | One note for each item, place or person |
   | `Atlas/Events/Trips` | One folder for each trip |
   | `Areas/Finance`, `Areas/Housing`, `Areas/Digital/Security` | Notes about finance, flats and room scans, security reports |
   | `Journal/Mood`, `Journal/Monthly`, `Journal/Reflections` | Check-ins and reviews |
   | `Inbox` | New captures that are not sorted |
   | `Projects` | Projects and their tasks |

4. **App identity.** Apple ties an app ID to one developer account. Before you build the apps, replace the owner's ID and team everywhere:

   ```sh
   rg -l 'larsboes|52Q4FQ5XN8' -g '!*.md' -g '!LICENSE' | xargs sd 'io([.~])github([.~])larsboes' 'com${1}example${2}you'
   rg -l '52Q4FQ5XN8' -g '!*.md' | xargs sd '52Q4FQ5XN8' 'YOURTEAMID'
   ```

   Use your own reverse domain and team ID. Do this before the first install: the ID also names the folders that hold the app's data.
5. **Checks.** Run `bash shell/verify-all`. It exits 0 when every check passes. `--all` also builds the Swift packages and the Apple apps.
   `--changed` builds only those that your change can reach.
6. **Install.** [AGENTS.md](AGENTS.md#install-what-you-change) has the command for each part.

## Supported platforms

The Apple apps and Swift packages support only the newest major release of macOS, iOS and watchOS, now 27. They have no fallbacks for older releases.
[Move to a new Apple release](shell/README.md#move-to-a-new-apple-release) has the steps.

## Contributing

A change is welcome when it fits the [vision](docs/Vision.md#public-code), or arrives finished and only needs a merge.
Read [AGENTS.md](AGENTS.md) before you change code, and [Design](docs/Design.md) before you change a screen.
This repository is public, so use invented data in tests and samples. The [conduct policy](CODE_OF_CONDUCT.md) applies.

Report a vulnerability [in private](SECURITY.md#report-a-vulnerability-privately).

## Projects I use and like

These are references to investigate, not dependencies. Two sources list more: [GPUI](https://github.com/zed-industries/gpui) for framework changes and
[Awesome GPUI](https://zed-industries.github.io/awesome-gpui/) for new projects.

| Project | What to compare in Sjel |
|---|---|
| [disktree](https://github.com/tobi/disktree) | [Storage Review](mac/Sjel/README.md#storage-review): the idea behind its map. Sjel also colours each tile by what removing it means. |
| [Quiet](https://github.com/s1dashu/quiet-md) | Markdown tools: how can a person and an agent edit plain files without losing work? |
| [Sonora](https://github.com/sonorahq/sonora) | Music: how does the player keep the current track visible while browsing? |
| [ELYTerminal](https://github.com/ELY-Open-Source/ELYTerminal) | Workbench: how does keyboard navigation work across terminal panes? |
| [Pulsar Native](https://github.com/Far-Beyond-Pulsar/Pulsar-Native) | Rooms: how does the editor connect a selection in a 3D scene to its inspector? |
| [GPUI Kit](https://github.com/longbridge/gpui-kit) | Archived desktop UI: compare lists and inputs before reviving custom components. |
| [gpui-mobile](https://github.com/itsbalamurali/gpui-mobile) | Mobile experiments: check platform support and compatibility with the archived app before any trial. |

## Names and history

Sjel was formerly called Smiverk. The earlier Rust and GPUI app is halted. Its code, plans and open tasks are on the branch
[`gpui`](https://github.com/larsboes/sjel/tree/gpui). The current code was developed in a private repository until 2026-12-27,
so its history here starts with copies. Plans, tasks and research stay in a private repository.

<details>
<summary>Names that must stay as they are</summary>

The Apple projects and schemes are named `Sjel`. The display name comes from `SJEL_DISPLAY_NAME` in each Xcode project. Changing it does
not change install identity. Bundle IDs and App Groups use `io.github.larsboes.sjel` since 2026-12-11.

Names that still say `smiverk` are compatibility identifiers. Renaming one breaks stored sign-ins or orphans existing data:

- keychain services, and the code-signing identifier of the Google Calendar helper
- `SMIVERK_*` environment variables
- Mac `@AppStorage` keys and scene IDs
- the `~/Music/Smiverk Imports` staging folder
- the markers that tools write into vault notes and song tags

Local state and caches use `Sjel` paths. Soundscape and Photo Review move a leftover `Application Support/Smiverk` folder on first access,
and the music tools move `Application Support/smiverk-music`.

</details>

## Licence

[AGPL-3.0-only](LICENSE). [Third-party work](THIRD_PARTY.md) lists what Sjel copies or adapts, with its licences.
