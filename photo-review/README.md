# Photo Review

A local, read-only culling tool for macOS. Choose a batch of visible items in the size picker.
Confirmed Photos bursts stay together. Apple Vision groups other similar stills and suggests
keepers and shots to check (blink and smile hints come from CoreImage `CIDetector` on the
analysis preview, so small faces in group shots are unreliable). **References** includes screenshots and likely reference images
even if they also belong to a comparison group. Videos show duration but aren't quality-scored. Each still shows its Vision score from 0 to 100.

**Newest first** reads the scope's metadata, then analyzes enough items to fill a page and
finish its open groups. That can include another 120 seconds of shots, or the rest of the
capture day in an album. The header says **about** when the batch count is an estimate.
**Lowest score first** needs scores across the entire album selection before the first page.
With **Fetch iCloud previews** enabled, either order can request media beyond the current page.

Batch size is a target. A group that won't fit starts the next page. A larger group gets a page
to itself. **Lowest score first** ranks a group by its weakest adjusted score, not by its average.
Reopening a saved batch loads only its original IDs, including sessions saved before grouped paging.

Use the review groups to compare scenes, not to identify duplicates. For photos and Live Photos,
the Vision distance limit is 0.75 within four seconds and 0.5 within 120 seconds of the first shot.
Albums also compare shots on the same calendar day at 0.42. These wider groups require manual review.
Videos and screenshots use the stricter folder checks within those windows and always require manual review.
Undated items stay separate unless Photos confirms a burst.

Compare previews and make your own **Keep**, **Undecided**, **Discard?**, or **Skip** marks.

```sh
cd ~/Developer/sjel/photo-review
bash build.sh
open ".build/Photo Review.app"
```

Click **Review latest 75** and grant Photos access. The macOS permission covers reading and
writing, but this app only reads. Hidden photos and Shared Albums are excluded. If previews
are missing, optionally enable **Fetch iCloud previews** and click **Reload previews**.
Compare plays video and Live Photo motion when available. It keeps the visible previews
and up to six neighbors in memory. Closing the view cancels pending requests. Prefetch
uses the same **Fetch iCloud previews** setting as the visible items.

Pinch to zoom or use **Z** for detail. Drag to pan both images. **100%** shows one
image pixel per screen pixel on each display. Detail requests full-size stills for the
visible panes only. If unavailable, it labels the preview. Zooming pauses video playback.

Compare marks differences with **≠**, including a value missing on one side. It shows
exposure and lens data from the original still, displayed pixel dimensions and the
original file size (the still component for Live Photos). With fetching enabled,
reading EXIF can download the original. Unknown fields say **Missing**.

Library review caches feature prints, scores, face hints and text presence locally in
`Application Support/Sjel/PhotoReview/Features`. It stores no preview or recognized text there.
Reopening reads the visible previews again but reuses analysis for the same asset ID, Photos
modification date and algorithm version. Missing previews and failed prints or scores retry.
The old ID-only score file is ignored. All stills, including screenshots, use the same analysis
size regardless of batch size.

Use the arrow keys to move, **K** / **H** / **D** / **S** to mark, **Space** to compare,
and **⌘Z** to undo. In single view, the same mark keys advance to the next unreviewed
item in the grid order at opening. Arrows also browse marked items. In Sjel, **T** queues
the item for Review Later and wraps to the first unreviewed item if needed.

Use **Next older batch…** when ready to move on. This standalone
build keeps no decisions on disk and never changes Photos. For resumable batches, the
persistent **Review Later** queue, and album handoff, use [Sjel for Mac](../mac/Sjel/README.md).

## Latest-items dry run

Generate a private HTML contact sheet of the latest visible photos and videos by capture date.
It uses the same comparison groups and keeper hints as the app. Screenshots and possible
reference images are flagged for usefulness; videos and Live Photos need playback in Photos.
Missing local previews are reported, not downloaded. The report never writes to Photos,
sets marks, or replaces a saved session.

```sh
cd ~/Developer/sjel/photo-review
app="$(bash build.sh)" &&
log="$(mktemp)" &&
open -gjnW --stdout "$log" "$app" --args --dry-run --request-access &&
head -n 2 "$log"
```

If this is the first run, respond to the macOS Photos permission dialog. Open the printed
`review.html` path locally. It contains previews under
`~/Library/Application Support/Sjel/PhotoReview/DryRuns/`; don't sync, commit, or share it.
With `--request-access` omitted, the dry run won't prompt and requires existing permission.
To improve the next batch, note which numbered suggestions you'd overrule and why; the
report doesn't import or apply those decisions.

## Loose folders

[Sjel for Mac → Review a folder](../mac/Sjel/README.md#review-a-folder) uses the package's
local folder scanner. It reuses the still-photo Vision signals without PhotoKit.
Folder pairs use the library comparison view with local files only. **K** still toggles
the pair’s review mark. Open Original, Rotate Preview and the sampled video frames sit
below the comparison. Two videos share Play, Pause and a timeline up to the shorter
clip’s end. **Sound** selects the audible side. Single videos retain native controls.

Folder pairs and the recursive index use the same visual checks:

- Stills require a Vision print distance of at most 0.32, at most four differing dHash bits
  and an aspect ratio difference of at most 0.08. Equal preview pixels also require equal dimensions.
- Videos must agree at 0, 20, 40, 60 and 80% of their duration. Each frame must pass the same
  Vision limit, an eight-bit dHash limit and a mean brightness difference of at most eight levels.
  Aspect ratios must agree within 0.04. Duration tolerance is the greater of 0.3 s and 4% of
  the longer clip. Audio is reported separately and never establishes similarity.

Folder scans can also verify identical bytes. Photos uses the current rendered version, not
original file bytes. Visual groups compare against the first member, not the previous shot.
Folder matching does not depend on capture time.
Video analysis may require downloading a clip when iCloud fetching is enabled.

The persistent recursive index saves atomic checkpoints during a scan and flushes completed
entries on cancellation. Scan the same root again to reuse unchanged files. Older index versions
rebuild. A newer or unreadable index stops the scan instead of being overwritten.

The standalone pilot continues to review the Photos library.

## Drive-to-library matching

`DriveLibraryMatcher` returns candidate asset IDs and the rule that matched each one.
Pass an authorized scope of `PHAsset` values. The matcher never requests permission, changes
Photos, downloads originals or deletes files. It reports **uploaded: unknown** even for a
unique match. A match is not proof of upload or permission to delete a drive copy.

```swift
let matches = try await DriveLibraryMatcher.match(index.sortedEntries, assets: assets)
```

- Stills match by original filename and byte count, or by capture second and pixel dimensions.
  Only dates without an EXIF offset allow a clock correction: up to two hours either way
  in whole-hour steps, with one second of tolerance. File modification time never qualifies.
- Videos match by Live Photo content ID, or against another video within two seconds of
  capture and one second of duration. A still taken at the same time is not enough.

Unknown resource sizes and unavailable local Live Photo originals can leave candidates
unmatched. An empty list means no match in the supplied metadata, not absence from iCloud.
For an offline comparison, use `DriveLibraryMatcher(library:)` with plain `LibraryMedia`
values and call `match(_:)` for each indexed entry.

## Tests

This macOS package uses [SjelKit](../sjel-kit/README.md) for cards, controls and text contrast.
The `PhotoReviewKit` library holds the review code that
Sjel for Mac links, and the `PhotoReview` executable is this pilot. `bash build.sh --test`
runs `swift test`. The tests use synthetic items and temporary stores to cover grouping,
triage, pagination, dry-run rendering, and Review Later across batch replacement and reopening.
Comparison tests cover keys, preview reuse and cancellation, zoom, EXIF differences and
paired playback with generated clips. Check focus, motion, sound and sharpness in the app.
Batch-finish tests verify what survives and inject a save failure before rollover. Motion tests
generate a video and a Live Photo pair, check decoded video frames and pause, and exercise the
native PhotosUI motion hint. No Photos library access, app launch, or UI automation is required. In debug builds,
`swift test` stops if code reaches the real `Application Support/Sjel/PhotoReview` folder.
