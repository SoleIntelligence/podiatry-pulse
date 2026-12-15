import Foundation

/// Global search helpers built on SQLite FTS5.
public enum Search {
    /// Converts free text into a safe FTS5 query. Supports "quoted phrases", OR, and -exclusions; other words are prefix-matched.
    public static func ftsQuery(_ input: String) -> String {
        var parts: [String] = []
        var i = input.startIndex
        var token = ""
        func flush() {
            let t = token.trimmed
            token = ""
            guard !t.isEmpty else { return }
            if t.uppercased() == "OR" { parts.append("OR"); return }
            let negate = t.hasPrefix("-") && t.count > 1
            let word = (negate ? String(t.dropFirst()) : t)
                .components(separatedBy: CharacterSet.alphanumerics.inverted).filter { !$0.isEmpty }
            guard !word.isEmpty else { return }
            let term = word.count == 1 ? "\"\(word[0])\"*" : "\"\(word.joined(separator: " "))\""
            parts.append(negate ? "NOT \(term)" : term)
        }
        while i < input.endIndex {
            let ch = input[i]
            if ch == "\"" {
                flush()
                if let close = input[input.index(after: i)...].firstIndex(of: "\"") {
                    let phrase = input[input.index(after: i)..<close].replacingOccurrences(of: "\"", with: "").trimmed
                    if !phrase.isEmpty { parts.append("\"\(phrase)\"") }
                    i = input.index(after: close)
                    continue
                }
            } else if ch.isWhitespace {
                flush()
            } else {
                token.append(ch)
            }
            i = input.index(after: i)
        }
        flush()
        // FTS5 cannot start with NOT or OR, nor end with OR: put positives first, exclusions last.
        var positive = parts.filter { !$0.hasPrefix("NOT ") }
        let negative = parts.filter { $0.hasPrefix("NOT ") }
        while positive.first == "OR" { positive.removeFirst() }
        while positive.last == "OR" { positive.removeLast() }
        if positive.isEmpty { return "\"\"" }
        parts = positive + negative
        return parts.joined(separator: " ")
    }
}
