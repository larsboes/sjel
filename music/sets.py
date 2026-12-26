"""Put an imported DJ set in its own playlist inside the DJ Sets folder of Music."""

import json
import subprocess
import time

from reconcile import SET_FOLDER, is_set_folder

# Music adds watch-folder files asynchronously; a two-hour set can take a few minutes.
IMPORT_TIMEOUT_SECONDS = 600
POLL_SECONDS = 5

# Music fails a `whose` query on albumArtist with error -1700, so filter that in JavaScript.
SET_TRACKS = """
function run(argv) {
  const [album, albumArtist] = argv;
  const M = Application("Music");
  const found = M.libraryPlaylists[0].tracks.whose({album: album});
  if (found().length === 0) return "[]";
  const ids = found.persistentID(), numbers = found.trackNumber(), titles = found.name(), artists = found.albumArtist();
  return JSON.stringify(ids.map((id, i) => ({persistent_id: id, number: numbers[i], title: titles[i]}))
                           .filter((_track, i) => artists[i] === albumArtist));
}
"""

# JXA cannot read folder playlists in Music (descriptor type mismatch), so this part is AppleScript.
# Music ignores `at` when it makes a playlist: make it at the top level, then move it into the folder.
# The script makes a missing style folder inside DJ Sets. It returns "playlist ID|track count|in order".
PLACE_SET = """
on run argv
 set setName to item 1 of argv
 set styleName to item 2 of argv
 set ids to {}
 if (count of argv) > 2 then set ids to items 3 thru -1 of argv
 tell application "Music"
  set top to missing value
  repeat with f in (every folder playlist whose name is "DJ Sets")
   set isTop to false
   try
    get name of parent of f
   on error
    set isTop to true
   end try
   if isTop then set top to contents of f
  end repeat
  if top is missing value then error "Music has no top-level DJ Sets folder"
  set target to top
  if styleName is not "" then
   set target to missing value
   repeat with f in (every folder playlist whose name is styleName)
    try
     if persistent ID of parent of f is persistent ID of top then set target to contents of f
    end try
   end repeat
   if target is missing value then
    set target to make new folder playlist with properties {name:styleName}
    move target to top
   end if
  end if
  set taken to false
  repeat with p in (every user playlist whose name is setName)
   try
    if persistent ID of parent of p is persistent ID of target then set taken to true
   end try
  end repeat
  if taken then error "A playlist with this name is already in the folder: " & setName
  set made to make new user playlist with properties {name:setName}
  move made to target
  set placed to false
  try
   set placed to (persistent ID of parent of made is persistent ID of target)
  end try
  if not placed then
   delete made
   error "Music did not move the playlist into the folder"
  end if
  repeat with trackID in ids
   duplicate (first track of library playlist 1 whose persistent ID is (contents of trackID)) to made
  end repeat
  set order to persistent ID of every track of made
  set inOrder to ((count of order) is (count of ids))
  if inOrder then
   repeat with i from 1 to count of ids
    if item i of order is not item i of ids then set inOrder to false
   end repeat
  end if
  return (persistent ID of made) & "|" & (count of order) & "|" & inOrder
 end tell
end run
"""


# Names of the style folders directly inside the top-level DJ Sets folder.
SET_STYLES = """
tell application "Music"
 set styles to {}
 repeat with f in (every folder playlist)
  try
   set holder to parent of f
   if name of holder is "DJ Sets" then
    set isTop to false
    try
     get name of parent of holder
    on error
     set isTop to true
    end try
    if isTop then set end of styles to name of f
   end if
  end try
 end repeat
 set AppleScript's text item delimiters to linefeed
 return styles as text
end tell
"""


def set_styles():
    done = subprocess.run(
        ["osascript", "-"], input=SET_STYLES, capture_output=True, text=True, timeout=60
    )
    if done.returncode:
        raise ValueError(f"Music request failed: {done.stderr.strip()[-300:]}")
    return sorted(line for line in done.stdout.splitlines() if line.strip())


def run_jxa(script, *args, timeout=120):
    done = subprocess.run(
        ["osascript", "-l", "JavaScript", "-e", script, *args],
        capture_output=True,
        text=True,
        timeout=timeout,
    )
    if done.returncode:
        raise ValueError(f"Music request failed: {done.stderr.strip()[-300:]}")
    return json.loads(done.stdout)


def set_folder(style):
    """Return the Music folder path for a set style: "Techno" -> "DJ Sets/Techno"."""
    folder = (
        f"{SET_FOLDER}/{style.strip('/ ')}"
        if style and style.strip("/ ")
        else SET_FOLDER
    )
    if not is_set_folder(folder) or folder.count("/") > 1:
        raise ValueError(f"not a folder inside {SET_FOLDER}: {folder}")
    return folder


def set_tracks(album, album_artist):
    return run_jxa(SET_TRACKS, album, album_artist)


def wait_for_set(album, album_artist, count, timeout=IMPORT_TIMEOUT_SECONDS):
    """Wait until Music shows all `count` tracks of the album, then return them in track order."""
    deadline = time.monotonic() + timeout
    found = []
    while time.monotonic() < deadline:
        time.sleep(POLL_SECONDS)
        found = set_tracks(album, album_artist)
        if len(found) > count:
            raise ValueError(
                f"Music shows {len(found)} tracks for {album}, expected {count}"
            )
        if len(found) == count:
            return sorted(found, key=lambda track: track["number"])
    raise ValueError(
        f"Music showed {len(found)} of {count} tracks after {timeout // 60} minutes; "
        "check Recently Added before retrying"
    )


def place_set(name, folder, tracks):
    style = folder.removeprefix(SET_FOLDER).strip("/")
    ids = [track["persistent_id"] for track in tracks]
    done = subprocess.run(
        ["osascript", "-", name, style, *ids],
        input=PLACE_SET,
        capture_output=True,
        text=True,
        timeout=120,
    )
    if done.returncode:
        raise ValueError(f"Music request failed: {done.stderr.strip()[-300:]}")
    playlist_id, count, in_order = done.stdout.strip().split("|")
    if in_order != "true" or int(count) != len(ids):
        raise ValueError(
            f"the playlist {name} does not hold the {len(ids)} set tracks in order"
        )
    return {
        "playlist": name,
        "playlist_id": playlist_id,
        "folder": folder,
        "tracks": len(ids),
    }
