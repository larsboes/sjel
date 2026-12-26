import Foundation

/// A TOML value that HomelabKit reads and writes: strings, integers, booleans, one-line arrays and
/// inline tables. Other types fail with `TOMLEditError.unsupported`.
public enum TOMLValue: Equatable, Sendable {
    public struct Entry: Equatable, Sendable {
        public var key: String
        public var value: TOMLValue
        public init(_ key: String, _ value: TOMLValue) {
            self.key = key
            self.value = value
        }
    }

    case string(String)
    case integer(Int)
    case bool(Bool)
    case array([TOMLValue])
    /// An inline table. The order of its entries is kept.
    case table([Entry])

    public var string: String? { if case .string(let value) = self { value } else { nil } }
    public var integer: Int? { if case .integer(let value) = self { value } else { nil } }
    public var bool: Bool? { if case .bool(let value) = self { value } else { nil } }
    public var array: [TOMLValue]? { if case .array(let value) = self { value } else { nil } }
    public var table: [Entry]? { if case .table(let value) = self { value } else { nil } }

    /// One line of TOML. Keys of inline tables are always quoted, as in `nodes.toml`.
    public var rendered: String {
        switch self {
        case .string(let value): Self.quote(value)
        case .integer(let value): String(value)
        case .bool(let value): value ? "true" : "false"
        case .array(let values): "[" + values.map(\.rendered).joined(separator: ", ") + "]"
        case .table(let entries):
            entries.isEmpty ? "{}" : "{ " + entries.map { "\(Self.quote($0.key)) = \($0.value.rendered)" }.joined(separator: ", ") + " }"
        }
    }

    static func quote(_ text: String) -> String {
        var out = "\""
        for scalar in text.unicodeScalars {
            switch scalar {
            case "\"": out += "\\\""
            case "\\": out += "\\\\"
            case "\n": out += "\\n"
            case "\t": out += "\\t"
            case "\r": out += "\\r"
            default:
                if scalar.value < 0x20 || scalar.value == 0x7F {
                    out += String(format: "\\u%04X", scalar.value)
                } else {
                    out.unicodeScalars.append(scalar)
                }
            }
        }
        return out + "\""
    }
}

public enum TOMLEditError: Error, Equatable, LocalizedError {
    case noTable(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .noTable(let table): "nodes.toml has no table [\(table)]."
        case .unsupported(let detail): "nodes.toml has a value HomelabKit cannot edit: \(detail)."
        }
    }
}

/// Edits single keys in a TOML file and keeps everything else as it was: comments, order,
/// alignment and blank lines. It is not a full TOML parser. It finds a `[table]` header and a
/// `key = value` line in that table, and rewrites only the value on that line.
public struct TOMLDocument: Equatable, Sendable {
    public private(set) var text: String

    public init(_ text: String) {
        self.text = text
    }

    private var lines: [Substring] { text.split(separator: "\n", omittingEmptySubsequences: false) }

    /// The names of all `[table]` headers, in order.
    public var tables: [String] { lines.compactMap(Self.headerName) }

    /// The value of `key` in `[table]`, or nil when the key is missing.
    public func value(_ key: String, in table: String) throws -> TOMLValue? {
        let lines = self.lines
        guard let range = Self.tableRange(table, in: lines) else { throw TOMLEditError.noTable(table) }
        guard let found = Self.find(key, in: lines, range: range) else { return nil }
        return try Self.parse(found.value)
    }

    /// Replaces the value of `key` in `[table]`, or adds `key = value` after the table's last line.
    public mutating func set(_ key: String, to value: TOMLValue, in table: String) throws {
        let substrings = self.lines
        var lines = substrings.map(String.init)
        guard let range = Self.tableRange(table, in: substrings) else { throw TOMLEditError.noTable(table) }
        if let found = Self.find(key, in: substrings, range: range) {
            let line = substrings[found.line]
            var updated = String(line[..<found.valueStart]) + value.rendered
            if let comment = found.comment {
                let column = line.distance(from: line.startIndex, to: comment)
                let originalGap = line.distance(from: found.valueEnd, to: comment)
                // A comment that hugs its value keeps its gap. An aligned comment keeps its column.
                let gap = originalGap <= 2 ? max(originalGap, 1) : max(column - updated.count, 2)
                updated += String(repeating: " ", count: gap) + line[comment...]
            }
            lines[found.line] = updated
        } else {
            let last = range.last { !substrings[$0].trimmingCharacters(in: .whitespaces).isEmpty } ?? (range.lowerBound - 1)
            lines.insert("\(key) = \(value.rendered)", at: last + 1)
        }
        text = lines.joined(separator: "\n")
    }

    /// The lines after the `[table]` header, up to the next header.
    static func tableRange(_ table: String, in lines: [Substring]) -> Range<Int>? {
        guard let header = lines.firstIndex(where: { headerName($0) == table }) else { return nil }
        let end = lines[(header + 1)...].firstIndex { headerName($0) != nil } ?? lines.count
        return (header + 1)..<end
    }

    static func headerName(_ line: Substring) -> String? {
        let code = line.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false)[0]
            .trimmingCharacters(in: .whitespaces)
        guard code.hasPrefix("["), code.hasSuffix("]"), !code.hasPrefix("[[") else { return nil }
        return code.dropFirst().dropLast().trimmingCharacters(in: .whitespaces)
    }

    struct Found {
        var line: Int
        var value: Substring
        var valueStart: String.Index
        var valueEnd: String.Index
        var comment: String.Index?
    }

    static func find(_ key: String, in lines: [Substring], range: Range<Int>) -> Found? {
        for index in range {
            let line = lines[index]
            let trimmed = line.drop { $0 == " " || $0 == "\t" }
            guard trimmed.hasPrefix(key) else { continue }
            let afterKey = trimmed.dropFirst(key.count).drop { $0 == " " || $0 == "\t" }
            guard afterKey.first == "=" else { continue }
            let valueStart = afterKey.dropFirst().drop { $0 == " " || $0 == "\t" }.startIndex
            let (end, comment) = scanValue(line, from: valueStart)
            var valueEnd = end
            while valueEnd > valueStart, line[line.index(before: valueEnd)].isWhitespace {
                valueEnd = line.index(before: valueEnd)
            }
            return Found(line: index, value: line[valueStart..<valueEnd], valueStart: valueStart, valueEnd: valueEnd, comment: comment)
        }
        return nil
    }

    /// The end of the value and the start of a trailing comment, if any. A `#` inside a string is text.
    static func scanValue(_ line: Substring, from start: String.Index) -> (String.Index, String.Index?) {
        var quote: Character?
        var escaped = false
        var index = start
        while index < line.endIndex {
            let char = line[index]
            if let open = quote {
                if escaped { escaped = false }
                else if char == "\\" && open == "\"" { escaped = true }
                else if char == open { quote = nil }
            } else if char == "\"" || char == "'" {
                quote = char
            } else if char == "#" {
                return (index, index)
            }
            index = line.index(after: index)
        }
        return (line.endIndex, nil)
    }

    // MARK: Values

    static func parse(_ text: Substring) throws -> TOMLValue {
        var parser = ValueParser(text: Array(text))
        let value = try parser.value()
        parser.skipSpace()
        guard parser.atEnd else { throw TOMLEditError.unsupported(String(text)) }
        return value
    }

    struct ValueParser {
        let text: [Character]
        var index = 0

        var atEnd: Bool { index >= text.count }
        var current: Character? { atEnd ? nil : text[index] }

        mutating func skipSpace() {
            while let char = current, char == " " || char == "\t" { index += 1 }
        }

        mutating func expect(_ char: Character) throws {
            skipSpace()
            guard current == char else { throw unsupported() }
            index += 1
        }

        func unsupported() -> TOMLEditError { .unsupported(String(text)) }

        mutating func value() throws -> TOMLValue {
            skipSpace()
            switch current {
            case "\"": return .string(try basicString())
            case "'": return .string(try literalString())
            case "[":
                index += 1
                var values: [TOMLValue] = []
                while true {
                    skipSpace()
                    if current == "]" { index += 1; return .array(values) }
                    values.append(try value())
                    skipSpace()
                    if current == "," { index += 1 } else { try expect("]"); return .array(values) }
                }
            case "{":
                index += 1
                var entries: [TOMLValue.Entry] = []
                while true {
                    skipSpace()
                    if current == "}" { index += 1; return .table(entries) }
                    let key = try self.key()
                    try expect("=")
                    entries.append(.init(key, try value()))
                    skipSpace()
                    if current == "," { index += 1 } else { try expect("}"); return .table(entries) }
                }
            default:
                var word = ""
                while let char = current, char.isLetter || char.isNumber || "+-_".contains(char) {
                    word.append(char)
                    index += 1
                }
                if word == "true" { return .bool(true) }
                if word == "false" { return .bool(false) }
                if let number = Int(word.replacingOccurrences(of: "_", with: "")) { return .integer(number) }
                throw unsupported()
            }
        }

        mutating func key() throws -> String {
            skipSpace()
            if current == "\"" { return try basicString() }
            if current == "'" { return try literalString() }
            var key = ""
            while let char = current, char.isASCII && (char.isLetter || char.isNumber || char == "_" || char == "-") {
                key.append(char)
                index += 1
            }
            guard !key.isEmpty else { throw unsupported() }
            return key
        }

        mutating func literalString() throws -> String {
            index += 1
            var out = ""
            while let char = current, char != "'" {
                out.append(char)
                index += 1
            }
            try expect("'")
            return out
        }

        mutating func basicString() throws -> String {
            index += 1
            var out = ""
            while let char = current {
                index += 1
                switch char {
                case "\"": return out
                case "\\":
                    guard let next = current else { throw unsupported() }
                    index += 1
                    switch next {
                    case "\"": out.append("\"")
                    case "\\": out.append("\\")
                    case "n": out.append("\n")
                    case "t": out.append("\t")
                    case "r": out.append("\r")
                    case "u":
                        guard index + 4 <= text.count,
                              let code = UInt32(String(text[index..<(index + 4)]), radix: 16),
                              let scalar = Unicode.Scalar(code) else { throw unsupported() }
                        out.unicodeScalars.append(scalar)
                        index += 4
                    default: throw unsupported()
                    }
                default: out.append(char)
                }
            }
            throw unsupported()
        }
    }
}
