import Foundation

/// Opens a command in a new, visible Rex pane. Sjel never opens Terminal.app.
enum RexPane {
    struct Failure: LocalizedError {
        let errorDescription: String?
    }

    /// `Versions/Current` follows Rex updates.
    static let executable = FileManager.default.homeDirectoryForCurrentUser.appending(
        path: "Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex")

    /// Rex passes each argument unchanged, so the command needs no shell quoting.
    /// `--interactive` reads ~/.zshrc, which puts agents such as pi on PATH.
    static func arguments(_ command: [String], directory: URL) -> [String] {
        let label = "sjel-" + ((command.first as NSString?)?.lastPathComponent ?? "command")
        return ["run", "--keep-open", "--interactive", "--cwd", directory.path, "--label", label, "--"] + command
    }

    static func open(_ command: [String], directory: URL = SjelPaths.repoRoot) throws {
        guard FileManager.default.isExecutableFile(atPath: executable.path) else {
            throw Failure(errorDescription: "Rex is not installed. Sjel opens commands only in a Rex pane.")
        }
        let result = try Subprocess.run(executable.path, arguments: arguments(command, directory: directory))
        guard result.exitCode == 0 else {
            let detail = result.stderrText.trimmingCharacters(in: .whitespacesAndNewlines)
            throw Failure(errorDescription: "Rex could not open a pane (exit \(result.exitCode)). \(detail)")
        }
    }
}
