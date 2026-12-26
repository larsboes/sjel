#!/bin/bash
# Install or uninstall Sjel's opt-in macOS launchd schedules.
# Usage:
#   shell/schedules/install.sh                          # install & load all schedules
#   shell/schedules/install.sh local.sjel.feed-triage   # install & load only the named ones
#   shell/schedules/install.sh --uninstall [label ...]  # unload & remove all, or the named ones
set -euo pipefail

here="$(cd "$(dirname "$0")" && pwd)"
repo="$(cd "$here/../.." && pwd)"
agents="$HOME/Library/LaunchAgents"
uid="$(id -u)"
vault="${SJEL_VAULT:-$HOME/Library/Mobile Documents/iCloud~md~obsidian/Documents/Vault}"
mkdir -p "$agents" "$HOME/Library/Logs"

plists=(
  local.sjel.rail-commute.plist
  local.sjel.security-scan.plist
  local.sjel.feed-triage.plist
  local.sjel.night-queue.plist
  local.sjel.night-check.plist
  local.sjel.private-values.plist
)

uninstall=false
if [[ "${1:-}" == "--uninstall" ]]; then
  uninstall=true
  shift
fi
if (($# > 0)); then
  for label in "$@"; do
    [[ -f "$here/$label.plist" ]] || { printf 'Unknown schedule: %s\n' "$label" >&2; exit 1; }
  done
  plists=("${@/%/.plist}")
fi

if $uninstall; then
  for name in "${plists[@]}"; do
    dst="$agents/$name"
    label="${name%.plist}"
    launchctl bootout "gui/$uid/$label" 2>/dev/null || true
    rm -f "$dst"
    printf 'Removed %s\n' "$label"
  done
  exit 0
fi

for name in "${plists[@]}"; do
  src="$here/$name"
  dst="$agents/$name"
  label="${name%.plist}"
  sed -e "s|{{REPO}}|$repo|g" -e "s|{{HOME}}|$HOME|g" -e "s|{{VAULT}}|$vault|g" "$src" > "$dst"
  launchctl bootout "gui/$uid/$label" 2>/dev/null || true
  # A running job needs a moment to exit. Before that, bootstrap fails and the job stays unloaded.
  for _ in {1..50}; do
    launchctl print "gui/$uid/$label" >/dev/null 2>&1 || break
    sleep 0.2
  done
  launchctl bootstrap "gui/$uid" "$dst"
  # The security scan reports each new or changed LaunchAgent, except content that is recorded here.
  uv run "$repo/security/remediate.py" launchagent-confirm --path "$dst" --apply > /dev/null \
    || printf 'Not confirmed for the security scan: %s\n' "$label" >&2
  printf 'Loaded %s -> %s\n' "$label" "$dst"
done
