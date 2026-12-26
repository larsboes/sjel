import Foundation
import Synchronization

struct MusicToolError: LocalizedError {
    let errorDescription: String?
}

/// Runs the repository's `music` CLI. The bundled copy has no helper modules, so commands that
/// import them (queue, set, set-styles) need the checkout.
enum MusicTool {
    private static let toolPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    /// Runs `music ARGUMENTS` and returns standard output. `onLine` receives each output line as it
    /// arrives. Cancelling the task stops the process.
    static func run(_ arguments: [String], onLine: (@Sendable (String) -> Void)? = nil) async throws -> Data {
        let files = FileManager.default
        // The tool needs Python 3.10 or later. macOS's /usr/bin/python3 is the last resort.
        guard let python = toolPaths.map({ URL(filePath: "\($0)/python3") })
            .first(where: { files.isExecutableFile(atPath: $0.path) }) else {
            throw MusicToolError(errorDescription: "Python 3 is not installed.")
        }
        let script = SjelPaths.repoRoot.appending(path: "music/music")
        guard files.fileExists(atPath: script.path) else {
            throw MusicToolError(errorDescription: "The music tool is not at \(script.path).")
        }
        let process = Process()
        process.executableURL = python
        process.arguments = [script.path] + arguments
        // A worker that the tool starts inherits this environment: it needs yt-dlp, FFmpeg and
        // Deno on PATH, and the real home folder for Music and the ledger.
        process.environment = ["PATH": toolPaths.joined(separator: ":"), "HOME": URL.homeDirectory.path,
                               "LANG": "en_US.UTF-8", "NO_COLOR": "1", "PYTHONUNBUFFERED": "1"]
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let collected = LineCollector(onLine: onLine)
        output.fileHandleForReading.readabilityHandler = { handle in collected.append(handle.availableData) }
        let running = ProcessBox(process)
        return try await withTaskCancellationHandler {
            try await Task.detached(priority: .userInitiated) {
                try process.run()
                let message = String(decoding: errors.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                process.waitUntilExit()
                output.fileHandleForReading.readabilityHandler = nil
                collected.append(output.fileHandleForReading.readDataToEndOfFile())
                try Task.checkCancellation()
                guard process.terminationStatus == 0 else {
                    let line = message.split(separator: "\n").last.map(String.init) ?? "music \(arguments.first ?? "") failed"
                    throw MusicToolError(errorDescription: line.replacingOccurrences(of: "music: ", with: ""))
                }
                return collected.data
            }.value
        } onCancel: {
            running.terminate()
        }
    }

    /// Decodes the last output line as JSON. Progress lines come before it.
    static func decodeLast<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let lines = data.split(separator: UInt8(ascii: "\n")).filter { !$0.allSatisfy { $0 == UInt8(ascii: " ") } }
        guard let last = lines.last else { throw MusicToolError(errorDescription: "The music tool printed no result.") }
        return try decode(type, from: Data(last))
    }

    /// Decodes one JSON document, including a pretty-printed response.
    static func decode<T: Decodable>(_ type: T.Type, from data: Data) throws -> T {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        return try decoder.decode(type, from: data)
    }
}

private final class ProcessBox: @unchecked Sendable {
    private let process: Process
    init(_ process: Process) { self.process = process }
    func terminate() { if process.isRunning { process.terminate() } }
}

/// Collects process output and reports complete lines safely across pipe handler queues.
private final class LineCollector: Sendable {
    private struct Buffers {
        var all = Data()
        var partial = Data()
    }
    private let state = Mutex(Buffers())
    private let onLine: (@Sendable (String) -> Void)?

    init(onLine: (@Sendable (String) -> Void)?) { self.onLine = onLine }

    var data: Data { state.withLock { $0.all } }

    func append(_ chunk: Data) {
        guard !chunk.isEmpty else { return }
        let lines: [String] = state.withLock { buf in
            buf.all.append(chunk)
            buf.partial.append(chunk)
            var found: [String] = []
            while let end = buf.partial.firstIndex(of: UInt8(ascii: "\n")) {
                found.append(String(decoding: buf.partial[buf.partial.startIndex..<end], as: UTF8.self))
                buf.partial.removeSubrange(buf.partial.startIndex...end)
            }
            return found
        }
        lines.forEach { onLine?($0) }
    }
}
