import Foundation

extension PDFReading {
    public var markdown: String {
        var sections = ["# " + Self.literal(source.deletingPathExtension().lastPathComponent)]
        for page in pages {
            sections.append("## [Page \(page.number)](<\(source.absoluteString)#page=\(page.number)>)")
            for warning in page.warnings { sections.append("> **Review:** \(warning)") }
            for block in page.blocks {
                if block.unassignedTableLine == true {
                    sections.append("> **Unassigned PDF line:** " + Self.literal(block.text))
                    continue
                }
                switch block.kind {
                case .heading: sections.append("### " + Self.literal(block.text))
                case .paragraph: sections.append(Self.literal(block.text))
                case .table:
                    let width = block.rows.map(\.count).max() ?? 0
                    guard width > 0 else { continue }
                    var reviews: [String] = []
                    var rows = block.rows.enumerated().map { r, row in
                        var cells = row.map(Self.literal)
                        for c in row.indices {
                            guard let cell = block.cells?[r][c] else { continue }
                            if cell.status == .typography { cells[c] = Self.literal(cell.embeddedText) }
                            guard cell.status == .conflict else { continue }
                            let label = "R\(r + 1)C\(c + 1)"
                            let ocr = cells[c].isEmpty ? "*(empty)*" : cells[c]
                            let pdf = Self.literal(cell.embeddedText)
                            reviews.append("> **\(label)**\n>\n> **PDF:** \(pdf)\n>\n> **OCR:** \(ocr)")
                            cells[c] = "**Review \(label)**"
                        }
                        cells += Array(repeating: "", count: width - row.count)
                        return "| " + cells.joined(separator: " | ") + " |"
                    }
                    rows.insert("|" + String(repeating: " --- |", count: width), at: 1)
                    sections.append(rows.joined(separator: "\n"))
                    sections += reviews
                }
            }
        }
        return sections.joined(separator: "\n\n") + "\n"
    }

    // Treat source text as text, not Markdown links, HTML, embeds or executable code blocks.
    static func literal(_ input: String) -> String {
        let cleaned = input.components(separatedBy: .controlCharacters).joined(separator: " ")
            .trimmingCharacters(in: .whitespacesAndNewlines)
        var output = ""
        for char in cleaned {
            switch char {
            case "&": output += "&amp;"
            case "<": output += "&lt;"
            case ">": output += "&gt;"
            case "\\", "|", "[", "]", "*", "_", "#", "~", "$", "`", "=":
                output += "\\" + String(char)
            default: output.append(char)
            }
        }
        if let first = output.first, "-+".contains(first) { output = "\\" + output }
        return output
    }
}
