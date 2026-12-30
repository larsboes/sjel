# Sjel

<img src="ios/Sjel/Sources/Assets.xcassets/AppIcon.appiconset/icon-1024.png" alt="Sjel mark: a cream hedgehog on teal" width="88">

Personal apps and automation for one Mac, one iPhone and an [Obsidian](https://obsidian.md) vault. Sjel is built around its owner's own setup.
You can read it, fork it and send changes. It is not a finished product, and there is no support.

Obsidian is the home of what the owner writes, Sjel of [structured data](#data-ownership-and-retiring-old-systems) that an app handles better.
Each tool runs on its own and keeps its own dependencies. There is no shared build layer and no manager on top.

| Read | When |
|---|---|
| [Vision](docs/Vision.md) | To decide whether a change fits, or what to do next. |
| [AGENTS.md](AGENTS.md) | Before you change code: the clean-code gate and the install table. |
| [shell/](shell/README.md) | To set up a Mac or run the repo gate. |
| Each tool's README | To use or change that tool. |

## Get started

To use one tool, start with its README. To set up the whole repository:

1. Install the tools: `brew bundle --file shell/Brewfile`.
2. Run the gate: `bash shell/verify-all`. Add `--all` to build the Swift packages and Apple
   apps, or `--changed` to build only those that your change can reach. It exits 0 when every check passes.
3. Install what you changed with the command in [AGENTS.md](AGENTS.md#install-what-you-change).

## Make it yours

1. **Settings.** Personal values are in `~/.config/sjel`, not in the code. Copy the example of each tool that you use
   ([list](shell/README.md#private-values)). Sjel copies this folder to your iCloud Drive. Turn that off with `shell/private-values off`.
2. **Vault.** The tools use the iCloud vault named `Vault`. Set `SJEL_VAULT` to use another one. They expect these folders:

   | Folder | Holds |
   |---|---|
   | `Atlas/Items`, `Atlas/Places`, `Atlas/People` | One note for each item, place or person |
   | `Atlas/Events/Trips` | One folder for each trip |
   | `Areas/Finance`, `Areas/Housing`, `Areas/Digital/Security` | Ledger and statements, flats and room scans, security reports |
   | `Journal/Mood`, `Journal/Monthly`, `Journal/Reflections` | Check-ins and reviews |
   | `Resources/Inbox` | New captures that are not sorted |
   | `Projects` | Projects and their tasks |

   Try a tool on a test vault first. Several tools write into the vault.
3. **App identity.** Apple ties an app ID to one developer account. Before you build the apps, replace the owner's ID and team everywhere:

   ```sh
   rg -l 'larsboes|52Q4FQ5XN8' -g '!*.md' -g '!LICENSE' | xargs sd 'io([.~])github([.~])larsboes' 'com${1}example${2}you'
   rg -l '52Q4FQ5XN8' -g '!*.md' | xargs sd '52Q4FQ5XN8' 'YOURTEAMID'
   ```

   Use your own reverse domain and team ID. Do this before the first install: the ID also names the folders that hold the app's data.

## Tools

- [Mail triage](mail-triage/README.md) previews Gmail cleanup decisions, prepares the Mail page of the Mac and uses a local model
  to rank mail that needs review.
- [Feed triage](feed-triage/README.md) fetches RSS/Atom feeds, ranks items locally against a
  vault interest profile and feedback history, and saves kept items to `Resources/Inbox/`.
- [Rail](rail/README.md) compares through-ticket journeys against an arrival deadline, queries local
  Deutsche Bahn punctuality stats, and checks archived fare tables for Sparpreis drops on request.
- [Obsidian plugins](obsidian/README.md) holds local vault plugins and reviewed patches to
  Calendar Bases and Dynamic Views. Each plugin builds independently.
- [Travel](travel/README.md) imports Google Saved lists into the web app, adds
  OpenStreetMap coordinates you confirm, and matches Timeline visits locally.
- [Drive publish](drive-publish/README.md) publishes selected vault notes to a private Drive
  folder as Google Docs, one way, so Gemini on the iPhone can answer from them.
- [Finance](finance/README.md) checks bank exports against the yearly ledger and shows gaps in statement coverage.
  It also tracks subscriptions, checks holdings and compares contribution scenarios.
- [Apple Home Probe](apple-home-probe/README.md) inspects Apple Home and previews or applies
  explicit HomeKit changes through its signed Catalyst app.
- [LearningKit](learning/README.md) shares learning cards and review progress across the Apple apps and widgets.
- [HomelabKit](homelab/README.md) shows the homelab nodes' status on Mac and iPhone, loaded on
  request, with a Today card only when a node needs you.
- [SjelKit](sjel-kit/README.md) holds the `sjel://` routes, Back and Forward, the Today moment rules and the card components that the Mac and iPhone apps share.
- [Discord](discord/README.md) checks the Server-Help bot's identity and server permissions.
- [Shell](shell/README.md): the terminal setup, dotfiles, Homebrew list, keychain-backed agent
  variables, opt-in schedules and the repo gate `shell/verify-all`.
- [Sjel for iPhone and Watch](ios/Sjel/README.md): room scans (RoomPlan), item scans (Object Capture),
  new items from photos, and Soundscape, written straight into the vault.
- [Soundscape](soundscape/README.md): shared pure-Swift generative audio engine (`SoundscapeKit`)
  and Endel-inspired player used by Sjel on Mac and iPhone. Sleep and the smart
  alarm are one of its modes.
- [Sjel for Mac](mac/Sjel/README.md) reviews photos, opens vault room scans and
  prepares media. Photo Review keeps session state in Mac Application Support. For "why is the
  disk full", run [`mac/Sjel/storage-report`](mac/Sjel/README.md#storage-review).
  [Preview Sjel build cleanup](shell/README.md#build-cleanup) with `shell/clear-builds --all --preview`.
- [RoomsKit](rooms/README.md) holds the room-scan, vault inbox and Handoff contracts that the Mac
  and iPhone apps share.
- [Room capture](room-capture/README.md) copies room and item captures from the iPhone and trains a
  Gaussian splat of a room on this Mac.
- [Assets](assets/README.md) hold the app icon.
- [Photo Review](photo-review/README.md) is the `PhotoReviewKit` package that the Mac app links,
  plus a standalone pilot.
- [Gatherings](gatherings/README.md) holds the Karaoke Cloudflare Worker. The Karaoke deck library stays outside the checkout.
- [Web app](web/README.md) shows open decisions, security updates, projects and tools in the browser.
  It runs on a homelab node behind Tailscale and stores the records that move out of the vault.
- [CV builder](cv/README.md) renders targeted PDFs from the private vault master for a
  selected profile and language.
- [Item records](item-records/README.md) compares the old iCloud Gear records with the old notes. It does not update the web app.
- [Records export](records-export/README.md) turns the gear, place, person and trip notes into the import bundle of the web app.
- [People contacts](people-contacts/README.md) moves phone numbers, emails and birthdays from
  Sjel records to Google Contacts.
- [Music](music/README.md) builds tagged songs and albums for a local Mac Music library.
- [Security](security/README.md) scans repositories, apps and installed software for known
  vulnerabilities and leaked secrets, then pi triages the result into a vault dashboard.
- [Reels](reels/README.md) turns Reels shared from the iPhone into Reel notes, triggered by a
  launch agent, and downloads public reels logged out.
- [Vault backup](vault-backup/README.md) encrypts the vault on the Mac and sends nightly snapshots to the homelab.
- [Vault intake](vault-intake/README.md) reads [one PDF as Markdown](vault-intake/README.md#read-one-pdf-as-markdown),
  checks [local reading batches](vault-intake/README.md#run-a-local-reading-batch), reviews and
  splits scans, recovers Notability files and previews staged imports without filing them.

Vault-connected tools default to the iCloud vault,
`~/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault`. Set `SJEL_VAULT` to use
another vault or a test fixture. Other personal values are in [private files](shell/README.md#private-values), not in the code.
Sjel [copies them to iCloud Drive](shell/README.md#private-values) unless you turn that off.

## Licence

[AGPL-3.0-only](LICENSE). [Third-party work](THIRD_PARTY.md) lists what Sjel copies or adapts, with its licences. The Mac app opened from Finder does not inherit shell
variables. The [Reels launch agent](reels/README.md) uses the vault selected when its plist is
generated, not the shell environment when it runs.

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

Sjel was formerly called Smiverk. The earlier Rust and GPUI app is halted. Its code is on the branch
[`gpui`](https://github.com/larsboes/sjel/tree/gpui). The current code was developed in a private repository until 2026-12-27,
so its history here starts with copies. Plans, tasks and research stay in a private repository.

The Mac, iPhone and Watch apps are also called Sjel. The local checkout is `~/Developer/sjel`.
The Apple projects and schemes are named
`Sjel`. The display name comes from `SJEL_DISPLAY_NAME` in each Xcode project. Changing it does
not change install identity. Bundle IDs and App Groups use `io.github.larsboes.sjel` since
2026-12-11. Names that still say `smiverk` are compatibility identifiers: keychain services
and the code-signing identifier of the Google Calendar helper, `SMIVERK_*` environment variables,
Mac `@AppStorage` keys and scene IDs, the `~/Music/Smiverk Imports` staging folder, and the
markers that tools write into vault notes and song tags. Renaming one breaks stored sign-ins or
orphans existing data, so keep them. Local state and caches use `Sjel` paths. Soundscape and
Photo Review move a leftover `Application Support/Smiverk` folder on first access, and the music
tools move `Application Support/smiverk-music`.

## What stays outside this repo

Private media, local app state, machine reports and personal documents stay outside Git.
Personal documents go to the vault. Cloudflare hosts the deployed Workers and
their data and secrets. Other projects stay in
separate repositories next to Sjel in `~/Developer`. The folder sets what the security autopilot may change.
It only reports on a repository that is directly in `~/Developer`, because no group lists its folder
([Project groups](security/README.md#autopilot)).

## Supported platforms

The Apple apps and Swift packages support only the newest major release of macOS, iOS and
watchOS, now 27. Use the newest APIs without fallbacks for older
releases. When Apple ships a new major release, change all of these in one commit:

1. Raise `deploymentTarget` in `mac/Sjel/project.yml`, `ios/Sjel/project.yml` and
   `apple-home-probe/project.yml`, and `platforms` in each `Package.swift`. A new `.v` platform
   version can need a newer `swift-tools-version`: version 27 needs 6.4.
2. Remove the `#available` and `@available` checks that the new minimum makes true.
3. Fix the deprecation warnings that the new SDK reports.

Migrated at 27 (2026-12-11): `SoundscapePlayer.swift` (`AVAudioEngine.connectNode(_:to:format:)`
and `resumptionRecommendationNotification`) and `QuickNoteView.swift`
(`didBecomeInactiveNotification`) compile cleanly with zero OS 27 deprecation warnings. Live
interruption and playback behavior still needs a check on a physical iPhone.

## Data ownership and retiring old systems

The vault keeps knowledge. Everything else moves to Sjel one kind at a time, and stays in the vault until then.
Markdown and private settings go into a private repository beside this one, records into the web app.
Each kind has one home:

| Data | Home | In the vault |
|---|---|---|
| Ledger and finance settings | `~/Library/Application Support/Sjel/Finance`, as CSV and TOML ([Finance](finance/README.md)) | Statements, decisions and the note `Ledger.md` |
| Trips: plans, packing lists and costs | The [web app](web/README.md#trips) on the homelab | The old trip notes, tickets, documents and the journal |
| Places and people | The [web app](web/README.md#records) on the homelab | The old notes, which nothing updates |
| Gear | The [web app](web/README.md#records) on the homelab | Old notes, photos, models and documents |
| Content of the [atlas](web/README.md#atlas) | The private repository | |
| Tasks with steps or a date | The [web app](web/README.md#tasks) on the homelab | |
| Projects and plans | The private repository, shown by the [web app](web/README.md#projects) | |
| Journal | The vault. It moves to the private repository | |
| Everything else | The vault | |

To move another kind, the owner decides first. Then extend the backup, compare the tool's results before and after,
and update this table and the Vault Contract in the same change. Operational state belongs to the app that uses it.
Retiring an old system means moving the information worth keeping to its owner, not recreating the old app's database. Keep secrets in the OS keychain and respect the vault's access
boundaries.

The vault's `Resources/Rules/Document rules.md` owns filing formats. See
`Resources/Rules/Inbox rules.md` → **Retire a source system** for retirement checks. Sjel's [Vault intake](vault-intake/README.md) owns the tool procedures.
Keep comparison and conversion separate from deleting a legacy source: a successful export is
not proof that the retained copy is complete or recoverable.

The initial one-time importers (`sjel-migration/`, `finance-import/`) remain available at commit
`e107280`.
