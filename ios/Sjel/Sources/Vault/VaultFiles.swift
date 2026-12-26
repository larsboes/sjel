import Foundation
import SjelKit

/// Coordinated writes into the vault at `root`. It has no state, so a save can run off the main actor.
struct VaultFiles: Sendable {
    let root: URL

    func withAccess<T>(_ body: (URL) throws -> T) throws -> T { try Vault.withAccess(root: root, body) }

    func noteExists(_ note: String) -> Bool {
        (try? withAccess { FileManager.default.fileExists(atPath: $0.appendingPathComponent(note).path) }) ?? false
    }

    /// Copies `files` (name and temporary file) into `folder`. A file with the same name is replaced, and stays as it was
    /// if the copy fails. Use it only for a folder that the caller made. Otherwise use `storeNew`.
    func store(_ files: [(String, URL)], in folder: String) throws {
        try withAccess { root in
            let dir = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            for (name, source) in files {
                try Self.coordinatedWrite(to: dir.appendingPathComponent(name)) { target in
                    guard FileManager.default.fileExists(atPath: target.path) else { return try Self.copyNew(source, to: target) }
                    let staging = try FileManager.default.url(
                        for: .itemReplacementDirectory, in: .userDomainMask, appropriateFor: target, create: true)
                    defer { try? FileManager.default.removeItem(at: staging) }
                    let copy = staging.appendingPathComponent(name)
                    try FileManager.default.copyItem(at: source, to: copy)
                    _ = try FileManager.default.replaceItemAt(target, withItemAt: copy)
                }
            }
        }
    }

    /// Copies `source` into `folder` under `name`, or under a numbered name if that file exists. Returns the name used.
    /// With `reusingSame`, a file with the same content counts as stored, so a repeated save makes no second copy.
    /// Do not undo such a save with `removeStored`, because the file can be older than the save.
    func storeNew(_ source: URL, named name: String, in folder: String, reusingSame: Bool = false) throws -> String {
        try withAccess { root in
            let dir = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
            let base = (name as NSString).deletingPathExtension, ext = (name as NSString).pathExtension
            for number in 1...999 {
                let candidate = number == 1 ? name : "\(base) \(number)" + (ext.isEmpty ? "" : ".\(ext)")
                do {
                    try Self.coordinatedWrite(to: dir.appendingPathComponent(candidate)) { try Self.copyNew(source, to: $0) }
                    return candidate
                } catch CocoaError.fileWriteFileExists {
                    if reusingSame, FileManager.default.contentsEqual(atPath: source.path, andPath: dir.appendingPathComponent(candidate).path) {
                        return candidate
                    }
                }
            }
            throw ScanError("There are too many files named \(name) in \(folder).")
        }
    }

    /// Makes a folder in `folder` named after the minute, or after the next free minute. Returns its name.
    func makeScanFolder(in folder: String, date: Date = .now) throws -> String {
        try withAccess { root in
            let scans = root.appendingPathComponent(folder, isDirectory: true)
            try FileManager.default.createDirectory(at: scans, withIntermediateDirectories: true)
            for minute in 0..<60 {
                let stamp = scanStamp(date.addingTimeInterval(Double(minute) * 60))
                do {
                    try FileManager.default.createDirectory(at: scans.appendingPathComponent(stamp), withIntermediateDirectories: false)
                    return stamp
                } catch CocoaError.fileWriteFileExists {}
            }
            throw ScanError("There are too many scans of this time in \(folder).")
        }
    }

    /// Copies to a name that must be free. Throws `fileWriteFileExists` if it is not, and leaves no partial file.
    static func copyNew(_ source: URL, to target: URL) throws {
        do {
            try FileManager.default.copyItem(at: source, to: target)
        } catch CocoaError.fileWriteFileExists {
            throw CocoaError(.fileWriteFileExists)
        } catch {
            try? FileManager.default.removeItem(at: target)
            throw error
        }
    }

    /// Removes a file that the caller just stored, to undo a save that failed later.
    func removeStored(_ file: String) {
        try? withAccess { root in
            try Self.coordinatedWrite(to: root.appendingPathComponent(file), options: .forDeleting) {
                try FileManager.default.removeItem(at: $0)
            }
        }
    }

    /// Write a new note. Throws if the note already exists, so an existing note is never replaced.
    func createNote(_ note: String, text: String) throws {
        try withAccess { root in
            let draft = FileManager.default.temporaryDirectory.appendingPathComponent("\(UUID().uuidString).md")
            defer { try? FileManager.default.removeItem(at: draft) }
            try text.write(to: draft, atomically: true, encoding: .utf8)
            do {
                try Self.coordinatedWrite(to: root.appendingPathComponent(note)) { try Self.copyNew(draft, to: $0) }
            } catch CocoaError.fileWriteFileExists {
                throw ScanError("\(note) already exists.")
            }
        }
    }

    /// Appends `block` to the end of a note. Throws if the note is missing or cannot be read, and leaves it as it is.
    func appendBlock(_ block: String, toNote note: String) throws {
        try withAccess { root in
            try Self.coordinatedWrite(to: root.appendingPathComponent(note)) { target in
                let existing = try String(contentsOf: target, encoding: .utf8)
                try (existing + (existing.hasSuffix("\n") ? "\n" : "\n\n") + block + "\n").write(to: target, atomically: true, encoding: .utf8)
            }
        }
    }

    /// Append lines to sections of a note in one write. Throws if the note is missing.
    func appendLines(_ lines: [(line: String, section: String)], toNote note: String) throws {
        try withAccess { root in
            try Self.coordinatedWrite(to: root.appendingPathComponent(note)) { target in
                let text = try String(contentsOf: target, encoding: .utf8)
                try lines.reduce(text) { VaultCapture.appending($1.line, section: $1.section, to: $0) }
                    .write(to: target, atomically: true, encoding: .utf8)
            }
        }
    }

    static func coordinatedWrite(to url: URL, options: NSFileCoordinator.WritingOptions = .forReplacing,
                                 _ body: (URL) throws -> Void) throws {
        var coordError: NSError?
        var bodyError: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: options, error: &coordError) { target in
            do { try body(target) } catch { bodyError = error }
        }
        if let error = coordError ?? bodyError { throw error }
    }
}
