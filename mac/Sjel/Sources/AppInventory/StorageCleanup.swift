import CoreServices
import CryptoKit
import Darwin
import Foundation
import os
import UniformTypeIdentifiers

/// How a file looked when the scan read it. A file that looks different now stays where it is.
struct StorageStamp: Hashable, Sendable {
    let device: dev_t
    let inode: ino_t
    let size: off_t
    let seconds, nanoseconds: Int

    init(_ info: stat) {
        (device, inode, size) = (info.st_dev, info.st_ino, info.st_size)
        (seconds, nanoseconds) = (info.st_mtimespec.tv_sec, info.st_mtimespec.tv_nsec)
    }
}

/// Another file with the same content.
struct StorageCopy: Hashable, Sendable {
    let url: URL
    let stamp: StorageStamp
}

/// An app or a file that the owner may no longer need, with the facts to decide.
struct StorageCleanupItem: Identifiable, Sendable {
    enum List: String, CaseIterable, Identifiable, Sendable {
        case apps, installers, duplicates
        var id: String { rawValue }
    }

    let list: List
    let name: String
    /// What it is, such as "Disk image".
    let what: String
    let url: URL
    /// What an emptied Trash gives back.
    let bytes: Int64
    /// When an installer arrived. Nil for the other lists.
    var added: Date?
    /// From Spotlight. Nil means unknown, not unused.
    let lastUsed: Date?
    let stamp: StorageStamp
    /// Files with the same content, also the ones that no row offers.
    var copies: [StorageCopy] = []
    /// Only APFS tells whether two files share their blocks. False when this volume did not say.
    var isSizeCertain = true

    var id: String { url.path }

    /// Why it is in the list.
    func reason(at now: Date) -> String {
        switch list {
        case .apps: "not opened for \(Self.age(lastUsed ?? now, at: now))"
        case .installers: "\(url.deletingLastPathComponent().lastPathComponent == "Desktop" ? "on the Desktop" : "in Downloads") for \(Self.age(added ?? now, at: now))"
        case .duplicates:
            copies.first.map { copy in
                let name = copy.url.lastPathComponent == url.lastPathComponent ? "the one" : "“\(copy.url.lastPathComponent)”"
                return "same content as \(name) in \(Self.folder(copy.url))" + (copies.count > 1 ? " and \(copies.count - 1) more" : "")
            } ?? ""
        }
    }

    static func folder(_ url: URL) -> String { (url.deletingLastPathComponent().path as NSString).abbreviatingWithTildeInPath }

    /// Whole months or years, or days below two months.
    static func age(_ date: Date, at now: Date) -> String {
        let parts = Calendar.current.dateComponents([.month], from: date, to: now), months = parts.month ?? 0
        if months >= 24 { return "\(months / 12) years" }
        if months >= 2 { return "\(months) months" }
        let days = max(0, Int(now.timeIntervalSince(date) / 86_400))
        return days == 1 ? "1 day" : "\(days) days"
    }
}

/// What a clean-up scan found. Picking and removing work on these values, so that tests need no real files.
struct StorageCleanupResult: Sendable {
    var at = Date.now
    /// Each list has its largest first. The copies of one file stand together.
    var items: [StorageCleanupItem] = []
    /// Unused apps that Homebrew installed. Homebrew has to remove them, or it keeps a record of an app that is gone.
    var homebrewApps = 0
    /// What the lists leave out.
    var notes: [String] = []
    /// Why there are no lists.
    var problem: String?

    func items(_ list: StorageCleanupItem.List) -> [StorageCleanupItem] { items.filter { $0.list == list } }

    func bytes(_ ids: Set<String>) -> Int64 { items.filter { ids.contains($0.id) }.reduce(0) { $0 + $1.bytes } }

    /// One copy of a file always stays, so the last one cannot join the others.
    func canPick(_ item: StorageCleanupItem, with picked: Set<String>) -> Bool {
        item.list != .duplicates || item.copies.contains { !picked.contains($0.url.path) }
    }

    /// The result after these items left. A copy that has become the only one is no duplicate.
    func without(_ ids: Set<String>) -> StorageCleanupResult {
        var result = self
        result.items = items.compactMap { item in
            guard !ids.contains(item.id) else { return nil }
            var item = item
            item.copies.removeAll { ids.contains($0.url.path) }
            return item.list == .duplicates && item.copies.isEmpty ? nil : item
        }
        return result
    }
}

/// The limits of a clean-up scan, and where it reads the facts that a test folder does not have.
struct StorageCleanupRules: Sendable {
    var now = Date.now
    /// An app counts as unused after this many days, like in Cleanup.
    var unusedDays = 90
    /// An installer that arrived or was opened later is still in use.
    var installerDays = 30
    var minimumDuplicateBytes: Int64 = 100_000_000
    var chunkBytes = 1 << 20
    /// Names or bundle identifiers of the apps with **Keep**, in lowercase.
    var keptApps = StorageCleanupRules.savedKeptApps()
    var lastUsed: @Sendable (URL) -> Date? = StorageScanner.lastUsed
    var added: @Sendable (URL) -> Date? = { try? $0.resourceValues(forKeys: [.addedToDirectoryDateKey]).addedToDirectoryDate }
    var runningPrograms: @Sendable () -> Set<String> = StorageScanner.runningPrograms

    static let keepItemsFile = URL.homeDirectory.appending(path: ".local/state/sjel/security/keep-items.json")

    private static func savedKeptApps() -> Set<String> {
        struct Kept: Decodable { let scope, name: String }
        let kept = (try? Data(contentsOf: keepItemsFile)).flatMap { try? JSONDecoder().decode([Kept].self, from: $0) } ?? []
        return Set(kept.filter { $0.scope == "app" }.map { $0.name.lowercased() })
    }
}

enum StorageCleanupStage: Equatable, Sendable {
    case looking
    /// Reads the files that may be duplicates.
    case comparing(Int, of: Int)
}

/// The clean-up lists of Storage. They use the measurement and the location list of the storage scan.
extension StorageScanner {
    /// What counts as an installer, by extension.
    static let installerKinds = ["dmg": "Disk image", "pkg": "Installer package", "mpkg": "Installer package", "zip": "Zip file", "xip": "Signed archive"]
    /// Libraries and disk bundles. macOS knows them only while their app is installed.
    static let bundleExtensions: Set<String> = [
        "app", "aplibrary", "backupbundle", "bundle", "fcpbundle", "framework", "git", "imovielibrary", "lrdata", "lrlibrary", "musiclibrary",
        "photoslibrary", "sparsebundle", "theater", "tvlibrary", "utm", "xcarchive",
    ]
    private static let backupWords: Set<String> = ["backup", "backups", "sicherung", "sicherungen"]

    /// Runs on a queue of background priority, so that macOS uses the efficient cores and slows the reading down.
    /// A task would not do: Swift raises its priority to the one of the view that waits for it. Nil when the task is cancelled.
    static func cleanup(home: URL = .homeDirectory, configuration: URL, applications: URL = URL(filePath: "/Applications"),
                        rules: StorageCleanupRules = .init(), progress: @escaping @Sendable (StorageCleanupStage) -> Void) async -> StorageCleanupResult? {
        let stopped = OSAllocatedUnfairLock(initialState: false)
        return await withTaskCancellationHandler {
            await withCheckedContinuation { done in
                DispatchQueue(label: "sjel.storage.cleanup", qos: .background).async {
                    done.resume(returning: cleanupOnDisk(home: home, configuration: configuration, applications: applications, rules: rules,
                                                         progress: progress) { stopped.withLock { $0 } })
                }
            }
        } onCancel: {
            stopped.withLock { $0 = true }
        }
    }

    /// Reads metadata, and the content of files that may be duplicates. Moves nothing and fetches nothing from the cloud.
    static func cleanupOnDisk(
        home: URL, configuration: URL, applications: URL = URL(filePath: "/Applications"), caskroom: URL = URL(filePath: "/opt/homebrew/Caskroom"),
        rules: StorageCleanupRules, progress: (StorageCleanupStage) -> Void = { _ in }, isCancelled: () -> Bool = { false }
    ) -> StorageCleanupResult? {
        let policy = getiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD)
        setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, IOPOL_MATERIALIZE_DATALESS_FILES_OFF)
        defer { setiopolicy_np(IOPOL_TYPE_VFS_MATERIALIZE_DATALESS_FILES, IOPOL_SCOPE_THREAD, policy) }

        var result = StorageCleanupResult(at: rules.now)
        let protected: Set<FileID>
        do {
            protected = Set(try configuredLocations(configuration, home: home).compactMap { try? metadata($0.url).get() }.map(FileID.init))
        } catch {
            result.problem = "Sjel cannot read storage.json, so it does not know which folders to leave alone."
            return result
        }
        progress(.looking)
        unusedApps(in: [applications, home.appending(path: "Applications")], casks: caskApps(caskroom), protected: protected,
                   rules: rules, isCancelled: isCancelled, result: &result)
        oldInstallers(in: ["Downloads", "Desktop"].map { home.appending(path: $0) }, protected: protected, rules: rules, result: &result)
        guard !isCancelled() else { return nil }
        duplicates(in: home, protected: protected, rules: rules, progress: progress, isCancelled: isCancelled, result: &result)
        return isCancelled() ? nil : result
    }

    // MARK: - Apps

    static func lastUsed(_ url: URL) -> Date? {
        MDItemCreateWithURL(kCFAllocatorDefault, url as CFURL).flatMap { MDItemCopyAttribute($0, kMDItemLastUsedDate) } as? Date
    }

    /// The path of each running program. It also has the helpers without a window that an app starts.
    static func runningPrograms() -> Set<String> {
        var pids = [pid_t](repeating: 0, count: Int(max(0, proc_listallpids(nil, 0))) + 64)
        let count = proc_listallpids(&pids, Int32(pids.count * MemoryLayout<pid_t>.size))
        var path = [UInt8](repeating: 0, count: 4 * Int(MAXPATHLEN))
        return Set(pids.prefix(Int(max(0, count))).compactMap { pid in
            let length = proc_pidpath(pid, &path, UInt32(path.count))
            return length > 0 ? String(decoding: path.prefix(Int(length)), as: UTF8.self) : nil
        })
    }

    private static func isRunning(_ app: URL, _ programs: Set<String>) -> Bool { programs.contains { $0.hasPrefix(app.path + "/") } }

    /// The apps that Homebrew installed. Its folder for each version has a link to the app.
    private static func caskApps(_ caskroom: URL) -> Set<String> {
        func children(_ folder: URL) -> [URL] { (try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? [] }
        return Set(children(caskroom).flatMap(children).flatMap(children).filter { $0.pathExtension == "app" }.compactMap {
            (try? FileManager.default.destinationOfSymbolicLink(atPath: $0.path)).map { URL(filePath: $0).path }
        })
    }

    private static func unusedApps(in roots: [URL], casks: Set<String>, protected: Set<FileID>, rules: StorageCleanupRules,
                                   isCancelled: () -> Bool, result: inout StorageCleanupResult) {
        var locations: [StorageLocation] = [], gaps: [String] = []
        for root in roots { collectApplications(in: root, locations: &locations, gaps: &gaps) }
        let programs = rules.runningPrograms(), limit = rules.now.addingTimeInterval(-Double(rules.unusedDays) * 86_400)
        guard !programs.isEmpty else {
            result.notes.append("Sjel cannot see which apps are running, so it lists none")
            return
        }
        var unknown = 0, unreadable = gaps.count, found: [StorageCleanupItem] = []
        for location in locations {
            if isCancelled() { return }
            let app = location.url
            guard case .success(let info) = metadata(app), info.st_flags & UInt32(SF_RESTRICTED) == 0, !protected.contains(FileID(info)),
                  let data = try? Data(contentsOf: app.appending(path: "Contents/Info.plist")),
                  let plist = try? PropertyListSerialization.propertyList(from: data, format: nil) as? [String: Any],
                  let bundle = plist["CFBundleIdentifier"] as? String, !bundle.lowercased().hasPrefix("com.apple.") else { continue }
            let names = [plist["CFBundleDisplayName"] as? String, plist["CFBundleName"] as? String, location.name, bundle].compactMap { $0?.lowercased() }
            guard rules.keptApps.isDisjoint(with: names), !isRunning(app, programs) else { continue }
            guard let lastUsed = rules.lastUsed(app) else { unknown += 1; continue }
            guard lastUsed < limit else { continue }
            if casks.contains(app.path) { result.homebrewApps += 1; continue }
            guard let bytes = measure([location]).first?.bytes else { unreadable += 1; continue }
            found.append(.init(list: .apps, name: location.name, what: "App", url: app, bytes: bytes, lastUsed: lastUsed, stamp: StorageStamp(info)))
        }
        result.items += found.sorted(by: larger)
        if unknown > 0 { result.notes.append("\(unknown) \(unknown == 1 ? "app" : "apps") without a known last use") }
        if unreadable > 0 { result.notes.append("\(unreadable) app \(unreadable == 1 ? "place" : "places") not readable") }
    }

    private static func larger(_ first: StorageCleanupItem, _ second: StorageCleanupItem) -> Bool {
        first.bytes == second.bytes ? first.id < second.id : first.bytes > second.bytes
    }

    // MARK: - Installers

    /// Only what lies directly in the folders. An archive deeper inside belongs to something.
    private static func oldInstallers(in folders: [URL], protected: Set<FileID>, rules: StorageCleanupRules, result: inout StorageCleanupResult) {
        let limit = rules.now.addingTimeInterval(-Double(rules.installerDays) * 86_400)
        var found: [StorageCleanupItem] = []
        for folder in folders {
            guard case .success(let root) = metadata(folder), fileType(root) == S_IFDIR, !protected.contains(FileID(root)), !isOffLimits(folder) else { continue }
            guard let files = try? FileManager.default.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil, options: [.skipsHiddenFiles]) else {
                result.notes.append("\(folder.lastPathComponent) not readable")
                continue
            }
            for file in files {
                guard let what = installerKinds[file.pathExtension.lowercased()], case .success(let info) = metadata(file),
                      isPlainFile(info), !protected.contains(FileID(info)), !isBackup(file) else { continue }
                let added = rules.added(file) ?? Date(timeIntervalSince1970: TimeInterval(info.st_birthtimespec.tv_sec)), lastUsed = rules.lastUsed(file)
                guard max(added, lastUsed ?? added) < limit else { continue }
                let own = ownBytes(file)
                let bytes = own ?? allocated(info)
                guard bytes > 0 else { continue }
                found.append(.init(list: .installers, name: file.lastPathComponent, what: what, url: file, bytes: bytes, added: added,
                                   lastUsed: lastUsed, stamp: StorageStamp(info), isSizeCertain: own != nil))
            }
        }
        result.items += found.sorted(by: larger)
    }

    // MARK: - Duplicates

    private struct LargeFile {
        let url: URL
        let stamp: StorageStamp
        let allocated: Int64
    }

    private static func duplicates(in home: URL, protected: Set<FileID>, rules: StorageCleanupRules, progress: (StorageCleanupStage) -> Void,
                                   isCancelled: () -> Bool, result: inout StorageCleanupResult) {
        var unreadable = 0
        let listed = Set(result.items.map(\.stamp))
        let files = largeFiles(in: home, protected: protected, minimum: rules.minimumDuplicateBytes, unreadable: &unreadable, isCancelled: isCancelled)
            .filter { !listed.contains($0.stamp) }
        var groups = Dictionary(grouping: files, by: \.stamp.size).values.filter { $0.count > 1 }
        func equal(edgesOnly: Bool, before: () -> Void = {}) -> [[LargeFile]] {
            groups.flatMap { group -> [[LargeFile]] in
                var equal: [Data: [LargeFile]] = [:]
                for file in group {
                    if isCancelled() { return [] }
                    before()
                    if let digest = digest(file, chunk: rules.chunkBytes, edgesOnly: edgesOnly, isCancelled: isCancelled) {
                        equal[digest, default: []].append(file)
                    } else {
                        unreadable += 1
                    }
                }
                return equal.values.filter { $0.count > 1 }
            }
        }
        // The ends of a file tell most different files apart. Only what is still equal is read as a whole.
        groups = equal(edgesOnly: true)
        let total = groups.reduce(0) { $0 + $1.count }
        var done = 0
        groups = equal(edgesOnly: false) {
            done += 1
            progress(.comparing(done, of: total))
        }
        guard !isCancelled() else { return }

        var clones = 0, found: [[StorageCleanupItem]] = []
        for group in groups {
            let group = group.sorted { $0.url.path < $1.url.path }
            let rows = group.compactMap { file -> StorageCleanupItem? in
                let own = ownBytes(file.url)
                // A clone shares its blocks with another file. Its removal frees nothing, so it is the copy that stays.
                if let own, own < min(rules.minimumDuplicateBytes, file.allocated) { clones += 1; return nil }
                let what = UTType(filenameExtension: file.url.pathExtension)?.localizedDescription ?? "File"
                return .init(list: .duplicates, name: file.url.lastPathComponent, what: what, url: file.url, bytes: own ?? file.allocated,
                             lastUsed: rules.lastUsed(file.url), stamp: file.stamp,
                             copies: group.filter { $0.url != file.url }.map { .init(url: $0.url, stamp: $0.stamp) }, isSizeCertain: own != nil)
            }
            if !rows.isEmpty { found.append(rows) }
        }
        result.items += found.sorted { first, second in
            let sizes = (first.reduce(0) { $0 + $1.bytes }, second.reduce(0) { $0 + $1.bytes })
            return sizes.0 == sizes.1 ? first[0].id < second[0].id : sizes.0 > sizes.1
        }.flatMap(\.self)
        if clones > 0 { result.notes.append("\(clones) \(clones == 1 ? "copy" : "copies") that \(clones == 1 ? "takes" : "take") no space of \(clones == 1 ? "its" : "their") own") }
        if unreadable > 0 { result.notes.append("\(unreadable) \(unreadable == 1 ? "place" : "places") not readable") }
    }

    private static func largeFiles(in home: URL, protected: Set<FileID>, minimum: Int64, unreadable: inout Int, isCancelled: () -> Bool) -> [LargeFile] {
        var gaps = 0, files: [LargeFile] = []
        defer { unreadable += gaps }
        guard case .success(let root) = metadata(home),
              let entries = FileManager.default.enumerator(at: home, includingPropertiesForKeys: [], options: [.skipsHiddenFiles], errorHandler: { _, _ in
                  gaps += 1
                  return true
              }) else { return [] }
        for case let entry as URL in entries {
            if isCancelled() { return [] }
            guard case .success(let info) = metadata(entry) else { gaps += 1; continue }
            if fileType(info) == S_IFDIR {
                // Library has the data of apps, the cloud folders and the vault.
                if info.st_dev != root.st_dev || protected.contains(FileID(info)) || isOnlyInCloud(info) || isOffLimits(entry)
                    || entries.level == 1 && ["Library", "Applications"].contains(entry.lastPathComponent) { entries.skipDescendants() }
            } else if info.st_size >= max(1, minimum), isPlainFile(info), !protected.contains(FileID(info)), !isBackup(entry) {
                files.append(.init(url: entry, stamp: StorageStamp(info), allocated: allocated(info)))
            }
        }
        return files
    }

    /// Hashes a file in chunks. Nil when it changed, cannot be read or the scan stopped.
    private static func digest(_ file: LargeFile, chunk: Int, edgesOnly: Bool, isCancelled: () -> Bool) -> Data? {
        let descriptor = open(file.url.path, O_RDONLY | O_NOFOLLOW | O_CLOEXEC)
        guard descriptor >= 0 else { return nil }
        defer { close(descriptor) }
        // The content is of no use afterwards, so it must not push other files out of the memory.
        _ = fcntl(descriptor, F_NOCACHE, 1)
        func isUnchanged() -> Bool {
            var info = stat()
            return fstat(descriptor, &info) == 0 && StorageStamp(info) == file.stamp
        }
        guard isUnchanged() else { return nil }
        var hash = SHA256(), buffer = [UInt8](repeating: 0, count: chunk)
        var offset: off_t = 0
        while offset < file.stamp.size {
            if isCancelled() { return nil }
            let count = pread(descriptor, &buffer, chunk, offset)
            guard count > 0 else { return nil }
            buffer.withUnsafeBytes { hash.update(bufferPointer: UnsafeRawBufferPointer(rebasing: $0.prefix(count))) }
            offset = edgesOnly && offset == 0 ? max(off_t(count), file.stamp.size - off_t(chunk)) : offset + off_t(count)
        }
        return isUnchanged() ? Data(hash.finalize()) : nil
    }

    // MARK: - What stays out

    /// A repository, a vault, a bundle, a backup or a private folder is one thing. Nothing inside it is offered.
    private static func isOffLimits(_ folder: URL) -> Bool {
        isPrivate(folder) || isBackup(folder) || bundleExtensions.contains(folder.pathExtension.lowercased()) || folder.lastPathComponent == "node_modules"
            || [".git", ".obsidian"].contains { FileManager.default.fileExists(atPath: folder.appending(path: $0).path) }
            || !folder.pathExtension.isEmpty && (try? folder.resourceValues(forKeys: [.isPackageKey]))?.isPackage == true
    }

    private static func isBackup(_ url: URL) -> Bool {
        url.lastPathComponent.lowercased().split { !$0.isLetter }.contains { backupWords.contains(String($0)) }
    }

    /// A file on this Mac with one name. Another hard link would keep the content, and a file in the cloud uses no space.
    private static func isPlainFile(_ info: stat) -> Bool {
        fileType(info) == S_IFREG && info.st_nlink == 1 && info.st_flags & UInt32(SF_DATALESS) == 0
    }

    private static func allocated(_ info: stat) -> Int64 { Int64(info.st_blocks) * Int64(S_BLKSIZE) }

    /// The bytes that no clone shares, so what the removal of only this file frees. Nil when the file system does not say.
    static func ownBytes(_ url: URL) -> Int64? {
        var wanted = attrlist()
        wanted.bitmapcount = u_short(ATTR_BIT_MAP_COUNT)
        wanted.commonattr = attrgroup_t(ATTR_CMN_RETURNED_ATTRS)
        wanted.forkattr = attrgroup_t(ATTR_CMNEXT_PRIVATESIZE)
        // The answer: its length, the five sets of returned attributes with the fork set last, then the value.
        var answer = [UInt8](repeating: 0, count: 64)
        let options = UInt32(FSOPT_NOFOLLOW) | UInt32(FSOPT_ATTR_CMN_EXTENDED)
        guard getattrlist(url.path, &wanted, &answer, answer.count, options) == 0 else { return nil }
        return answer.withUnsafeBytes { bytes in
            bytes.loadUnaligned(fromByteOffset: 20, as: attrgroup_t.self) & attrgroup_t(ATTR_CMNEXT_PRIVATESIZE) == 0 ? nil
                : bytes.loadUnaligned(fromByteOffset: 24, as: Int64.self)
        }
    }

    // MARK: - Before the Trash

    /// Splits the picked items into those that still are what the scan saw, and those that stay, with the reason.
    static func readyForTrash(_ picked: [StorageCleanupItem], programs: Set<String>) -> (ready: [StorageCleanupItem], staying: [String]) {
        let ids = Set(picked.map(\.id))
        func isUnchanged(_ url: URL, _ stamp: StorageStamp) -> Bool { (try? metadata(url).get()).map(StorageStamp.init) == stamp }
        var ready: [StorageCleanupItem] = [], staying: [String] = []
        for item in picked {
            if !isUnchanged(item.url, item.stamp) {
                staying.append("\(item.name) changed since the scan")
            } else if item.list == .apps, programs.isEmpty || isRunning(item.url, programs) {
                staying.append("\(item.name) is running")
            } else if item.list == .duplicates, !item.copies.contains(where: { !ids.contains($0.url.path) && isUnchanged($0.url, $0.stamp) }) {
                staying.append("\(item.name) has no other copy left")
            } else {
                ready.append(item)
            }
        }
        return (ready, staying)
    }
}
