# Sjel

Personal apps and automation for one Mac, one iPhone and an [Obsidian](https://obsidian.md) vault. Sjel is built around its owner's own setup.
You can read it, fork it and send changes. It is not a finished product, and there is no support.

The earlier Rust and GPUI app is halted. Its code is on the branch [`gpui`](https://github.com/larsboes/sjel/tree/gpui).

Each tool runs on its own and keeps its own dependencies. Start with the README of one tool.

## Tools

- [Mail triage](mail-triage/README.md) previews Gmail cleanup decisions and uses a local model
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

## Supported platforms

- macOS, iOS and watchOS 27 or later for the apps, with Xcode and XcodeGen. The command-line tools need `uv`, and some need Bun or Rust.
- The [Brewfile](shell/Brewfile) lists the programs of the owner's Mac. Install only what your tool's README names.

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

## Checks

Each tool's README names its own check. `shell/verify-all` runs them all, and expects the owner's full setup.

## Licence

[AGPL-3.0-only](LICENSE). [Third-party work](THIRD_PARTY.md) lists what comes from others, with its licences.
