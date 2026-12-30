# Room capture

Copies room and item captures from the iPhone to this Mac and trains a Gaussian splat of a room.
The splat lands in the coordinates of the saved RoomPlan model, so it lines up with the scanned walls.
The background is in Room and item 3D capture (private notes).

## Setup

Needs Apple silicon, [`uv`](../shell/Brewfile) and Xcode for `devicectl`.

`uv run --locked room_capture.py setup` installs Brush. msplat comes with the lockfile. The command checks
the SHA-256 of the pinned release, copies the program to `~/.local/share/brush/` and links `~/.local/bin/brush_app`. Add `--archive <file>` to use
a downloaded archive.

## Commands

Run them in `room-capture/` as `uv run --locked room_capture.py …`.

| Command | What it does |
|---|---|
| `list` | Shows each capture as `incomplete`, `ready` or `trained` |
| `pull [--device <name>]` | Copies new complete captures. Without `--device`, it asks each paired iPhone. Unlock the iPhone first. |
| `photos <flat> <stamp> <photo>…` | Makes a capture from ordinary photos of a flat that has a RoomPlan scan |
| `check <flat> <stamp>` | Counts frames and seed points, and compares cameras and points with the scanned walls |
| `combine <flat> [--save YYYY-MM-DD_HHMM]` | Check all scans of one flat. Save a separate combined capture and plan only with `--save`. |
| `refresh [<flat>] [--pull]` | Optionally pull new captures, combine them and update an existing splat. Skip unchanged inputs. |
| `train <flat> <stamp>` | Saves the old pair, writes `splat.ply`, then `splat.json` |
| `refine <flat> <stamp>` | Compare a short Brush pass with the active view. Save a better version without activating it. |
| `versions <flat> <stamp>` | Lists the active and saved views with their IDs, trainer, steps, splat count and PSNR |
| `restore <flat> <stamp> <id>` | Checks the saved pair, saves the current pair and makes the chosen view active |

`train` accepts `--trainer msplat|brush`, `--iterations <n>` and `--preview` (small images, few iterations).
Training and restore share one lock. Earlier views stay under `Splats/<id>/` beside the active files.
The ID covers the points and the measurements. Identical runs share one entry. Each distinct training takes space
until you remove its folder. Keep a separate backup because the history is on the same disk.
Only the active view goes to the web with `web/send-scans --write`.

Only one training runs at a time. Ctrl-C or SIGTERM stops it, removes the temporary files and keeps the previous splat.
Both `check` and `train` return `warnings`. A warning about the alignment is a hint and never stops training.

With `--json`, each line of stdout is one JSON object. `"event"` is `progress`, `result` or `error`, and the
last line is the result or the error. Exit codes:

| Code | Meaning |
|---|---|
| 0 | Done |
| 1 | Failed, or `pull` could not copy at least one capture |
| 2 | Wrong arguments |
| 3 | Another training or pull is running |
| 4 | No iPhone answered, for example because it is locked |

## Add a walk to an existing splat

1. On the iPhone, scan the same level with **Photos** on. Include the floor, corners and enough shared walls to identify the plan.
2. Unlock the phone. Wait for the new plan to appear in the vault.
3. In Mac Rooms, select the flat and click **Refresh Apartment**. This also syncs the combined plan and compressed splat.
4. Choose **Show Scan** to compare the new scan in **Both**.

For a local update from `room-capture/`, run `uv run --locked room_capture.py refresh --pull "<flat>"`.
Naming a flat limits the pull to its room captures. Omitting it pulls all captures and requires a single flat.
To sync only the result, run `../shell/build-slot ../web/send-scans --flat "<flat>" --stamp <stamp> --write`.

Run `combine <flat>` first for a report without training. It fits each plan to the latest LiDAR capture.
The floor sets the height. The walls set the position and heading. A weak or ambiguous match stops the merge.
A short walk with no shared outline needs a longer scan. This command cannot infer unseen rooms.

The latest reference supplies the walls and furniture. The JSON plan can recover earlier section labels and missing sinks or stoves
near matching supports. The USDZ preview remains the original reference model. `merge.json` records sources, transformations and residuals.
The merger skips empty plans and duplicated photos. It checks photo reconstruction scale against depth using a single SciPy spatial query worker.
It reserves half the points to compare the fits. New photo reconstructions keep the COLMAP observations in `tracks.json`.
A weakly connected group of cameras can move separately when that improves the fit to depth.
Its cameras and their points move together. The merge leaves out points shared across the cut.
Older captures without tracks keep a single transform.
A small wall error alone cannot establish photo alignment.

`refresh` waits for the build slot and starts from a copy of the previous view.
It adds points in uncovered cells and runs Brush for `REFRESH_STEPS` with at most `REFRESH_LIMIT` splats.
At the limit the copy drops the faintest old points to admit new ones.
If interrupted, repeat the command. It reuses the saved alignment. A completed refresh needs no second run.
The refresh score can include views seen during earlier training. Compare it only on the same input set.
Keep the older scan for comparison. The new one lives beside it.

## Guided walks

Run `uv run --locked guide.py "<flat>" <combined-stamp>` here for a trained apartment with a saved reference AR map.
The [iPhone guide](../ios/Sjel/README.md#photo--scan) reads `walk-guide.json` beside the combined plan.
It suggests camera positions from previous walks and unseen combinations of direction and height.
These estimates use camera fields of view and walls. They cannot detect moved furniture or guarantee a clear path.

Install the Mac worker from the repository root with `shell/schedules/install.sh local.sjel.room-refresh`.
Check it with `launchctl print gui/$(id -u)/local.sjel.room-refresh`.
Remove it with `shell/schedules/install.sh --uninstall local.sjel.room-refresh`.
The worker checks for new `walk-request.json` files every three minutes. Only saving a guided walk with photos creates one.
The Mac needs the synced plan and access to the paired iPhone. The phone keeps its photos until you remove them.

The worker takes the shared build slot and pulls the requested walk.
It checks the saved map, floor height and matching walls along two axes. A partial walk keeps the full reference plan.
The Mac saves a separate combined capture and starts from the previous splat.
It updates the guide and sends only the selected result through [send-scans](../web/send-scans).
If sync fails, the worker retries that upload without training again.
It retries training twice after a failure, reusing any completed alignment.
Check `walk-status.json` beside the new scan for progress.
For `review`, check `~/Library/Logs/sjel-room-refresh.log` and the scan in Mac Rooms.
A new guided walk can proceed without a rejected walk. Ordinary scans still use **Refresh Apartment**.

## Try a refinement without changing the active view

Run `uv run --locked room_capture.py refine "<flat>" <stamp> --json` in `room-capture/`.
The command takes the build slot and the training lock.
It needs Brush, the original photos and an active view with at most 250,000 splats.
It never sends a view to the web.

One worker prepares the images once. The cameras move into room coordinates. Brush starts each pass from the same copy of the active view.
It measures two one-step baselines with negligible learning rates. Then it runs 320 steps with low learning rates.
The command disables growth and position noise. It rejects a change in the splat count.

All three passes reserve every eighth photo, starting with the first. The command checks the comparison filenames.
`baseline_psnr` and `refine_psnr` give the mean scores on those photos in dB. Earlier training may have used some of the same photos.
Use these scores to compare the passes on this capture. A higher score does not guarantee a sharper view from another angle.

The command saves a version only when `gain_db` over the better baseline exceeds both 0.01 dB and the difference between the baselines.
Then `saved_version` gives its ID. Otherwise it is null. The active files stay in place.
To activate that version later, use `restore <flat> <stamp> <id>`. Use `source_version` to restore the previous view.

## Data

Captures live in `~/Library/Application Support/Sjel/Captures`. `SJEL_CAPTURES` selects another folder.
[`CaptureFiles.swift`](../rooms/Sources/RoomsKit/CaptureFiles.swift) defines the files.

- **Private:** images and trained splats stay on this Mac. `web/send-scans --write` copies a compressed splat to the
  [web app](../web/README.md#rooms) on the homelab, never an image. Only `setup` uses the internet, to download Brush.
  The folder is outside iCloud, the vault and Git. The vault backup does not cover it.
- **Pull** never deletes on the iPhone and never replaces a capture on the Mac. It copies to a hidden
  folder, checks the manifest and the image count, then renames the folder.
- **Space:** `pull`, `train` and `restore` stop when less than 5 GB would stay free.

## Photos without a recorded walk

`photos` is for pictures from the Camera app. The result is a normal capture: `check`, `train` and the Mac app read it.
It needs `brew install colmap exiftool imagemagick`. The first run downloads the ALIKED and LightGlue models of COLMAP.

1. COLMAP finds the camera of each photo. Photos of one lens share one lens model.
2. `registration.py` finds the size, heading and place in the scan. The points must lie on the walls and the floor,
   and the cameras must stand inside the floor plan at the height of a handheld phone (`EYE_HEIGHT_M`).
   Scanned furniture helps to choose the position. Then it fits all seven values to the wall and floor planes.
3. The images lose their lens distortion, and the cameras and points are saved in room coordinates.

The result names the photos without a place, and warns when the position in the scan is uncertain.
The fit moves the whole model as one piece. When COLMAP bends the walk, for example at a dark door, some walls stay
off by 10 to 20 cm. `second_best_position` near 1 means that another position fits as well.
The seed points come from the photos, so `has_depth` is false. Plain walls get few points.
A recorded walk in the iPhone app has LiDAR depth and metric cameras, and stays the better source.

For a good result: take a step between photos instead of turning on the spot, keep one lens, overlap each photo with
the last one by about two thirds, and keep the lights and doors as they are.
Working files stay in `~/Library/Caches/Sjel/room-photos`. A second run with the same photos reuses
the solved cameras. The command never replaces a capture.

## How training works

1. The images become sRGB PNG files. Long walks get smaller images, because msplat keeps all of them in memory.
2. Every 8th view stays out of training. `held_out_psnr` compares those views with the trainer's own
   renders, with the same formula for both trainers.
3. The splat moves from capture to room coordinates with `room_from_capture`: positions, rotations and
   view-dependent colour (spherical harmonics).

msplat centres and rescales the scene, and `keep_crs` undoes that in its export. Brush keeps the
coordinates. msplat trains here on a black background: its magenta default tints the splats in other viewers.

## Choice of trainer

The default is msplat for a capture with LiDAR points and Brush for one without, such as a capture from `photos`. On the synthetic room it was about twice as fast as Brush, scored higher on
held-out views and let less light through the walls. Brush drew surfaces slightly closer to their true
depth and used a quarter of the memory. Without seed points, msplat put many surfaces in the wrong
place, and Brush did much better. Synthetic images have perfect poses, no blur and no noise, so
they do not predict the quality of a real room. Compare both trainers again on the first recorded walk.

On the first real capture from photos (2026-12-28, 88 photos), Brush was better on held-out views: 21.5 dB against 19.4 dB
with 7,000 steps each. msplat fell to 18.1 dB with 20,000 steps, so more steps do not replace missing photos.

To measure again (about 6 minutes, uses the GPU):

```sh
uv run --locked python synthetic.py make /tmp/synthetic-room
uv run --locked python synthetic.py bench /tmp/synthetic-room --iterations 7000
```

`redraw_psnr` checks the finished `splat.ply`: Brush draws it from the held-out cameras in room
coordinates. It must be within 0.1 dB of `held_out_psnr`.

## Limits

- macOS manages temperature. Sjel runs one heavy job at a time across [builds and tests](../shell/README.md#build-load) and reconstruction.
  `photos`, `combine`, `train`, `refresh` and `refine` take the shared slot automatically.
  All `synthetic.py` commands do too. You can still list and check captures while a job runs.
- Lens distortion is refused. ARKit images have none.
- Without `points.ply`, training starts from random points and the splat is worse.
- **Memory:** msplat needs up to about 12 GB (estimate). Do not train beside Xcode builds, simulators or another
  GPU job. Before training, the tool compares the estimate with the free memory. If msplat does not fit, it uses Brush
  and says so. If neither fits, it stops. During training it also stops when less than `MIN_FREE_PERCENT` of the memory is free.
- One million splats make a `splat.ply` of about 250 MB. msplat has no upper limit for the count.
- Items are only copied. The rebuild at higher detail is not part of this tool.
- macOS lists Brush as rejected (`spctl -a`), because it has no Apple developer signature. It runs
  because a file that this tool installs has no quarantine flag.

Tests: `uv run --locked python -m unittest discover -s .` They need no GPU and no iPhone.

## Licences

[msplat](https://github.com/rayanht/msplat) and [Brush](https://github.com/ArthurBrussee/brush) are Apache-2.0.
The tool uses their released builds and contains no code from them.
