import Foundation

/// The technology list that `security/stack.py` writes: the notes of the vault, joined with the projects
/// and the findings of the last scan. The notes own the judgement. The app only shows it.
struct TechnologyStack: Decodable, Equatable, Sendable {
    /// A name in a list of alternatives or connections. `inferred` means that no note states it.
    struct Reference: Decodable, Equatable, Sendable {
        let name: String
        let inferred: Bool
    }

    /// One dependency of a project, or one file that names the technology.
    struct Use: Decodable, Equatable, Sendable {
        /// `npm:svelte`, or `file:uv.lock` for a tool that no manifest declares.
        let id: String
        /// Relative to the project. Empty for the project folder itself.
        let folder: String
        let spec: String
        let versions: [String]

        /// The identifier without its registry.
        var package: String { id.split(separator: ":", maxSplits: 1).last.map(String.init) ?? id }
        /// The locked versions, or the range of the manifest without a lockfile.
        var version: String { versions.isEmpty ? spec : versions.joined(separator: ", ") }
    }

    struct ProjectUse: Decodable, Equatable, Identifiable, Sendable {
        var id: String { name }
        /// The name in the project list, for `sjel://mac/projects/<name>`.
        let name: String
        /// All open findings of the project, not only those of this technology.
        let findings: Int
        let uses: [Use]

        /// The versions of the main package: the first one that the note names and the project uses.
        func versions(of packages: [String]) -> String {
            let main = packages.first { id in uses.contains { $0.id == id && !$0.version.isEmpty } }
            var versions: [String] = []
            for use in uses where use.id == main && !versions.contains(use.version) { versions.append(use.version) }
            return versions.joined(separator: ", ")
        }

        /// One line per package and version, with its folders.
        var lines: [String] {
            var order: [String] = [], folders: [String: [String]] = [:]
            for use in uses {
                let line = [use.package, use.version].filter { !$0.isEmpty }.joined(separator: " ")
                if folders[line] == nil { order.append(line) }
                folders[line, default: []].append(use.folder)
            }
            return order.map { line in
                let places = folders[line]!.filter { !$0.isEmpty }
                if places.isEmpty { return line }
                return "\(line) in \(places.count > 3 ? "\(places.count) folders" : places.joined(separator: ", "))"
            }
        }
    }

    struct Finding: Decodable, Equatable, Sendable {
        /// The name in the scan, for `sjel://mac/security/<name>`.
        let target: String
        let package: String
        let version: String
        let severity: String
        let vuln: String
        let fixedIn: String
        let urgent: Bool
    }

    struct Technology: Decodable, Equatable, Identifiable, Sendable {
        var id: String { name }
        let name: String
        /// The path in the vault, without an extension.
        let note: String
        /// False for a technology that has only a row in the overview note.
        let hasNote: Bool
        let area: String
        let use: String
        let because: String
        let `where`: String
        /// adopt, trial, assess or hold. Empty for a technology without a verdict.
        let verdict: String
        /// An agent wrote the verdict and the owner has not confirmed it.
        let proposed: Bool
        let insteadOf: [Reference]
        let connectsTo: [Reference]
        let packages: [String]
        let links: [String]
        let installed: String
        let projects: [ProjectUse]
        let findings: [Finding]

        var hasUrgentFinding: Bool { findings.contains(where: \.urgent) }

        /// True when each word is in the name, the use or an alternative. "search text" finds ripgrep.
        func matches(_ search: String) -> Bool {
            let text = ([name, use] + insteadOf.map(\.name)).joined(separator: "\n")
            return search.split(whereSeparator: \.isWhitespace).allSatisfy { text.localizedCaseInsensitiveContains($0) }
        }
    }

    /// A package that several repositories use and no note covers.
    struct Unnoted: Decodable, Equatable, Sendable {
        let package: String
        let projects: [String]
    }

    struct Problem: Decodable, Equatable, Sendable {
        let note: String
        let message: String
    }

    static let currentSchema = 1

    let schemaVersion: Int
    /// Ordered by the areas of the overview note.
    let technologies: [Technology]
    let noNote: [Unnoted]
    let problems: [Problem]

    /// Nil for a file that this version of the app cannot read.
    static func decode(_ data: Data) -> Self? {
        let decoder = JSONDecoder()
        decoder.keyDecodingStrategy = .convertFromSnakeCase
        guard let stack = try? decoder.decode(Self.self, from: data), stack.schemaVersion == currentSchema else { return nil }
        return stack
    }

    func technology(_ name: String) -> Technology? { technologies.first { $0.name == name } }

    /// The matching technologies per area, both in file order.
    func areas(matching search: String) -> [(name: String, technologies: [Technology])] {
        var order: [String] = [], groups: [String: [Technology]] = [:]
        for technology in technologies where technology.matches(search) {
            if groups[technology.area] == nil { order.append(technology.area) }
            groups[technology.area, default: []].append(technology)
        }
        return order.map { ($0, groups[$0]!) }
    }

    /// The technologies that this one connects to, and those that connect to it. A note names a connection once.
    func neighbors(of technology: Technology) -> [Reference] {
        var found = technology.connectsTo
        for other in technologies where other.name != technology.name && !found.contains(where: { $0.name == other.name }) {
            if let link = other.connectsTo.first(where: { $0.name == technology.name }) {
                found.append(Reference(name: other.name, inferred: link.inferred))
            }
        }
        return found
    }
}

extension AppInventoryScanner {
    /// `DEFAULT_OUT` in `security/stack.py`.
    static let stackFile = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".local/state/sjel/security/stack.json")

    static func loadStack(file: URL = stackFile) -> TechnologyStack? {
        (try? Data(contentsOf: file)).flatMap(TechnologyStack.decode)
    }

    /// Runs `security/stack.py`, which writes the file. Returns an error text, or nil.
    static func updateStack() async -> String? { await runSecurityTool("stack.py") }

    /// Runs a script of `security/`. Returns an error text, or nil.
    static func runSecurityTool(_ script: String) async -> String? {
        await Task.detached(priority: .utility) {
            guard let uv = findExecutable("uv") else { return "uv is not installed (brew install uv)." }
            let result = runProcess(uv, arguments: ["run", "--directory", securityScript.path, script])
            guard result.exitCode == 0 else {
                return result.stderrText.split(separator: "\n").last.map(String.init) ?? "\(script) exited with \(result.exitCode)"
            }
            return nil
        }.value
    }
}
