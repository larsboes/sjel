#!/bin/bash
# Entry point for `bash build.sh` and the installed app's updater. The logic is in build.py.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
here="$(cd -P -- "$(dirname "$0")" && pwd)"
slot=("$here/../../shell/build-slot")
# The app waits for this step before it quits. It compiles nothing.
[[ "${1:-}" == --relaunch-built ]] && slot=()
exec ${slot[@]+"${slot[@]}"} uv run --quiet --no-python-downloads --script "$here/build.py" "$@"
