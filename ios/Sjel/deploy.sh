#!/bin/bash
# Entry point for `bash deploy.sh` and Sjel for Mac's deploy button. The logic is in deploy.py.
# The UI flows take the build slot inside deploy.py, for the build and for each group of flows.
export PATH="$PATH:/opt/homebrew/bin:/usr/local/bin"
here="$(cd -P -- "$(dirname "$0")" && pwd)"
start=("$here/../../shell/build-slot")
if [[ "${1:-}" == --ui-test ]]; then
    start=()
    [[ "${SJEL_FAST:-}" == 1 ]] || start=(taskpolicy -c utility)
fi
exec ${start[@]+"${start[@]}"} uv run --quiet --no-python-downloads --script "$here/deploy.py" "$@"
