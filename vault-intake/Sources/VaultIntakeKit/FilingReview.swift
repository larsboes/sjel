import Foundation

public struct IntakePage: Sendable, Identifiable {
    public enum Source: String, Sendable {
        case embedded = "Embedded text"
        case vision = "Apple Vision OCR"
        case unreadable = "No readable text"
    }

    public let id: Int
    public let text: String
    public let source: Source
}

public struct ProposedCut: Sendable, Identifiable {
    public let id: Int  // After this physical page (one-based).
    public let reason: String
}

public struct FilingHint: Sendable {
    public let destination: String
    public let page: Int
    public let excerpt: String
}

public enum FilingReview {
    /// Areas whose original documents are in `~/Documents`, outside the vault. Their notes stay in the vault.
    public static let documentAreas: Set<String> = ["Contracts", "Education", "Finance", "Health", "Housing", "Travel"]

    /// The folder for an original document of an area.
    public static func folder(forArea area: String) -> String {
        documentAreas.contains(area) ? "~/Documents/\(area)" : "Areas/\(area)"
    }

    // Printed numbering belongs to the input. Never infer a cut from low OCR confidence.
    private static func printedPage(_ page: IntakePage) -> (Int, Int?, String)? {
        let pageMarker = /(?i)^\s*(?:page|seite)\s+(\d+)(?:\s*(?:of|von|\/)\s*(\d+))?\s*$/
        let matches = page.text.split(whereSeparator: \.isNewline).compactMap { line -> (Int, Int?, String)? in
            guard let match = line.wholeMatch(of: pageMarker), let number = Int(match.1) else { return nil }
            return (number, match.2.flatMap { Int($0) }, line.trimmingCharacters(in: .whitespaces))
        }
        return matches.count == 1 ? matches.first : nil
    }

    public static func cuts(in pages: [IntakePage]) -> [ProposedCut] {
        zip(pages, pages.dropFirst()).compactMap { left, right in
            guard let (previous, total, previousLine) = printedPage(left),
                  let (next, _, nextLine) = printedPage(right), next == 1,
                  total.map({ $0 == previous && previous > 0 }) ?? (previous > 1) else { return nil }
            return ProposedCut(id: left.id, reason: "Printed numbering restarts: “\(previousLine)” → “\(nextLine)”.")
        }
    }

    // The legacy batch sorter shares the vocabulary but also uses filenames and Sjel categories.
    // Here each proposal must be explainable from the selected part's actual pages alone.
    private static let vocabulary: [String: [String]] = {
        guard let url = Bundle.module.url(forResource: "FilingKeywords", withExtension: "json"),
              let bytes = try? Data(contentsOf: url),
              let raw = try? JSONDecoder().decode([String: String].self, from: bytes) else { return [:] }
        return raw.mapValues { $0.split(separator: " ").filter { $0.count >= 4 }.map(String.init) }
    }()

    public static func hint(for pages: ArraySlice<IntakePage>) -> FilingHint? {
        let lines = pages.flatMap { page in
            page.text.split(whereSeparator: \.isNewline).map { (page.id, String($0)) }
        }
        let normalized = lines.map { _, text in
            let line = text.lowercased()
            return (line, Set(line.split { !$0.isLetter && !$0.isNumber }.map(String.init)))
        }
        let ranks = vocabulary.compactMap { area, words -> (String, Int, Int)? in
            var found = Set<String>()
            var strongestLine = 0
            var strongestCount = 0
            for (index, (line, tokens)) in normalized.enumerated() {
                let matched = words.filter { word in tokens.contains(word) || (word.count >= 6 && line.contains(word)) }
                found.formUnion(matched)
                if matched.count > strongestCount {
                    strongestCount = matched.count
                    strongestLine = index
                }
            }
            return found.isEmpty ? nil : (area, found.count, strongestLine)
        }.sorted { $0.1 > $1.1 }
        guard let (area, hits, index) = ranks.first, hits >= 2,
              hits > (ranks.dropFirst().first?.1 ?? 0) else { return nil }
        let destination = switch area {
        case "Library": "Library (choose a topic)"
        case "Identity": "Identity (handle privately)"
        default: folder(forArea: area)
        }
        return FilingHint(destination: destination, page: lines[index].0, excerpt: String(lines[index].1.prefix(170)))
    }

    public static func parts(pageCount: Int, cuts: Set<Int>) -> [ClosedRange<Int>]? {
        guard pageCount > 0, cuts.allSatisfy({ (1..<pageCount).contains($0) }) else { return nil }
        let edges = [0] + cuts.sorted() + [pageCount]
        return zip(edges, edges.dropFirst()).map { ($0 + 1)...$1 }
    }
}
