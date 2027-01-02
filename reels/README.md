# Reels

Reels I share from Instagram on the iPhone land in the vault as notes that hold only my text and
the link. `normalize.py` adds the front matter the Reels Base reads: `type: reel`, `summary` (my
first line), `topic`, `source` (the link without tracking parameters), `captured`, `status: inbox`.
Longer notes also get a short `reel_note` excerpt for the Saved note column; the body is preserved.
New captures appear under **Unsorted** until you assign a topic. Vault side:
`Inbox/Reels/Reels.md`.

With `--reading`, it then sends new captures to [Reading](../web/README.md#reading) in the web app, where they stand in the group **Reels**.
The note stays the original. Without the app, the next run sends them.
Add `--reading` to `--write-launch-agent` too, so that the agent does this for each new capture.

The launch agent `local.sjel.reels` runs it whenever `Inbox/Reels/` changes
(launchd `WatchPaths`, through `/bin/sh`, which has Full Disk Access). Log:
`~/Library/Logs/sjel-reels.log`.

From `reels/`:

```sh
/usr/bin/python3 -I normalize.py --dry-run
plist=$(/usr/bin/python3 -I normalize.py --write-launch-agent) &&
  plutil -lint "$plist" &&
  launchctl bootstrap "gui/$(id -u)" "$plist"
```

Set `SJEL_VAULT` or pass `--vault` to choose a different vault. The generated plist
watches that vault's Reels inbox and passes the same absolute vault path to the normalizer.
Generating the plist does not load it. For an already loaded agent, run
`launchctl bootout "gui/$(id -u)/local.sjel.reels"` before bootstrapping the new file.

Runs on the system Python (3.9), standard library only. Test with
`/usr/bin/python3 -m unittest discover -s .`.

## Download a reel

`download` saves public reels as MP4 files with audio to `~/Movies/Reels`, or to
`$SJEL_REELS_DIR`. It runs logged out, with no cookies, so Instagram cannot link a download to
an account. A reel that needs a login fails with one line on stderr and exit code 1.
`.downloaded.txt` in the folder lists the reels already saved, so a second run skips them
and prints the path of the saved file. `watch-video` from agent-config uses this command for Instagram links
(`~/Developer/sjel-private/agents/overlay/watch-video.json`).
Files are named `instagram-<id>.mp4`, the same name **Media → Video** in
[Sjel for Mac](../mac/Sjel/README.md#media) gives a reel, so neither path saves a second copy.

```sh
reels/download "https://www.instagram.com/reel/<id>/" [more URLs]
```

The highest resolution wins and H.264 breaks a tie. Instagram often serves 1080p only as VP9,
which VLC and IINA play but QuickTime may not. Logged-out access still breaks Instagram's terms
of use, and Instagram may block an IP address that downloads in bulk. Keep it to single reels.
Each download first checks that the VPN connection named in `DOWNLOAD_VPN` in `download` is
connected, and the run stops if it isn't. The VPN changes only the IP address. Instagram may ask
VPN addresses for a login more often; if a reel fails that way, switch the VPN server.
The folder is not in iCloud Photos on purpose: the `ui-ux-design` skill extracts frames from it
(decision 2026-12-13, Decisions (private notes)).

Not adopted yet, logged out only if ever used: [Instaloader](https://instaloader.github.io/)
for whole profiles and stories, [gallery-dl](https://github.com/mikf/gallery-dl) for bulk
images and video, and [cobalt](https://github.com/imputnet/cobalt), a self-hostable downloader.
