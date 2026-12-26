#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [[ "${1:-}" == --test ]]; then
    swift test
    exit
fi
swift build -c release --product PhotoReview
bundle="$PWD/.build/Photo Review.app"
mkdir -p "$bundle/Contents/MacOS"
cp Info.plist "$bundle/Contents/Info.plist"
cp "$(swift build -c release --show-bin-path)/PhotoReview" "$bundle/Contents/MacOS/PhotoReview"
codesign --force --sign - "$bundle"
printf '%s\n' "$bundle"
