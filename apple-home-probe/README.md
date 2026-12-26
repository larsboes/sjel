# Apple Home Probe

A standalone Mac Catalyst app and local CLI using Apple's HomeKit framework directly.
The target keeps HomeKit permission separate from Sjel's macOS and iPhone apps.
There are no runtime dependencies, listeners, agents that stay running, or cloud
accounts. The GUI only inspects; the CLI can also apply explicit changes.

## Build

From this directory, with Xcode and XcodeGen:

```sh
xcodegen generate
xcodebuild -project AppleHomeProbe.xcodeproj -scheme AppleHomeProbe \
  -destination 'generic/platform=macOS,variant=Mac Catalyst' \
  -derivedDataPath .build/unsigned CODE_SIGNING_ALLOWED=NO build
```

This only checks compilation. A live build needs an Apple Development profile for
this Mac and the probe's bundle identifier in `project.yml`. Select the signing team
on the probe target, not on the existing Sjel app.

If Xcode can't include the HomeKit entitlement in a new Mac Catalyst profile,
provision the same target and bundle identifier for **Any iOS Device** first; build
only, do not install it on a phone. Then build for **My Mac (Mac Catalyst)**. Verify
that the signed app and its embedded profile both carry `com.apple.developer.homekit`
before testing access.

## Use

For the CLI, build the signed **Debug** app into `.build/signed` (Xcode build setting
or `xcodebuild -derivedDataPath .build/signed` with the same Mac Catalyst scheme).
Run that app, click **Inspect Apple Home**, and respond to Apple's permission prompt.

```sh
./home --help
./home homes
./home scenes HOME_UUID
./home scene HOME_UUID SCENE_UUID
./home run HOME_UUID SCENE_UUID  # preview; does not run the scene
```

The CLI launches a short-lived instance of the signed app, emits JSON, and exits.
It takes UUIDs from inventory commands rather than guessing from names. Mutating
commands only preview unless invoked with `--apply`. This prevents accidental
writes; it is not an authorization boundary for other processes running as the
same user. Request approval for actual household changes, and don't retry a
timed-out write without re-reading state. The app does not save an inventory.
The CLI removes its private temporary reply files after each invocation.

The CLI covers accessories and their scalar characteristics, rooms, scenes, and
enabling or linking scenes to existing automations. `homes` also reports HomeKit's
aggregate `hubState`. This is not a list of hubs or a test of remote access from a
resident's phone. The CLI does not create automation triggers, manage household
membership, or configure hubs. Favorites and Home View layout are Apple Home app
settings outside the public HomeKit API.

### Export a Shortcuts file (experimental)

```bash
set -o pipefail
umask 077
work=$(mktemp -d)
./home export-scene-shortcut HOME_UUID SCENE_UUID \
  | jq -er 'select(.ok and (.result.signed == false)) | .result.shortcutBase64' \
  | /usr/bin/base64 -D > "$work/Scene Button.shortcut"
plutil -lint "$work/Scene Button.shortcut"
```

This exports one native **Control Home** action. The live HomeKit IDs select the
Home and scene; Shortcuts needs different model IDs. The exporter uses Python 3
to read those from Apple Home's cache, matching by exact names and rejecting
ambiguous matches. Open Apple Home to refresh the cache if a scene is missing.
It does not write that cache or the Shortcuts library, run the scene, use an HA
token, or sign the file. The formats are undocumented; see [cider-cli's scene
format][scene-format] and [Home cache notes][cache-format]. Home and scene IDs
are private household data; keep the output local until sharing is approved.

The export commands share the same unsigned JSON/base64 output:

| Export | What it runs after import |
|---|---|
| `export-scene-shortcut HOME SCENE` | The existing Apple Home scene. |
| `export-link-shortcut HTTP_URL` | Opens the page, with no embedded credentials, query, or fragment. |
| `export-ha-summary-shortcut SENSOR_ENTITY` | Companion's **Render template** and **Show Content**, with no embedded server credential. Select the server on the recipient device if it is not filled by the app. This is for HA admin users, not the family share. |
| `export-save-reel-shortcut SJEL_BUNDLE SJEL_TEAM` | Sjel's **Save Reel** App Intent from the URL share sheet. The link is Shortcut Input and the note is Ask Each Time. |
| `export-save-quote-shortcut SJEL_BUNDLE SJEL_TEAM` | Sjel's **Save Quote to Vault** App Intent from the text share sheet. The quote is Shortcut Input and attribution is Ask Each Time. |

For Sjel exports, take the app bundle and signing team from the iOS target. Keep the
files private. Export does not run an intent or open the vault.

For approved private distribution, make a signed copy in a separate directory
using Apple's CLI. Keep the intended button name in the filename: Shortcuts uses
it on import. This does not create an iCloud sharing link.

```sh
mkdir -m 700 "$work/signed"
shortcuts sign --mode people-who-know-me \
  --input "$work/Scene Button.shortcut" --output "$work/signed/Scene Button.shortcut"
```

The recipient must already have access to the shared Home. Confirm on their
phone that the imported action still names the intended scene before running it.
No additional app or subscription is needed to run a working import.

Check the encoding on synthetic UUIDs without Home access:

```sh
work=$(mktemp -d)
swiftc Sources/SceneShortcut.swift Tests/SceneShortcutTest.swift -o "$work/scene-test"
"$work/scene-test"
PYTHONDONTWRITEBYTECODE=1 python3 -m unittest discover -s Tests -p 'test_*.py'
```

[scene-format]: https://docs.rs/cider-cli/latest/src/cider/sources/shortcuts.rs.html
[cache-format]: https://docs.rs/cider-cli/latest/src/cider/sources/home.rs.html

### Check the live path without changing the house

Use `homes` to find the expected home, `scenes` to find an existing scene, and
`scene` to verify its expected accessory and action. Invoke `run` **without**
`--apply` and check that the returned JSON says `applied: false`. An unknown UUID
should return `ok: false` and a nonzero exit. This checks native HomeKit reads and
the preview boundary without running a scene or controlling a device.
