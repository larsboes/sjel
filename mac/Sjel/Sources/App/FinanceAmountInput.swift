import Foundation

/// Turns a typed German or English number into the text that the finance command takes, such as "1234.56".
/// It works on the text only, so no binary number touches the money.
enum FinanceAmountInput {
    struct Invalid: Error, Equatable { let message: String }

    /// `places` is the highest count of decimals. A minus is refused unless `signed`.
    static func parse(_ typed: String, places: Int = 2, signed: Bool = false) -> Result<String, Invalid> {
        var text = typed.trimmingCharacters(in: .whitespacesAndNewlines)
        for unit in ["€", "EUR", "%"] {
            if text.hasPrefix(unit) { text.removeFirst(unit.count) } else if text.hasSuffix(unit) { text.removeLast(unit.count) }
        }
        text = text.trimmingCharacters(in: .whitespaces)
        guard !text.isEmpty else { return .failure(.init(message: "Enter a number.")) }

        var isNegative = false
        if let sign = text.first, "-−+".contains(sign) {
            isNegative = sign != "+"
            text = text.dropFirst().trimmingCharacters(in: .whitespaces)
        }
        if isNegative, !signed { return .failure(.init(message: "Enter the number without a minus.")) }

        let unreadable = Invalid(message: "“\(typed)” is not a number. Write it like 1234.56 or 1234,56.")
        text = String(text.map { $0.isWhitespace ? " " : $0 })
        guard text.allSatisfy({ isDigit($0) || ".,".contains($0) || $0 == " " }) else { return .failure(unreadable) }

        let marks = text.filter { ".,".contains($0) }
        var whole = text, decimals = "", grouping: Character?
        if let last = marks.last {
            let kinds = Set(marks), count = marks.count { $0 == last }
            if kinds.count == 2 || count == 1 {
                // The last mark starts the decimals. Another mark before it groups thousands.
                guard count == 1, let cut = text.lastIndex(of: last) else { return .failure(unreadable) }
                whole = String(text[..<cut])
                decimals = String(text[text.index(after: cut)...])
                grouping = kinds.first { $0 != last }
                guard !decimals.isEmpty, decimals.allSatisfy(isDigit) else { return .failure(unreadable) }
                if kinds.count == 1, decimals.count == 3, (1...3).contains(whole.count), whole.first != "0", whole.allSatisfy(isDigit) {
                    let fraction = places > 3 ? ", or \(whole)\(last)\(decimals)0 for a fraction" : ""
                    return .failure(.init(message: "“\(typed)” has two readings. Write \(whole)\(decimals) for thousands\(fraction)."))
                }
            } else {
                grouping = last
            }
        }
        if whole.contains(" ") {
            guard grouping == nil else { return .failure(unreadable) }
            grouping = " "
        }
        if let grouping {
            let groups = whole.split(separator: grouping, omittingEmptySubsequences: false)
            guard groups.count > 1, (1...3).contains(groups[0].count), groups.dropFirst().allSatisfy({ $0.count == 3 }) else { return .failure(unreadable) }
            whole = groups.joined()
        }
        guard !whole.isEmpty, whole.allSatisfy(isDigit) else { return .failure(unreadable) }

        while decimals.count > places, decimals.last == "0" { decimals.removeLast() }
        guard decimals.count <= places else { return .failure(.init(message: "Use at most \(places) decimals.")) }
        whole = String(whole.drop { $0 == "0" })
        if whole.isEmpty { whole = "0" }
        guard whole.count <= 12 else { return .failure(.init(message: "This number is too large.")) }
        let number = decimals.isEmpty ? whole : "\(whole).\(decimals)"
        return .success(isNegative ? negated(number) : number)
    }

    /// The amount owed as a balance, and back. Zero has no sign.
    static func negated(_ amount: String) -> String {
        if amount.hasPrefix("-") { return String(amount.dropFirst()) }
        return amount.contains { $0 != "0" && $0 != "." } ? "-\(amount)" : amount
    }

    private static func isDigit(_ character: Character) -> Bool { ("0"..."9").contains(character) && character.isASCII }
}
