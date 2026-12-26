import Darwin
import Foundation
import Synchronization

// Access to the job's process is serialized; cancellation never addresses other processes.
final class MediaOperation: Sendable {
    private struct State: @unchecked Sendable {
        var cancelled = false
        var child: Process?
    }
    private let state = Mutex(State())

    func cancel() {
        state.withLock { s in
            s.cancelled = true
            if let child = s.child, child.isRunning { child.interrupt() }
        }
    }

    func check() throws {
        try state.withLock { if $0.cancelled { throw CancellationError() } }
    }

    func run(_ process: Process) throws -> Int32 {
        try state.withLock { s in
            if s.cancelled { throw CancellationError() }
            try process.run()
            s.child = process
        }
        process.waitUntilExit()
        return try state.withLock { s in
            s.child = nil
            if s.cancelled { throw CancellationError() }
            return process.terminationStatus
        }
    }

    func publish(_ callback: () throws -> Void) throws {
        try state.withLock { s in
            if s.cancelled { throw CancellationError() }
            try callback()
        }
    }
}

enum MediaWorker {
    private static let toolPaths = ["/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"]

    static func save(_ plan: MediaPlan, musicScript: URL?, operation: MediaOperation,
                     preparingForMusic: Bool = false) throws -> URL {
        let files = FileManager.default
        let destinationAccess = plan.destination.startAccessingSecurityScopedResource()
        let sourceAccess = plan.source.isFileURL && plan.source.startAccessingSecurityScopedResource()
        defer {
            if destinationAccess { plan.destination.stopAccessingSecurityScopedResource() }
            if sourceAccess { plan.source.stopAccessingSecurityScopedResource() }
        }
        try operation.check()
        try MediaPlan.checkFileArea(plan.destination)
        let directory = plan.destination.resolvingSymlinksInPath().standardizedFileURL
        guard (try? directory.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true else {
            throw MediaError.missingFolder
        }
        let output = directory.appending(path: plan.output.lastPathComponent)
        guard !files.fileExists(atPath: output.path), (try? files.destinationOfSymbolicLink(atPath: output.path)) == nil else {
            throw MediaError.alreadyExists
        }
        let source = plan.source.isFileURL ? plan.source.resolvingSymlinksInPath().standardizedFileURL : plan.source
        if source.isFileURL {
            try MediaPlan.checkFileArea(source)
            guard (try? source.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true else {
                throw MediaError.unsupportedFile
            }
        }

        let staging = directory.appending(path: ".sjel-media-\(UUID().uuidString)", directoryHint: .isDirectory)
        try files.createDirectory(at: staging, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: staging) }

        let produced: URL
        switch plan.kind {
        case .video where source.isFileURL:
            produced = staging.appending(path: "local.\(source.pathExtension.lowercased())")
            try files.copyItem(at: source, to: produced)
        case .video:
            try requireVPN(operation: operation)
            let downloader = try tool("yt-dlp")
            let ffmpeg = try tool("ffmpeg")
            let target = staging.path.replacingOccurrences(of: "%", with: "%%") + "/video.%(ext)s"
            try run(downloader, ["--ignore-config", "--no-playlist", "--no-cache-dir", "--no-overwrites", "--no-progress",
                                 "--color", "never", "--ffmpeg-location", ffmpeg.deletingLastPathComponent().path,
                                 "-f", "bv*[ext=mp4]+ba[ext=m4a]/b[ext=mp4]", "--merge-output-format", "mp4",
                                 "-o", target, "--", source.absoluteString], in: staging, operation: operation)
            produced = staging.appending(path: "video.mp4")
        case .audio:
            guard let musicScript else { throw MediaError.missingTool("Music helper") }
            _ = try tool("ffmpeg")
            _ = try tool("ffprobe")
            if !source.isFileURL { _ = try tool("yt-dlp") }
            let songFolder = staging.appending(path: "audio", directoryHint: .isDirectory)
            var args = ["-I", musicScript.path, "song", source.isFileURL ? source.path : source.absoluteString]
            if source.isFileURL { args.append("--local") }
            args += ["--title=\(plan.title)", "--artist=\(plan.artist)", "--album=\(plan.album)", "--outdir", songFolder.path]
            if preparingForMusic && !source.isFileURL {
                args += ["--source-reference=\(source.absoluteString)"]
            } else {
                args.append("--no-art")
            }
            try run(try tool("python3", directories: ["/usr/bin"]), args, in: staging, operation: operation)
            let results = try files.contentsOfDirectory(at: songFolder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles])
                .filter { $0.pathExtension == "m4a" }
            guard results.count == 1, let file = results.first else { throw MediaError.noOutput }
            produced = file
        }
        let values = try? produced.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey])
        guard values?.isRegularFile == true, values?.isSymbolicLink != true, (values?.fileSize ?? 0) > 0 else {
            throw MediaError.noOutput
        }
        try operation.publish { try moveWithoutReplacing(produced, to: output) }
        return output
    }

    /// Every link download needs this VPN connection (`scutil --nc list` shows the name).
    /// Downloads through the Music helper get the same check from `music/music`.
    static let downloadVPN = "ProtonVPN"

    static func requireVPN(operation: MediaOperation) throws {
        let status = try? capture(URL(fileURLWithPath: "/usr/sbin/scutil"), ["--nc", "status", downloadVPN],
                                  operation: operation)
        guard let status, String(decoding: status, as: UTF8.self).split(separator: "\n").first == "Connected" else {
            try operation.check()
            throw MediaError.vpnDisconnected(downloadVPN)
        }
    }

    static func tool(_ name: String, directories: [String] = toolPaths) throws -> URL {
        for directory in directories {
            let path = URL(fileURLWithPath: directory).appending(path: name)
            if FileManager.default.isExecutableFile(atPath: path.path) { return path }
        }
        throw MediaError.missingTool(name)
    }

    static func capture(_ executable: URL, _ args: [String], operation: MediaOperation,
                        usingUserHome: Bool = false) throws -> Data {
        let staging = FileManager.default.temporaryDirectory.appending(path: "sjel-media-\(UUID())")
        try FileManager.default.createDirectory(at: staging, withIntermediateDirectories: false,
                                                attributes: [.posixPermissions: 0o700])
        defer { try? FileManager.default.removeItem(at: staging) }
        return try run(executable, args, in: staging, operation: operation, usingUserHome: usingUserHome)
    }

    @discardableResult
    private static func run(_ executable: URL, _ args: [String], in staging: URL, operation: MediaOperation,
                            usingUserHome: Bool = false) throws -> Data {
        let log = staging.appending(path: "error.log")
        let output = staging.appending(path: "output.log")
        try Data().write(to: output, options: .withoutOverwriting)
        let stdout = try FileHandle(forWritingTo: output)
        defer { try? stdout.close() }
        try Data().write(to: log, options: .withoutOverwriting)
        let writer = try FileHandle(forWritingTo: log)
        defer { try? writer.close() }
        let process = Process()
        process.executableURL = executable
        process.arguments = args
        process.currentDirectoryURL = staging
        process.environment = ["PATH": toolPaths.joined(separator: ":"),
                               "HOME": usingUserHome ? URL.homeDirectory.path : staging.path,
                               "TMPDIR": usingUserHome ? FileManager.default.temporaryDirectory.path : staging.path,
                               "SMIVERK_MUSIC_CACHE": staging.appending(path: "cache").path,
                               "NO_COLOR": "1", "LANG": "en_US.UTF-8"]
        process.standardInput = FileHandle.nullDevice
        process.standardOutput = stdout
        process.standardError = writer
        let code = try operation.run(process)
        guard code == 0 else {
            let reader = try FileHandle(forReadingFrom: log)
            defer { try? reader.close() }
            let end = try reader.seekToEnd()
            try reader.seek(toOffset: end > 3000 ? end - 3000 : 0)
            let tail = String(decoding: try reader.read(upToCount: 3000) ?? Data(), as: UTF8.self)
                .trimmingCharacters(in: .whitespacesAndNewlines)
            throw MediaError.failed(tail)
        }
        return try Data(contentsOf: output, options: .mappedIfSafe)
    }

    private static func moveWithoutReplacing(_ source: URL, to destination: URL) throws {
        try source.withUnsafeFileSystemRepresentation { from in
            try destination.withUnsafeFileSystemRepresentation { to in
                guard let from, let to else { throw MediaError.invalidName }
                guard renamex_np(from, to, UInt32(RENAME_EXCL)) == 0 else {
                    if errno == EEXIST { throw MediaError.alreadyExists }
                    throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
                }
            }
        }
    }
}
