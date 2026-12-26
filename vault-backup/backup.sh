#!/bin/sh
# Keep the existing launchd entry point and its file-descriptor limit.
set -eu
ulimit -n 10240
python3 "$(dirname "$0")/snapshots.py" "$@"
