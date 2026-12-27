import Foundation

enum Subprocess {
    enum Capture {
        case separate
        case combined
        case stderrOnly
    }

    struct Output {
        let exitCode: Int32
        let stdout: Data
        let stderr: Data

        var stdoutText: String { String(decoding: stdout, as: UTF8.self) }
        var stderrText: String { String(decoding: stderr, as: UTF8.self) }
    }

    /// Blocking. Run off the main actor for commands that can take time.
    static func run(_ executable: String, arguments: [String], in directory: URL? = nil,
                    environment: [String: String]? = nil, input: Data? = nil, capture: Capture = .separate) throws -> Output {
        let files = FileManager.default
        let spool = files.temporaryDirectory.appending(path: "sjel-process-\(UUID())")
        try files.createDirectory(at: spool, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: spool) }

        let stdoutURL = spool.appending(path: "stdout")
        let stderrURL = spool.appending(path: "stderr")
        let stderr = try openOutput(stderrURL)
        defer { try? stderr.close() }
        let stdout = capture == .separate ? try openOutput(stdoutURL) : nil
        defer { try? stdout?.close() }

        // Regular files can receive both streams while we wait, without pipe backpressure.
        let process = Process()
        process.executableURL = URL(fileURLWithPath: executable)
        process.arguments = arguments
        if let directory { process.currentDirectoryURL = directory }
        if let environment { process.environment = environment }
        if let stdout { process.standardOutput = stdout }
        if capture == .combined { process.standardOutput = stderr }
        process.standardError = stderr
        // For a short input, which fits into the buffer of the pipe. The end tells the command that no more comes.
        let stdin = input.map { _ in Pipe() }
        if let stdin { process.standardInput = stdin }
        try process.run()
        if let input, let stdin {
            try stdin.fileHandleForWriting.write(contentsOf: input)
            try stdin.fileHandleForWriting.close()
        }
        process.waitUntilExit()

        let diagnostics = try Data(contentsOf: stderrURL)
        let output = switch capture {
        case .combined: diagnostics
        case .separate: try Data(contentsOf: stdoutURL)
        case .stderrOnly: Data()
        }
        return Output(exitCode: process.terminationStatus, stdout: output,
                      stderr: capture == .combined ? Data() : diagnostics)
    }

    private static func openOutput(_ url: URL) throws -> FileHandle {
        try Data().write(to: url, options: .withoutOverwriting)
        return try FileHandle(forWritingTo: url)
    }
}
