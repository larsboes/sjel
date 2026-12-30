import Foundation
import Synchronization

struct RoomCaptureToolError: LocalizedError {
    let errorDescription: String?
}

/// Runs `room-capture/room_capture.py` from the repository.
enum RoomCaptureTool {
    enum Command: Sendable, Equatable {
        case list
        case pull
        case refresh(flat: String)
        case sync(flat: String, stamp: String)
        case train(flat: String, stamp: String)
        case check(flat: String, stamp: String)

        var arguments: [String] {
            switch self {
            case .list: ["list", "--json"]
            case .pull: ["pull", "--json"]
            case .refresh(let flat): ["refresh", "--pull", "--json", "--", flat]
            case .sync(let flat, let stamp): ["--flat=\(flat)", "--stamp", stamp, "--write"]
            case .train(let flat, let stamp): ["train", flat, stamp, "--json"]
            case .check(let flat, let stamp): ["check", flat, stamp, "--json"]
            }
        }
    }

    static func directory(repo: URL = SjelPaths.repoRoot) -> URL { repo.appending(path: "room-capture") }

    /// Runs the command and passes each output line to `onLine`. Returns the standard output.
    /// Cancelling the task stops the tool.
    static func run(_ command: Command, repo: URL = SjelPaths.repoRoot, uv: String? = SjelPaths.uv,
                    onLine: @escaping @Sendable (String) -> Void) async throws -> String {
        let folder = directory(repo: repo)
        guard FileManager.default.fileExists(atPath: folder.appending(path: "room_capture.py").path) else {
            throw RoomCaptureToolError(errorDescription: "The room capture tool is not at \(folder.path).")
        }
        guard let uv else { throw RoomCaptureToolError(errorDescription: "uv is not installed (brew install uv).") }
        let process = Process()
        let tool = ["run", "--locked", "--directory", folder.path, "room_capture.py"]
        let slot = repo.appending(path: "shell/build-slot")
        switch command {
        case .refresh:
            // Let the slot forward cancellation directly to uv, even while the job waits.
            process.executableURL = slot
            process.arguments = [uv] + tool + command.arguments
        case .sync:
            process.executableURL = slot
            process.arguments = [repo.appending(path: "web/send-scans").path] + command.arguments
        default:
            process.executableURL = URL(filePath: uv)
            process.arguments = tool + command.arguments
        }
        // A Finder launch has no shell PATH, and the trainer is a separate binary.
        let path = "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"
        process.environment = ["PATH": "\(path):\(URL.homeDirectory.path)/.cargo/bin:\(URL.homeDirectory.path)/.local/bin",
                               "HOME": URL.homeDirectory.path, "LANG": "en_US.UTF-8",
                               "TMPDIR": FileManager.default.temporaryDirectory.path,
                               "NO_COLOR": "1", "PYTHONUNBUFFERED": "1"]
        return try await run(process, onLine: onLine)
    }

    static func run(_ process: Process, onLine: @escaping @Sendable (String) -> Void) async throws -> String {
        let output = Pipe(), errors = Pipe()
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = output
        process.standardError = errors
        let running = RunningProcess(process)
        return try await withTaskCancellationHandler {
            try running.start()
            // Reading to the end also waits for child processes that hold the pipes.
            async let standardOutput = lines(of: output.fileHandleForReading, onLine: onLine)
            async let standardError = lines(of: errors.fileHandleForReading, onLine: onLine)
            let text = await standardOutput
            let message = await standardError
            let status = await running.exitStatus()
            await running.waitUntilStopped()
            try Task.checkCancellation()
            // A pull that copied only some captures ends with status 1 and a result.
            guard status == 0 || RoomCaptureReport.result(in: text) != nil else {
                throw RoomCaptureToolError(errorDescription: RoomCaptureReport.failure(status: status, output: text, errors: message))
            }
            return text
        } onCancel: {
            running.stop()
        }
    }

    /// Reads until the process closes the pipe, also after a cancellation, so that the process can end cleanly.
    @concurrent
    private static func lines(of handle: FileHandle, onLine: @Sendable (String) -> Void) async -> String {
        var all: [String] = []
        var partial = Data()
        while true {
            let chunk = handle.availableData
            partial.append(chunk)
            // Progress bars end a line with a carriage return.
            while let end = partial.firstIndex(where: { $0 == UInt8(ascii: "\n") || $0 == UInt8(ascii: "\r") }) {
                let line = String(decoding: partial[partial.startIndex..<end], as: UTF8.self)
                partial.removeSubrange(partial.startIndex...end)
                if !line.isEmpty { all.append(line); onLine(line) }
            }
            if chunk.isEmpty { break }
        }
        if !partial.isEmpty {
            let line = String(decoding: partial, as: UTF8.self)
            all.append(line)
            onLine(line)
        }
        return all.joined(separator: "\n")
    }
}

private final class RunningProcess: @unchecked Sendable {
    private struct State {
        var isCancelled = false
        var stopping: Task<Void, Never>?
    }

    private let process: Process
    private let state = Mutex(State())
    /// The tool gives its trainer 10 seconds to end before it kills it.
    private static let toolGrace = Duration.seconds(15)
    private static let groupGrace = Duration.seconds(2)
    private let exit: AsyncStream<Int32>

    init(_ process: Process) {
        self.process = process
        let (exit, continuation) = AsyncStream.makeStream(of: Int32.self)
        self.exit = exit
        process.terminationHandler = {
            continuation.yield($0.terminationStatus)
            continuation.finish()
        }
    }

    func start() throws {
        try state.withLock { state in
            if state.isCancelled { throw CancellationError() }
            // Swift runs tasks on threads that block signals, and a new process inherits that.
            // Without this, `uv` and the tool never see the SIGTERM of `stop()` and cannot clean up.
            var none = sigset_t(), previous = sigset_t()
            sigemptyset(&none)
            pthread_sigmask(SIG_SETMASK, &none, &previous)
            defer { pthread_sigmask(SIG_SETMASK, &previous, nil) }
            try process.run()
        }
    }

    /// Not `waitUntilExit()`: on a task's thread it can miss the exit and wait forever.
    func exitStatus() async -> Int32 {
        // A detached task, because a cancelled one stops reading before the process has ended.
        await Task.detached { [exit] in
            for await status in exit { return status }
            return -1
        }.value
    }

    /// Asks `uv` to end. `uv` passes SIGTERM to Python, which stops the trainer and removes its temporary files.
    /// Then stops what is left in the process group: `uv` does not reach the children of Python.
    func stop() {
        state.withLock { state in
            state.isCancelled = true
            guard state.stopping == nil, process.isRunning else { return }
            let pid = process.processIdentifier
            // Foundation starts the process as the leader of its own group.
            let ownsGroup = getpgid(pid) == pid
            // Not `terminate()`: it signals the whole group, and `uv` then passes on a second SIGTERM.
            kill(pid, SIGTERM)
            state.stopping = Task.detached { [process] in
                await Self.wait(Self.toolGrace) { !process.isRunning }
                guard ownsGroup else {
                    if process.isRunning { kill(pid, SIGKILL) }
                    return
                }
                guard kill(-pid, 0) == 0 else { return }
                kill(-pid, SIGTERM)
                await Self.wait(Self.groupGrace) { kill(-pid, 0) != 0 }
                kill(-pid, SIGKILL)
            }
        }
    }

    /// Returns when no process of a cancelled command is left.
    func waitUntilStopped() async { await state.withLock { $0.stopping }?.value }

    private static func wait(_ limit: Duration, until isDone: () -> Bool) async {
        let end = ContinuousClock.now + limit
        while !isDone(), ContinuousClock.now < end { try? await Task.sleep(for: .milliseconds(50)) }
    }
}

/// The only place that knows the tool's JSON. Unknown fields are ignored.
///
/// With `--json` the tool prints one object per line. The last line is the result or the error:
/// - `{"event": "progress", "phase": "prepare|train|write|pull", "done", "total", "splats"}`, `splats` only sometimes
/// - `{"event": "result", …}`
/// - `{"event": "error", "error"}`
///
/// Lines that are not JSON come from `uv` on the standard error.
enum RoomCaptureReport {
    struct Listed: Equatable, Sendable, Identifiable {
        let flat: String
        let stamp: String
        let state: String
        var problem: String?
        var id: String { "\(flat)/\(stamp)" }
    }

    struct Progress: Equatable, Sendable {
        var fraction: Double?
        var message: String?
    }

    struct Result: Equatable, Sendable {
        var summary: String?
        var warnings: [String] = []
    }

    struct Refresh: Equatable, Sendable {
        let flat: String
        let stamp: String
        let result: Result
        var synced = false
    }

    static func refresh(in output: String, flat: String) -> Refresh? {
        guard let object = ending(of: output, event: "result"),
              let pull = object["pull"] as? [String: Any],
              let copied = pull["pulled"] as? [Any] else { return nil }
        let stamp: String, summary: String
        if let existing = object["unchanged"] as? String, object["trained"] as? Bool == false {
            stamp = existing
            summary = "No changes. Skipped training."
        } else if object["flat"] as? String == flat, let saved = object["stamp"] as? String,
                  let count = object["splat_count"] as? Int, count > 0 {
            stamp = saved
            summary = "\(copied.count) copied · \(count.formatted()) splats"
        } else { return nil }
        guard stamp.range(of: #"^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}$"#, options: .regularExpression) != nil else { return nil }
        var warnings = object["warnings"] as? [String] ?? []
        if copied.isEmpty, (pull["present"] as? [Any])?.isEmpty == true {
            warnings.append("No photo captures for this apartment on the connected iPhone. Check Photos and the apartment name.")
        }
        return Refresh(flat: flat, stamp: stamp, result: Result(summary: summary, warnings: warnings))
    }

    /// The room captures of `list`. Item captures have no flat.
    static func listed(in output: String) -> [Listed]? {
        guard let rows = ending(of: output, event: "result")?["captures"] as? [[String: Any]] else { return nil }
        return rows.compactMap { row in
            guard let flat = row["flat"] as? String, let stamp = row["stamp"] as? String,
                  let state = row["state"] as? String else { return nil }
            return Listed(flat: flat, stamp: stamp, state: state, problem: row["problem"] as? String)
        }
    }

    /// Reads one output line as progress. A line that is not JSON is its own message.
    static func progress(of line: String) -> Progress {
        guard let object = json(line) else {
            let text = line.trimmingCharacters(in: .whitespaces)
            return Progress(message: text.isEmpty ? nil : text)
        }
        guard object["event"] as? String == "progress", let phase = object["phase"] as? String,
              let done = object["done"] as? Int, let total = object["total"] as? Int, total > 0 else { return Progress() }
        let name = switch phase {
        case "prepare": "Preparing photos"
        case "train": "Training"
        case "write": "Writing the splat"
        case "pull": "Copying captures"
        case "align": "Aligning scans"
        default: phase
        }
        var message = "\(name): \(done.formatted()) of \(total.formatted())"
        if let splats = object["splats"] as? Int { message += " · \(splats.formatted()) splats" }
        return Progress(fraction: min(max(Double(done) / Double(total), 0), 1), message: message)
    }

    /// The result of `pull`, `train` or `check`. Nil when the last line is not a result.
    static func result(in output: String) -> Result? {
        guard let object = ending(of: output, event: "result") else { return nil }
        var warnings = object["warnings"] as? [String] ?? []
        if let pulled = object["pulled"] as? [Any] {
            for row in (object["failed"] as? [[String: Any]] ?? []) + (object["unavailable"] as? [[String: Any]] ?? []) {
                let name = (row["path"] ?? row["device"]) as? String
                warnings.append([name, row["problem"] as? String].compactMap(\.self).joined(separator: ": "))
            }
            let present = (object["present"] as? [Any])?.count ?? 0
            return Result(summary: "\(pulled.count) copied · \(present) already on this Mac", warnings: warnings)
        }
        let hidden: Set<String> = ["event", "flat", "stamp", "format", "path"]
        let parts = object.keys.sorted().filter { !hidden.contains($0) }.compactMap { name -> String? in
            let label = name.replacingOccurrences(of: "_", with: " ")
            if let number = object[name] as? Double {
                return "\(label): \(number.formatted(.number.precision(.fractionLength(0...2))))"
            }
            return (object[name] as? String).map { "\(label): \($0)" }
        }
        return Result(summary: parts.isEmpty ? nil : parts.joined(separator: " · "), warnings: warnings)
    }

    /// Why a command failed, and what to do about it.
    static func failure(status: Int32, output: String, errors: String) -> String {
        // Without an error line the tool did not start, and `uv` or Python wrote the reason.
        let reason = ending(of: output, event: "error")?["error"] as? String
            ?? errors.split(separator: "\n").last.map(String.init) ?? "The capture tool stopped with status \(status)."
        return switch status {
        case 3: "\(reason)\nWait until it ends, then try again."
        case 4: "\(reason)\nConnect the iPhone, unlock it and try again."
        default: reason
        }
    }

    private static func ending(of output: String, event: String) -> [String: Any]? {
        guard let object = output.split(separator: "\n").last.flatMap({ json(String($0)) }),
              object["event"] as? String == event else { return nil }
        return object
    }

    private static func json(_ text: String) -> [String: Any]? {
        try? JSONSerialization.jsonObject(with: Data(text.utf8)) as? [String: Any]
    }
}
