import Foundation

extension PDFReading {
    struct Cell: Encodable, Sendable {
        enum Status: String, Encodable { case ocrOnly, agreement, typography, conflict }

        struct NativeLine: Encodable, Sendable {
            let index: Int
            let bounds: CGRect
            let text: String
        }

        let bounds: CGRect
        var spansCells = false
        var native: [NativeLine] = []
        var status = Status.ocrOnly

        var embeddedText: String { native.map(\.text).joined(separator: " ") }

        mutating func compare(with ocr: String) {
            guard !native.isEmpty else { return }
            native.sort {
                if $0.bounds.midY != $1.bounds.midY { return $0.bounds.midY > $1.bounds.midY }
                return $0.bounds.minX < $1.bounds.minX
            }
            func joined(_ text: String) -> String {
                text.split(whereSeparator: \.isWhitespace).joined(separator: " ")
            }
            let pdf = joined(embeddedText)
            let vision = joined(ocr)
            if pdf.utf8.elementsEqual(vision.utf8) {
                status = .agreement
            } else {
                status = Self.onlyWordApostrophes(pdf, vision) ? .typography : .conflict
            }
        }

        private static func onlyWordApostrophes(_ pdf: String, _ ocr: String) -> Bool {
            let left = Array(pdf.unicodeScalars), right = Array(ocr.unicodeScalars)
            guard left.count == right.count else { return false }
            for i in left.indices where left[i] != right[i] {
                guard (left[i] == "’" && right[i] == "'") || (left[i] == "'" && right[i] == "’"),
                      i > 0, i + 1 < left.count,
                      Character(left[i - 1]).isLetter, Character(left[i + 1]).isLetter else { return false }
            }
            return true
        }
    }
}

extension PDFReading.Block {
    func uniqueCell(containing box: CGRect) -> (Int, Int)? {
        guard let cells else { return nil }
        var match: (Int, Int)?
        for (row, values) in cells.enumerated() {
            for (column, cell) in values.enumerated() where !cell.bounds.intersection(box).isEmpty {
                guard match == nil, !cell.spansCells, cell.bounds.contains(box) else { return nil }
                match = (row, column)
            }
        }
        return match
    }
}

extension PDFReading.Page {
    // Match complete lines before paragraph grouping. A substring in another row is not evidence.
    mutating func reconcileTables() {
        let tables = blocks.indices.filter { blocks[$0].kind == .table }
        guard !tables.isEmpty else { return }
        var assigned = IndexSet()
        var ambiguous = false
        for index in blocks.indices where blocks[index].method == .embedded {
            guard let box = blocks[index].bounds, !box.isEmpty else { continue }
            let candidates = tables.filter { blocks[$0].bounds?.intersects(box) == true }
            guard !candidates.isEmpty else { continue }
            if candidates.count == 1, let table = candidates.first,
               let (row, column) = blocks[table].uniqueCell(containing: box) {
                let line = PDFReading.Cell.NativeLine(index: index, bounds: box, text: blocks[index].text)
                blocks[table].cells?[row][column].native.append(line)
                assigned.insert(index)
                continue
            }
            blocks[index].unassignedTableLine = true
            ambiguous = true
        }
        var conflicts = 0
        for table in tables {
            guard var cells = blocks[table].cells else { continue }
            for row in cells.indices {
                for column in cells[row].indices {
                    cells[row][column].compare(with: blocks[table].rows[row][column])
                    if cells[row][column].status == .conflict { conflicts += 1 }
                }
            }
            blocks[table].cells = cells
        }
        for index in assigned.reversed() { blocks.remove(at: index) }
        if ambiguous { warnings.append("Some PDF lines overlap a table without fitting one cell. Check for repetition.") }
        if conflicts > 0 {
            let count = conflicts == 1 ? "one cell" : "\(conflicts) cells"
            warnings.append("PDF and OCR disagree in \(count). Compare both readings with the original.")
        }
    }
}
