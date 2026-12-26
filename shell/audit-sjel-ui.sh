#!/bin/bash
set -euo pipefail

# Capture background-first screenshots of Sjel's core screens via interceptor-macos
# without moving window focus. Useful as a pre-deploy visual smoke check.
#
# Usage:
#   bash shell/audit-sjel-ui.sh [output_dir]

out_dir="${1:-/tmp/sjel-ui-audit-$(date +%Y%m%d-%H%M%S)}"
mkdir -p "$out_dir"

if ! command -v interceptor >/dev/null 2>&1; then
  echo "error: interceptor CLI not found on PATH." >&2
  exit 1
fi

capture_screen() {
  local label="$1"
  local menu_item="$2"
  local tree_json ref saved
  tree_json="$(interceptor macos open "Sjel" 2>/dev/null)"
  ref="$(printf '%s\n' "$tree_json" | /usr/bin/python3 -c '
import json, re, sys
data = json.load(sys.stdin)
target = sys.argv[1]
for line in data.get("tree", "").splitlines():
    m = re.search(r"\[(e\d+)\]\s+menuitem\s+\"" + re.escape(target) + r"\"", line)
    if m:
        print(m.group(1))
        sys.exit(0)
' "$menu_item" || true)"
  if [[ -n "$ref" ]]; then
    interceptor macos act "$ref" >/dev/null 2>&1 || true
    sleep 0.6
  fi
  saved="$(interceptor macos screenshot --app "Sjel" --save --target-max-long-edge 1568 | /usr/bin/python3 -c '
import json, sys
for line in sys.stdin:
    line = line.strip()
    if line.startswith("{"):
        buf = line + "\n" + sys.stdin.read()
        print(json.loads(buf).get("filePath", ""))
        break
' || true)"
  if [[ -n "$saved" && -f "$saved" ]]; then
    mv "$saved" "$out_dir/${label}.jpg"
    echo "$out_dir/${label}.jpg"
  else
    echo "warn: could not capture $label" >&2
  fi
}

capture_screen "01-today" "Today"
capture_screen "02-photos" "Photos"
capture_screen "03-calendar" "Calendar"
capture_screen "04-apps-actions" "Apps & Security"

echo "Visual audit screenshots saved in $out_dir"
