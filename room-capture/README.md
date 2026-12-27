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
| `check <flat> <stamp>` | Counts frames and seed points, and compares cameras and points with the scanned walls |
| `train <flat> <stamp>` | Writes `splat.ply`, then `splat.json` |

`train` accepts `--trainer msplat|brush`, `--iterations <n>` and `--preview` (small images, few iterations).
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

## Data

Captures live in `~/Library/Application Support/Sjel/Captures`. `SJEL_CAPTURES` selects another folder.
[`CaptureFiles.swift`](../rooms/Sources/RoomsKit/CaptureFiles.swift) defines the files.

- **Private:** images and splats stay on this Mac. Only `setup` uses the internet, to download Brush.
  The folder is outside iCloud, the vault and Git. The vault backup does not cover it.
- **Pull** never deletes on the iPhone and never replaces a capture on the Mac. It copies to a hidden
  folder, checks the manifest and the image count, then renames the folder.
- **Space:** `pull` and `train` stop when less than 5 GB would stay free.

## How training works

1. The images become sRGB PNG files. Long walks get smaller images, because msplat keeps all of them in memory.
2. Every 8th view stays out of training. `held_out_psnr` compares those views with the trainer's own
   renders, with the same formula for both trainers.
3. The splat moves from capture to room coordinates with `room_from_capture`: positions, rotations and
   view-dependent colour (spherical harmonics).

msplat centres and rescales the scene, and `keep_crs` undoes that in its export. Brush keeps the
coordinates. msplat trains here on a black background: its magenta default tints the splats in other viewers.

## Choice of trainer

The default is msplat for a capture with `points.ply` and Brush for one without. On the synthetic room it was about twice as fast as Brush, scored higher on
held-out views and let less light through the walls. Brush drew surfaces slightly closer to their true
depth and used a quarter of the memory. Without seed points, msplat put many surfaces in the wrong
place, and Brush did much better. Synthetic images have perfect poses, no blur and no noise, so
they do not predict the quality of a real room. Compare both trainers again on the first real capture.

To measure again (about 6 minutes, uses the GPU):

```sh
uv run --locked python synthetic.py make /tmp/synthetic-room
uv run --locked python synthetic.py bench /tmp/synthetic-room --iterations 7000
```

`redraw_psnr` checks the finished `splat.ply`: Brush draws it from the held-out cameras in room
coordinates. It must be within 0.1 dB of `held_out_psnr`.

## Limits

- Not tested with a real capture yet. Listing files on a real iPhone works, but it had no capture to copy.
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
