import Foundation
import VaultIntakeKit

let usage = "Usage: vault-read [--json | --snapshot] [--page N] [--vision | --xberg eng|deu] PDF"
var args = CommandLine.arguments.dropFirst()
if args.first == "--help" { print(usage); exit(0) }
func invalid() -> Never {
    FileHandle.standardError.write(Data((usage + "\n").utf8))
    exit(2)
}
let json = args.first == "--json"
let snapshot = args.first == "--snapshot"
if json || snapshot { args = args.dropFirst() }
var page: Int?
if args.first == "--page" {
    args = args.dropFirst()
    guard let raw = args.popFirst(), let number = Int(raw), number > 0 else { invalid() }
    page = number
}
let engine: PDFReading.Engine
switch args.first {
case "--vision":
    engine = .vision
    args = args.dropFirst()
case "--xberg":
    guard page == nil else { invalid() }
    args = args.dropFirst()
    switch args.popFirst() {
    case "eng": engine = .xbergEnglish
    case "deu": engine = .xbergGerman
    default: invalid()
    }
default:
    engine = .automatic
}
guard args.count == 1, let path = args.first, !path.hasPrefix("-") else { invalid() }

struct Output: Encodable {
    let markdown: String
    let document: PDFReading
}

do {
    let input = URL(fileURLWithPath: path, isDirectory: false)
    if snapshot {
        guard case .automatic = engine else { invalid() }
        let data = try JSONEncoder().encode(PDFReading.snapshot(input, page: page))
        try FileHandle.standardOutput.write(contentsOf: data)
        exit(0)
    }
    let result = try await PDFReading.read(input, engine: engine, page: page)
    if json {
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys, .withoutEscapingSlashes]
        let payload = try encoder.encode(Output(markdown: result.markdown, document: result))
        try FileHandle.standardOutput.write(contentsOf: payload)
    } else {
        try FileHandle.standardOutput.write(contentsOf: Data(result.markdown.utf8))
    }
} catch {
    let message = (error as? LocalizedError)?.errorDescription ?? "Cannot create a reading copy."
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
