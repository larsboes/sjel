import Foundation

public enum Frontmatter {
    /// Top-level `key: value` pairs of a note's YAML frontmatter. A double-quoted value loses its quotes and escapes.
    /// Lists, nested values and quoted values that do not decode come back as their raw text.
    public static func fields(_ text: String) -> [String: String]? {
        guard let head = split(text)?.head else { return nil }
        var fields: [String: String] = [:]
        for line in head.split(separator: "\n", omittingEmptySubsequences: false) {
            guard let colon = line.firstIndex(of: ":"), !line.hasPrefix(" "), !line.hasPrefix("-") else { continue }
            let key = String(line[..<colon])
            fields[key] = unquoted(line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces))
        }
        return fields
    }

    /// Sets or removes top-level keys. Other lines and the body stay byte for byte.
    /// `quote: false` writes the value as Obsidian does for plain scalars (`status: done`, `due: 2026-12-20`);
    /// an empty value then leaves the key with no value.
    public static func setting(_ changes: [String: String?], in text: String, quote: Bool = true) -> String? {
        guard let (head, body) = split(text) else { return nil }
        var lines = head.isEmpty ? [] : head.split(separator: "\n", omittingEmptySubsequences: false).map(String.init)
        func line(_ key: String, _ value: String) -> String {
            quote ? "\(key): \(quoted(value))" : value.isEmpty ? "\(key):" : "\(key): \(value)"
        }
        for (key, value) in changes.sorted(by: { $0.key < $1.key }) {
            let index = lines.firstIndex { $0.hasPrefix(key + ":") }
            switch (index, value) {
            case let (index?, value?): lines[index] = line(key, value)
            case let (index?, nil): lines.remove(at: index)
            case let (nil, value?): lines.append(line(key, value))
            case (nil, nil): break
            }
        }
        return "---\n" + lines.joined(separator: "\n") + "\n---\n" + body
    }

    /// A YAML double-quoted scalar on one line. Line breaks and control characters become escapes, because a raw one breaks the note.
    static func quoted(_ value: String) -> String {
        var result = "\""
        for scalar in value.unicodeScalars {
            switch scalar {
            case "\\": result += "\\\\"
            case "\"": result += "\\\""
            case "\n": result += "\\n"
            case _ where [.control, .lineSeparator, .paragraphSeparator].contains(scalar.properties.generalCategory):
                result += String(format: "\\u%04X", scalar.value)
            default: result.unicodeScalars.append(scalar)
            }
        }
        return result + "\""
    }

    /// Reverses `quoted`. JSON reads the same escapes; a value it rejects, from an older writer, only loses its quotes.
    private static func unquoted(_ value: String) -> String {
        guard value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") else { return value }
        if value.contains("\\"), let decoded = try? JSONDecoder().decode(String.self, from: Data(value.utf8)) { return decoded }
        return String(value.dropFirst().dropLast())
    }

    private static func split(_ text: String) -> (head: String, body: String)? {
        guard text.hasPrefix("---\n"), let end = text.range(of: "\n---\n", range: text.index(text.startIndex, offsetBy: 3)..<text.endIndex)
        else { return nil }
        // Empty frontmatter has one line break between its markers, so the end starts before the head does.
        let start = text.index(text.startIndex, offsetBy: 4)
        return (end.lowerBound < start ? "" : String(text[start..<end.lowerBound]), String(text[end.upperBound...]))
    }
}
