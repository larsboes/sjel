import Foundation

extension PDFReading {
    private struct Envelope: Decodable {
        struct Result: Decodable {
            struct Part: Decodable {
                let page_number: Int
                let content: String
            }
            let pages: [Part]
        }
        let result: Result
    }

    // The comparison path never sees the source path, inherited settings or a live network.
    static func xberg(_ bytes: Data, count: Int, language: String) throws -> [Page] {
        let fm = FileManager.default
        let paths = [NSHomeDirectory() + "/.cargo/bin/xberg", "/opt/homebrew/bin/xberg", "/usr/local/bin/xberg"]
        let tessdata = ["/opt/homebrew/share/tessdata", "/usr/local/share/tessdata"]
        guard let tool = paths.first(where: fm.isExecutableFile(atPath:)),
              let models = tessdata.first(where: { fm.isReadableFile(atPath: $0 + "/" + language + ".traineddata") })
        else { throw Failure.xberg }
        // Seatbelt subpath rules match the physical directory, not the /var or /tmp alias.
        let root = URL(fileURLWithPath: "/private/tmp", isDirectory: true).appending(path: UUID().uuidString)
        try fm.createDirectory(at: root, withIntermediateDirectories: false, attributes: [.posixPermissions: 0o700])
        defer { try? fm.removeItem(at: root) }
        let input = root.appending(path: "input.pdf")
        try bytes.write(to: input)
        let task = Process()
        task.currentDirectoryURL = root
        task.executableURL = URL(fileURLWithPath: "/usr/bin/sandbox-exec")
        let policy = """
        (version 1)(allow default)(deny network*)(deny file-write*)
        (deny file-read* (subpath (param "PRIVATE_HOME")))
        (allow file-read* (literal (param "TOOL")))
        (allow file-read* file-write* (subpath (param "WORK")) (literal "/dev/null"))
        """
        task.arguments = ["-D", "WORK=" + root.path, "-D", "PRIVATE_HOME=" + NSHomeDirectory(),
                          "-D", "TOOL=" + tool, "-p", policy, tool, "extract", "--no-config-discovery",
                          "--log-level", "warn", "--no-cache", "true", "--format", "json", "--ocr", "true",
                          "--ocr-backend", "tesseract", "--ocr-language", language, "--extract-pages", "true",
                          "--content-format", "plain", "input.pdf"]
        task.environment = ["HOME": root.path, "TMPDIR": root.path + "/", "XDG_CACHE_HOME": root.path,
                            "TESSDATA_PREFIX": models, "HF_HUB_OFFLINE": "1",
                            "PATH": "/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin"]
        let output = Pipe()
        task.standardOutput = output
        // Xberg can exit successfully with just the native footer after a backend failure.
        let log = root.appending(path: "diagnostics")
        try Data().write(to: log)
        let diagnostics = try FileHandle(forWritingTo: log)
        task.standardError = diagnostics
        task.standardInput = FileHandle.nullDevice
        try task.run()
        var data = Data()
        while let chunk = try output.fileHandleForReading.read(upToCount: 65536), !chunk.isEmpty {
            guard data.count + chunk.count <= PDFIntake.maxBytes else {
                task.terminate()
                throw Failure.xberg
            }
            data.append(chunk)
        }
        task.waitUntilExit()
        try diagnostics.close()
        let messages = try String(contentsOf: log, encoding: .utf8)
        guard task.terminationStatus == 0, !messages.contains("backend failed"),
              !messages.contains("ERROR"),
              let parts = try? JSONDecoder().decode(Envelope.self, from: data).result.pages,
              parts.map(\.page_number) == Array(1...count) else { throw Failure.xberg }
        return parts.map { part in
            let blocks = part.content.components(separatedBy: "\n\n").compactMap { chunk -> Block? in
                let text = chunk.trimmingCharacters(in: .whitespacesAndNewlines)
                return text.isEmpty ? nil : Block(kind: .paragraph, method: .xberg, bounds: nil, text: text)
            }
            let warning = blocks.isEmpty ? "No text returned. Check the original." : "Xberg \(language): text only. Verify reading order."
            return Page(number: part.page_number, blocks: blocks, warnings: [warning])
        }
    }
}
