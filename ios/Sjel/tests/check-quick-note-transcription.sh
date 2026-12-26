#!/bin/bash
# On-device SpeechAnalyzer smoke test on a Mac with the English speech model installed.
set -euo pipefail
cd -P -- "$(dirname "$0")/.."
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
say -v Samantha -o "$work/note.caf" --data-format=LEI16@16000 --channels=1 \
    'The blue hedgehog likes apples. The red squirrel likes pears.'
cat > "$work/Check.swift" <<'SWIFT'
import Foundation

@main struct Check {
    static func main() async throws {
        let transcriber = try await QuickNoteTranscription.prepare(QuickNoteTranscription.Language.english.locale)
        let url = URL(fileURLWithPath: CommandLine.arguments[1])
        let text = try await QuickNoteTranscription.transcribe(url, using: transcriber)
        let normalized = text.lowercased()
        guard normalized.contains("blue hedgehog"), normalized.contains("red squirrel") else {
            print("Unexpected transcript: \(text)")
            exit(1)
        }
        print("On-device SpeechAnalyzer transcribed both synthetic phrases: \(text)")
    }
}
SWIFT
xcrun swiftc -swift-version 6 Sources/Capture/QuickNoteTranscription.swift "$work/Check.swift" -o "$work/check"
"$work/check" "$work/note.caf"
