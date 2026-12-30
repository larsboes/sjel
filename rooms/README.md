# RoomsKit

`RoomsKit` is the Swift package that holds the file, item and Handoff contracts the Mac and iPhone
apps share. It has no UI. `RoomsUI` in the same package holds the model, cards, chips, move bar, packing list and
details form of the Gear screen. Both use [SjelKit](../sjel-kit/README.md#records), which reads and changes the web app's records.

| Type | Contract |
|---|---|
| `ScanObject` | One object in a room scan's `objects.json`, written by the iPhone RoomPlan capture and read by Mac furniture matching. Dimensions are in metres. |
| `CaptureFiles` and its manifests | File names, folders and coordinates of raw room and item captures and trained splats. Read by the capture tool in Python too. |
| `Frontmatter` | Reads and changes the top-level keys of a note's YAML frontmatter. A value keeps its text through repeated reads and writes. |
| `GearItem` | One item: its web app record, with the newest photo and 3D model from `Atlas/Items/Assets/<name>/` in the vault. |
| `GearPlaces`, `GearFilter`, `GearSection` | The room and shelf of each item, the filter chips with counts, and the groups. |
| `GearModel` in `RoomsUI` | Loads the items and makes every change to them. A move changes all chosen items or none, and can be undone unless it was made offline. |
| `GearDetails`, `GearDraft` | The packing and wish fields of an item. A save writes only the changed ones. |
| `PackingList`, `PackingStore` | The kinds of trip and the ticks, in `Packing.json` in Sjel's iCloud folder. Both devices use it. |
| `Outfit`, `OutfitLayer` | A saved set of clothes. The layer of a piece, such as trousers, comes from the words of its name, because gear has only the category. |
| `OutfitAdvisor` | Suggests a set for cold, mild or warm days and rain. Fixed rules, no model and no network. It gives its reasons and rests what was worn in the last week. |
| `OutfitsPage` in `RoomsUI` | Today's idea, the planned and the saved sets, and the picker with one row of pictures for each layer. |
| `NewItem` | The values and the text of a new item. |
| `ItemDuplicateMatcher` | Finds the items that a photographed item could already have, by code and name. It only suggests. |
| `RoomObjectMatcher` | Suggests owned items for a scanned piece of furniture by size and name. It never links one. |
| `SjelHandoff` | The Handoff activity type and `userInfo` keys that open the same screen on the other device. |

The Mac and iPhone projects link the package (`mac/Sjel/project.yml`, `ios/Sjel/project.yml`).
Change a contract here, then build both apps.

## Test

```sh
swift test --package-path rooms
```

`shell/verify-all --all` runs the same tests.
