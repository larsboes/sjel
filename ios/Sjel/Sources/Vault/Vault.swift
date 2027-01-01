import Foundation
import RoomsKit
import RoomsUI
import SjelKit
import Observation

/// Access to the Obsidian vault in iCloud Drive. The user picks the vault folder once; the app
/// keeps a bookmark to it. Every write goes through NSFileCoordinator so iCloud and Obsidian see
/// a consistent file. Placement follows the vault contract (decided 2026-11-23):
/// room scans in `Areas/Housing/<flat>/Scans/<stamp>/`, object scans in
/// `Atlas/Items/Assets/<item>/`. A room scan is linked from the note of its flat. The items themselves are in the web app.
@MainActor
@Observable
final class Vault {
    private(set) var root: URL? { didSet { gear = Self.gearModel(root) } }
    /// The items of the web app, with their photos from the vault.
    /// Only a test sets it.
    var gear = Vault.gearModel(nil)
    var lastError: String?
    private let key = "vaultBookmark"

    init() {
        restore()
        // The first look at the iCloud folder can take a while, so it happens before a view needs it.
        Task.detached(priority: .utility) { _ = Self.packingList }
    }

    nonisolated private static var isTest: Bool {
        let process = ProcessInfo.processInfo
        return process.environment["SJEL_VAULT"]?.isEmpty == false || process.environment["XCTestConfigurationFilePath"] != nil
            || process.arguments.contains("--ui-testing")
    }

    /// The web app on the homelab. `deploy.py` puts the address into this app's Info.plist. A test never has it.
    nonisolated static let webApp: URL? = isTest ? nil : (Bundle.main.object(forInfoDictionaryKey: "SjelWebURL") as? String)
        .flatMap { $0.isEmpty ? nil : URL(string: $0) }

    /// The records of the web app, with their copy on this iPhone.
    nonisolated static let records: RecordStore? = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") { return CaptureFixture.records() }
        #endif
        return webApp.map { app in
            RecordStore(server: app, folder: .applicationSupportDirectory.appending(path: "Records/\(app.host() ?? "app")-\(app.port ?? 443)"))
        }
    }()

    /// When the owner works and has time, with its copy on this iPhone.
    nonisolated static let hours: SavedAnswer<PlanHours>? = {
        #if DEBUG
        if ProcessInfo.processInfo.arguments.contains("--ui-testing") {
            return SavedAnswer(server: SampleHomelabServer.address, folder: .temporaryDirectory.appending(path: "sjel-ui-hours"), send: SampleHomelabServer().send)
        }
        #endif
        return webApp.map { app in
            SavedAnswer(server: app, folder: .applicationSupportDirectory.appending(path: "Homelab/\(app.host() ?? "app")-\(app.port ?? 443)"))
        }
    }()

    private static func gearModel(_ root: URL?) -> GearModel { GearModel(records, read: gearReader(root)) }

    /// Without the vault, the items have no pictures.
    nonisolated static func gearReader(_ root: URL?) -> @Sendable ([SharedRecord]) -> [GearItem] {
        { records in
            root.flatMap { root in try? withAccess(root: root) { GearItem.all(records, vault: $0) } } ?? GearItem.all(records, vault: nil)
        }
    }

    /// In Sjel's iCloud folder. A test gets an empty list at each launch.
    nonisolated static let packingList: URL = {
        if isTest { return PackingList.url(folder: nil, fallback: .temporaryDirectory.appending(path: UUID().uuidString)) }
        return PackingList.url(folder: FileManager.default.url(forUbiquityContainerIdentifier: PackingList.container)?
            .appending(path: "Documents", directoryHint: .isDirectory))
    }()

    // MARK: Folder access

    func choose(_ url: URL) {
        guard url.startAccessingSecurityScopedResource() else { lastError = "No access to that folder."; return }
        defer { url.stopAccessingSecurityScopedResource() }
        guard FileManager.default.fileExists(atPath: url.appendingPathComponent("Atlas").path) else {
            lastError = "That folder has no Atlas/ subfolder. Pick the vault folder itself."
            return
        }
        do {
            UserDefaults.standard.set(try url.bookmarkData(), forKey: key)
            root = url
            lastError = nil
        } catch { lastError = error.localizedDescription }
    }

    private func restore() {
        let env = ProcessInfo.processInfo.environment
        let args = ProcessInfo.processInfo.arguments
        if let overridePath = env["SJEL_VAULT"], !overridePath.isEmpty {
            let url = URL(fileURLWithPath: overridePath, isDirectory: true)
            if FileManager.default.fileExists(atPath: url.path) {
                root = url
                return
            }
        }
        if args.contains("--ui-testing") {
            root = Self.ensureUITestingFixtureVault()
            return
        }
        guard let data = UserDefaults.standard.data(forKey: key) else { return }
        var stale = false
        if let url = try? URL(resolvingBookmarkData: data, bookmarkDataIsStale: &stale) {
            root = url
            if stale, url.startAccessingSecurityScopedResource() {
                defer { url.stopAccessingSecurityScopedResource() }
                UserDefaults.standard.set(try? url.bookmarkData(), forKey: key)
            }
        }
    }

    /// An invented trip that starts in five days, with a train, one planned day and two stops.
    private nonisolated static func writeFixtureTrip(in base: URL) {
        let day = { (offset: Int) -> String in
            let date = Calendar.current.date(byAdding: .day, value: offset, to: .now) ?? .now
            return VaultDateFormatters.day.string(from: date)
        }
        let trips = "Atlas/Events/Trips/Sample Coast"
        let train = """
        ## Confirmed Trains

        \(LegMode.train.header)
        | --- | --- | --- | --- | --- | --- |
        | ICE 100 | Alpha Hbf | Beta Hbf | \(day(5))T09:40+01:00 | \(day(5))T12:10+01:00 |  |

        ## Tickets
        - ICE 100 · Ref `SAMPLE` · Coach 7 Seat 42

        """
        let notes = [
            "\(trips)/Sample Coast.md": "---\ntitle: Sample Coast\ndate_start: \(day(5))\ndate_end: \(day(8))\n---\n\(train)",
            "\(trips)/Day 1.md": "---\nday: 1\ndate: \(day(5))\n---\n[[Sample Coast]] [[Old Town Walls]] [[Lighthouse Café]]\n",
            "Atlas/Places/Old Town Walls.md": "---\nsummary: Walk the walls\ncoordinates: [54.32, 10.13]\ntrips: \"[[Sample Coast]]\"\n---\n",
            "Atlas/Places/Lighthouse Café.md": "---\ncoordinates: [54.33, 10.15]\ntrips: \"[[Sample Coast]]\"\n---\n",
            "Atlas/Places/Harbour Hotel.md": "---\nkind: hotel\ncoordinates: [54.31, 10.14]\ntrips: \"[[Sample Coast]]\"\n---\n",
        ]
        for (path, text) in notes {
            let url = base.appending(path: path)
            try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
    }

    /// Creates a deterministic synthetic vault in the temporary directory for UI tests (`--ui-testing`)
    /// so Simulator and XCUITest runs can exercise Rooms, Gear, and Inbox without iCloud Drive.
    nonisolated static func ensureUITestingFixtureVault() -> URL {
        let fm = FileManager.default
        let base = fm.temporaryDirectory.appendingPathComponent("sjel-ui-fixture-vault", isDirectory: true)
        let flatDir = base.appendingPathComponent("Areas/Housing/Fixture-Flat", isDirectory: true)
        let itemsDir = base.appendingPathComponent("Atlas/Items", isDirectory: true)
        let inboxDir = base.appendingPathComponent("Resources/Inbox", isDirectory: true)
        // Items that an earlier test saved would be duplicates in the next one.
        if !ProcessInfo.processInfo.arguments.contains("--ui-keep-drafts") { try? fm.removeItem(at: itemsDir) }
        try? fm.createDirectory(at: flatDir.appendingPathComponent("Scans", isDirectory: true), withIntermediateDirectories: true)
        try? fm.createDirectory(at: itemsDir, withIntermediateDirectories: true)
        try? fm.createDirectory(at: inboxDir, withIntermediateDirectories: true)

        writeFixtureTrip(in: base)
        #if DEBUG
        // A sample check-in from an earlier launch would suppress Today's evening prompt.
        let folder = base.appending(path: "Journal/Mood")
        try? fm.removeItem(at: folder)
        if ProcessInfo.processInfo.arguments.contains("--ui-check-in") {
            let now = Date.now
            let month = VaultDateFormatters.yearMonth.string(from: now)
            let stamp = VaultDateFormatters.dateTime.string(from: now)
            let row = "- **\(stamp)** · `Good` | note: Sample walk <!-- id:ui-walk -->\n"
            try? fm.createDirectory(at: folder, withIntermediateDirectories: true)
            try? row.write(to: folder.appending(path: "\(month).md"), atomically: true, encoding: .utf8)
        }
        for (path, text) in TodayFixture.taskNotes {
            let url = base.appending(path: path)
            try? fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
            try? text.write(to: url, atomically: true, encoding: .utf8)
        }
        // An earlier test can have moved this note.
        let idea = "Resources/Inbox/Idea for the balcony.md"
        for folder in ["\(trashFolder)/Resources", "Resources/Archive"] { try? fm.removeItem(at: base.appending(path: folder)) }
        if ProcessInfo.processInfo.arguments.contains("--ui-inbox") {
            try? "# Idea for the balcony\n\nTwo boxes with herbs.\n".write(to: base.appending(path: idea), atomically: true, encoding: .utf8)
        } else { try? fm.removeItem(at: base.appending(path: idea)) }
        #endif
        let flatNote = flatDir.appendingPathComponent("Fixture-Flat.md")
        if !fm.fileExists(atPath: flatNote.path) {
            let content = "---\ntype: place\n---\n\n# Fixture Flat\n\n## Scans\n"
            try? content.write(to: flatNote, atomically: true, encoding: .utf8)
        }
        let inboxNote = inboxDir.appendingPathComponent("Inbox.md")
        if !fm.fileExists(atPath: inboxNote.path) {
            let content = "# Inbox\n\n## Quick capture\n- Fixture inbox item\n"
            try? content.write(to: inboxNote, atomically: true, encoding: .utf8)
        }
        return base
    }

    nonisolated static func withAccess<T>(root: URL, _ body: (URL) throws -> T) throws -> T {
        let accessed = root.startAccessingSecurityScopedResource()
        if !accessed {
            let env = ProcessInfo.processInfo.environment
            let args = ProcessInfo.processInfo.arguments
            let isLocalFixture = env["SJEL_VAULT"] != nil
                || args.contains("--ui-testing")
                || root.path.hasPrefix(FileManager.default.temporaryDirectory.path)
            guard isLocalFixture else {
                throw ScanError("The vault folder is no longer accessible. Pick it again.")
            }
            return try body(root)
        }
        defer { root.stopAccessingSecurityScopedResource() }
        return try body(root)
    }

    nonisolated static func sanitizeFilename(_ raw: String, fallback: String = "Untitled") -> String {
        let forbidden = CharacterSet(charactersIn: "/\\:#^[]|?*\"<>")
        let cleaned = raw.components(separatedBy: forbidden).joined(separator: " ")
            .split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let name = String(cleaned.prefix(80)).trimmingCharacters(in: .whitespaces)
        return name.isEmpty ? fallback : name
    }

    func withAccess<T>(_ body: (URL) throws -> T) throws -> T {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try Self.withAccess(root: root, body)
    }

    // MARK: Owners

    /// Flats: subfolders of Areas/Housing whose folder note has `type: place`.
    func flats() -> [String] {
        guard let root else { return [] }
        return Self.readFlats(root: root)
    }

    func flatsAsync() async -> [String] {
        guard let root else { return [] }
        return await Task.detached(priority: .utility) { Self.readFlats(root: root) }.value
    }

    nonisolated private static func readFlats(root: URL) -> [String] {
        (try? withAccess(root: root) { root in
            let dir = root.appendingPathComponent("Areas/Housing")
            return try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.isDirectoryKey])
                .filter { (try? $0.resourceValues(forKeys: [.isDirectoryKey]).isDirectory) == true }
                .filter { folder in
                    // A flat is a folder whose folder note says `type: place` (`Flat/Flat.md`).
                    let note = folder.appendingPathComponent(folder.lastPathComponent + ".md")
                    let head = (try? String(contentsOf: note, encoding: .utf8))?.prefix(400) ?? ""
                    return head.contains("\ntype: place\n")
                }
                .map(\.lastPathComponent)
                .sorted()
        }) ?? []
    }

    // MARK: Writes

    /// The writer of the chosen vault. It works off the main actor too.
    var files: VaultFiles {
        get throws {
            guard let root else { throw ScanError("Pick the vault folder first.") }
            return VaultFiles(root: root)
        }
    }

    func createNote(_ note: String, text: String) throws { try files.createNote(note, text: text) }
    func noteExists(_ note: String) -> Bool { (try? files.noteExists(note)) ?? false }
    func appendScanLine(_ line: String, toNote note: String) throws {
        try appendLine(line, section: "Scans", toNote: note)
    }

    /// Write a Reel note to `Resources/Inbox/Reels/` in the shape the Reels Base reads
    /// (`Projects/Reels/Reels.md`). File name: the first words of the note, else the time.
    @discardableResult
    func saveReel(link: URL, note: String) throws -> String {
        var url = link.absoluteString
        if url.contains("instagram.com/"), let q = url.firstIndex(of: "?") { url = String(url[..<q]) }
        let text = note.trimmingCharacters(in: .whitespacesAndNewlines)
        let first = text.split(whereSeparator: \.isNewline).first.map(String.init) ?? ""
        let words = first.components(separatedBy: CharacterSet(charactersIn: "/\\:#^[]|?*\"<>")).joined(separator: " ")
            .split(separator: " ").prefix(8).joined(separator: " ")
        let base = words.isEmpty ? "Reel \(scanStamp())" : "\(words) \(scanDay())"
        func q(_ v: String) -> String { "\"" + v.replacingOccurrences(of: "\\", with: "\\\\").replacingOccurrences(of: "\"", with: "\\\"") + "\"" }
        let body = """
        ---
        type: reel
        summary: \(q(String(first.prefix(160))))
        categories:
          - "[[Reels]]"
        topic:
        source: \(q(url))
        captured: \(q(scanDay()))
        status: inbox
        ---

        \(text)

        [Reel](\(url))

        """
        var name = base, n = 2
        while noteExists("Resources/Inbox/Reels/\(name).md") { name = "\(base) \(n)"; n += 1 }
        try createNote("Resources/Inbox/Reels/\(name).md", text: body)
        return name
    }

    /// Append `line` to the `## <section>` section of a note, creating the section at the end if missing.
    /// Does nothing if the note is missing.
    func appendLine(_ line: String, section: String, toNote note: String) throws {
        guard try withAccess({ FileManager.default.fileExists(atPath: $0.appendingPathComponent(note).path) }) else { return }
        try files.appendLines([(line, section)], toNote: note)
    }

    // MARK: Inbox & Trips

    struct InboxNote: Identifiable, Equatable, Sendable {
        let id: String
        let title: String
        let folder: String
        let preview: String
        let modified: Date
        /// The note that every quick capture is added to. It stays in the inbox.
        var collectsCaptures = false
    }

    struct InboxSummary: Equatable, Sendable {
        let count: Int
        let newestTitle: String?
    }

    /// Lightweight inbox metadata scan for launch/tab badges: reads only directory entries and mtimes,
    /// avoiding full file-body UTF-8 reads across every note in `Resources/Inbox/` and `Resources/Inbox/Reels/`.
    func inboxSummaryAsync() async -> InboxSummary {
        guard let root else { return InboxSummary(count: 0, newestTitle: nil) }
        return await Task.detached(priority: .utility) { Self.readInboxSummary(root: root) }.value
    }

    /// The notes that can be sorted, so without the one that collects the quick captures.
    nonisolated static func readInboxSummary(root: URL) -> InboxSummary {
        (try? withAccess(root: root) { root in
            let folders = ["Resources/Inbox", "Resources/Inbox/Reels"]
            var count = 0
            var newestDate: Date = .distantPast
            var newestTitle: String?
            for rel in folders {
                let dir = root.appendingPathComponent(rel, isDirectory: true)
                guard let files = try? FileManager.default.contentsOfDirectory(
                    at: dir,
                    includingPropertiesForKeys: [.contentModificationDateKey]
                ) else { continue }
                for file in files where file.pathExtension == "md" && !isCaptureNote(file, root: root) {
                    count += 1
                    let mod = (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast
                    if newestTitle == nil || mod > newestDate {
                        newestDate = mod
                        newestTitle = file.deletingPathExtension().lastPathComponent
                    }
                }
            }
            return InboxSummary(count: count, newestTitle: newestTitle)
        }) ?? InboxSummary(count: 0, newestTitle: nil)
    }

    func inboxItems() throws -> [InboxNote] {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try Self.readNotes(in: Self.inboxFolders, root: root)
    }

    func inboxItemsAsync() async throws -> [InboxNote] {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try await Task.detached(priority: .utility) { try Self.readNotes(in: Self.inboxFolders, root: root) }.value
    }

    /// The deleted inbox notes, the last changed first.
    func deletedInboxItemsAsync() async throws -> [InboxNote] {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try await Task.detached(priority: .utility) {
            try Self.readNotes(in: Self.inboxFolders.map { "\(Self.trashFolder)/\($0)" }, root: root)
        }.value
    }

    private nonisolated static let inboxFolders = ["Resources/Inbox", "Resources/Inbox/Reels"]
    /// Obsidian's own trash folder in the vault. A deleted note keeps its path below it.
    nonisolated static let trashFolder = ".trash"

    /// A missing folder has no notes. A folder that cannot be read throws, because it is not proven empty.
    nonisolated private static func readNotes(in folders: [String], root: URL) throws -> [InboxNote] {
        try withAccess(root: root) { root in
            var results: [InboxNote] = []
            for rel in folders {
                let dir = root.appendingPathComponent(rel, isDirectory: true)
                let files: [URL]
                do {
                    files = try FileManager.default.contentsOfDirectory(at: dir, includingPropertiesForKeys: [.contentModificationDateKey])
                } catch CocoaError.fileReadNoSuchFile { continue }
                for file in files where file.pathExtension == "md" {
                    let text = try? String(contentsOf: file, encoding: .utf8)
                    let bodyLines = (text ?? "").split(separator: "\n", omittingEmptySubsequences: true)
                        .filter { !$0.hasPrefix("---") && !$0.hasPrefix("type:") && !$0.hasPrefix("created:") && !$0.hasPrefix("source:") && !$0.hasPrefix("#") }
                    results.append(InboxNote(
                        id: "\(rel)/\(file.lastPathComponent)",
                        title: file.deletingPathExtension().lastPathComponent,
                        folder: rel.hasSuffix("Reels") ? "Reel" : "Inbox",
                        preview: text == nil ? "This note cannot be read yet. iCloud may still be loading it." : bodyLines.prefix(2).joined(separator: " "),
                        modified: (try? file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate) ?? .distantPast,
                        collectsCaptures: isCaptureNote(file, root: root)
                    ))
                }
            }
            return results.sorted { $0.modified > $1.modified }
        }
    }

    /// Whether the file is `VaultCapture.inboxNote`, also when the path is spelled in another way.
    nonisolated private static func isCaptureNote(_ file: URL, root: URL) -> Bool {
        func plain(_ url: URL) -> String { url.standardizedFileURL.resolvingSymlinksInPath().path }
        // The Mac's file system finds the note in any case.
        return plain(file).caseInsensitiveCompare(plain(root.appendingPathComponent(VaultCapture.inboxNote))) == .orderedSame
    }

    /// Call it before any change to a file.
    nonisolated private static func refuseCaptureNote(_ relPath: String, root: URL) throws {
        guard isCaptureNote(root.appendingPathComponent(relPath), root: root) else { return }
        throw ScanError("This note collects the quick captures, so it stays in the inbox.")
    }

    /// A note that moved out of the inbox or out of the trash. `undoInboxMove` takes it back.
    struct InboxMove: Equatable, Sendable {
        /// Paths in the vault.
        let from, to: String
        /// The note's text before and after, when the move also changed it.
        var textBefore, textAfter: String?
    }

    enum InboxAction: Sendable {
        case archive, delete
        /// Files the note under a cleaned title, and adds the tags when its frontmatter has none.
        case file(folder: String, title: String, tags: [String])
    }

    @discardableResult
    func moveInboxItem(_ relPath: String, _ action: InboxAction) throws -> InboxMove {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try Self.moveInboxItem(relPath, action, root: root)
    }

    func moveInboxItemAsync(_ relPath: String, _ action: InboxAction) async throws -> InboxMove {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try await Task.detached(priority: .userInitiated) { try Self.moveInboxItem(relPath, action, root: root) }.value
    }

    nonisolated static func moveInboxItem(_ relPath: String, _ action: InboxAction, root: URL) throws -> InboxMove {
        try withAccess(root: root) { root in
            try refuseCaptureNote(relPath, root: root)
            let name = (relPath as NSString).lastPathComponent
            switch action {
            case .archive: return InboxMove(from: relPath, to: try move(relPath, to: "Resources/Archive", named: name, root: root))
            case .delete:
                let folder = (relPath as NSString).deletingLastPathComponent
                return InboxMove(from: relPath, to: try move(relPath, to: "\(trashFolder)/\(folder)", named: name, root: root))
            case let .file(folder, title, tags):
                guard let safeFolder = OnDeviceIntelligence.normalizeDestinationFolder(folder) else { throw ScanError("Invalid destination folder.") }
                let old = (name as NSString).deletingPathExtension
                let base = sanitizeFilename(title, fallback: old.isEmpty ? "Untitled Note" : old)
                // Read first, so a note that cannot be read stays in the inbox.
                let before = try String(contentsOf: root.appendingPathComponent(relPath), encoding: .utf8)
                let after = OnDeviceIntelligence.applySuggestedTags(tags, to: before)
                // The tags come first, so a failure leaves a whole note in the inbox.
                if after != before {
                    try VaultFiles.coordinatedWrite(to: root.appendingPathComponent(relPath)) { try after.write(to: $0, atomically: true, encoding: .utf8) }
                }
                let filed = try move(relPath, to: safeFolder, named: base + ".md", root: root)
                guard after != before else { return InboxMove(from: relPath, to: filed) }
                return InboxMove(from: relPath, to: filed, textBefore: before, textAfter: after)
            }
        }
    }

    /// Moves the note back, under its old name. It refuses when a new note has that name. Text that was edited after the move stays.
    func undoInboxMove(_ change: InboxMove) async throws {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        try await Task.detached(priority: .userInitiated) { try Self.undoInboxMove(change, root: root) }.value
    }

    nonisolated static func undoInboxMove(_ change: InboxMove, root: URL) throws {
        try withAccess(root: root) { root in
            let from = root.appendingPathComponent(change.from), to = root.appendingPathComponent(change.to)
            guard FileManager.default.fileExists(atPath: to.path) else { throw ScanError("The note is no longer in \((change.to as NSString).deletingLastPathComponent).") }
            try FileManager.default.createDirectory(at: from.deletingLastPathComponent(), withIntermediateDirectories: true)
            do { try coordinatedMove(to, to: from) } catch CocoaError.fileWriteFileExists {
                throw ScanError("The inbox has a new note with this name. Nothing was changed.")
            }
            if let before = change.textBefore, (try? String(contentsOf: from, encoding: .utf8)) == change.textAfter {
                try VaultFiles.coordinatedWrite(to: from) { try before.write(to: $0, atomically: true, encoding: .utf8) }
            }
        }
    }

    /// Moves a note into `folder`, under a numbered name if that name is taken. Returns its new path. It never replaces a file.
    nonisolated private static func move(_ relPath: String, to folder: String, named name: String, root: URL) throws -> String {
        let source = root.appendingPathComponent(relPath), dir = root.appendingPathComponent(folder, isDirectory: true)
        let vault = root.standardizedFileURL.path
        guard dir.standardizedFileURL.path.hasPrefix(vault + "/") else { throw ScanError("Destination folder must stay inside the vault.") }
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
        for number in 1...999 {
            let candidate = number == 1 ? name : "\(base) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
            do {
                try coordinatedMove(source, to: dir.appendingPathComponent(candidate))
                return "\(folder)/\(candidate)"
            } catch CocoaError.fileWriteFileExists {}
        }
        throw ScanError("There are too many notes named \(base) in \(folder).")
    }

    /// iCloud and Obsidian learn that it is the same file.
    nonisolated private static func coordinatedMove(_ source: URL, to target: URL) throws {
        var coordError: NSError?
        var bodyError: Error?
        let coordinator = NSFileCoordinator()
        coordinator.coordinate(writingItemAt: source, options: .forMoving, writingItemAt: target, options: [], error: &coordError) { source, target in
            do {
                try FileManager.default.moveItem(at: source, to: target)
                coordinator.item(at: source, didMoveTo: target)
            } catch { bodyError = error }
        }
        if let error = coordError ?? bodyError { throw error }
    }

    func readNote(_ relPath: String) throws -> String {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try Self.readNote(relPath, root: root)
    }

    func readNoteAsync(_ relPath: String) async throws -> String {
        guard let root else { throw ScanError("Pick the vault folder first.") }
        return try await Task.detached(priority: .userInitiated) {
            try Self.readNote(relPath, root: root)
        }.value
    }

    nonisolated static func readNote(_ relPath: String, root: URL) throws -> String {
        try withAccess(root: root) { root in
            let url = root.appendingPathComponent(relPath)
            return try String(contentsOf: url, encoding: .utf8)
        }
    }
}

struct ScanError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

enum VaultDateFormatters {
    static let stamp: DateFormatter = makeFormatter("yyyy-MM-dd_HHmm")
    static let day: DateFormatter = makeFormatter("yyyy-MM-dd")
    static let time: DateFormatter = makeFormatter("HH:mm")
    static let dateTime: DateFormatter = makeFormatter("yyyy-MM-dd HH:mm")
    static let yearMonth: DateFormatter = makeFormatter("yyyy-MM")

    private static func makeFormatter(_ format: String) -> DateFormatter {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = format
        return f
    }
}

func scanStamp(_ date: Date = .now) -> String {
    VaultDateFormatters.stamp.string(from: date)
}

func scanDay(_ date: Date = .now) -> String { String(scanStamp(date).prefix(10)) }
