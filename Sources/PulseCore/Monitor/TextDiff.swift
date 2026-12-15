import Foundation

/// Line- and word-level diffing (LCS based) for side-by-side change views.
public enum TextDiff {
    public enum Op: Equatable, Sendable {
        case same(String)
        case added(String)
        case removed(String)
    }

    /// Diffs two sequences of tokens. Common prefix/suffix are trimmed first so large pages stay fast.
    public static func diff(_ old: [String], _ new: [String]) -> [Op] {
        var prefix: [Op] = []
        var suffix: [Op] = []
        var a = old[...], b = new[...]
        while let x = a.first, let y = b.first, x == y { prefix.append(.same(x)); a = a.dropFirst(); b = b.dropFirst() }
        while let x = a.last, let y = b.last, x == y { suffix.insert(.same(x), at: 0); a = a.dropLast(); b = b.dropLast() }
        let A = Array(a), B = Array(b)
        let n = A.count, m = B.count
        var middle: [Op] = []
        if n == 0 { middle = B.map { .added($0) } }
        else if m == 0 { middle = A.map { .removed($0) } }
        else if n * m > 9_000_000 {
            // Too large for DP: fall back to set difference (order-preserving).
            let setA = Set(A), setB = Set(B)
            middle = A.filter { !setB.contains($0) }.map { .removed($0) } + B.map { setA.contains($0) ? .same($0) : .added($0) }
        } else {
            var lcs = [[Int32]](repeating: [Int32](repeating: 0, count: m + 1), count: n + 1)
            for i in stride(from: n - 1, through: 0, by: -1) {
                for j in stride(from: m - 1, through: 0, by: -1) {
                    lcs[i][j] = A[i] == B[j] ? lcs[i + 1][j + 1] + 1 : max(lcs[i + 1][j], lcs[i][j + 1])
                }
            }
            var i = 0, j = 0
            while i < n && j < m {
                if A[i] == B[j] { middle.append(.same(A[i])); i += 1; j += 1 }
                else if lcs[i + 1][j] >= lcs[i][j + 1] { middle.append(.removed(A[i])); i += 1 }
                else { middle.append(.added(B[j])); j += 1 }
            }
            while i < n { middle.append(.removed(A[i])); i += 1 }
            while j < m { middle.append(.added(B[j])); j += 1 }
        }
        return prefix + middle + suffix
    }

    public static func lineDiff(_ old: String, _ new: String) -> [Op] {
        diff(old.components(separatedBy: "\n"), new.components(separatedBy: "\n"))
    }

    /// Word-level diff for highlighting inside a changed line.
    public static func wordDiff(_ old: String, _ new: String) -> [Op] {
        diff(old.split(separator: " ").map(String.init), new.split(separator: " ").map(String.init))
    }

    /// Side-by-side rows: pairs removed/added runs so each row shows old ↔ new.
    public struct Row: Identifiable, Sendable {
        public let id: Int
        public let left: String?
        public let right: String?
        public let kind: Kind
        public enum Kind: Sendable { case same, changed, added, removed }
    }

    public static func sideBySide(_ ops: [Op], context: Int = 2) -> [Row] {
        var rows: [Row] = []
        var removedRun: [String] = []
        var addedRun: [String] = []
        var id = 0
        func flush() {
            let count = max(removedRun.count, addedRun.count)
            for k in 0..<count {
                let l = k < removedRun.count ? removedRun[k] : nil
                let r = k < addedRun.count ? addedRun[k] : nil
                let kind: Row.Kind = (l != nil && r != nil) ? .changed : (l != nil ? .removed : .added)
                rows.append(Row(id: id, left: l, right: r, kind: kind)); id += 1
            }
            removedRun = []; addedRun = []
        }
        for op in ops {
            switch op {
            case .removed(let s): removedRun.append(s)
            case .added(let s): addedRun.append(s)
            case .same(let s):
                flush()
                rows.append(Row(id: id, left: s, right: s, kind: .same)); id += 1
            }
        }
        flush()
        // Collapse unchanged stretches beyond `context` lines around changes.
        guard context >= 0 else { return rows }
        let changedIdx = rows.indices.filter { rows[$0].kind != .same }
        guard !changedIdx.isEmpty else { return [] }
        var keep = Set<Int>()
        for c in changedIdx { for k in max(0, c - context)...min(rows.count - 1, c + context) { keep.insert(k) } }
        var out: [Row] = []
        var lastKept = -1
        for (i, r) in rows.enumerated() where keep.contains(i) {
            if lastKept >= 0 && i > lastKept + 1 {
                out.append(Row(id: -i, left: "⋯", right: "⋯", kind: .same))
            }
            out.append(r)
            lastKept = i
        }
        return out
    }
}

/// Normalisation and significance scoring for monitored webpages.
public enum ChangeDetector {
    /// Lines matching these are treated as routine noise (timestamps, copyright, counters, session tokens).
    static let noisePatterns: [NSRegularExpression] = [
        #"(?i)^(last )?(updated|modified|reviewed|published)\b.{0,40}$"#,
        #"(?i)^©|copyright\s+(©\s*)?\d{4}"#,
        #"(?i)^.{0,30}\b\d{1,2}:\d{2}(:\d{2})?\s*(am|pm)?\s*([a-z]{2,4})?$"#,
        #"(?i)^(today is|current time|as of)\b"#,
        #"(?i)\b(views?|visitors?|likes?|shares?|comments?)\s*[:\-]?\s*\d+$"#,
        #"(?i)^(skip to (main )?content|toggle navigation|menu|search|log ?in|sign ?in|sign up|subscribe|cart \(\d+\))$"#,
        #"(?i)^(accept( all)? cookies|we use cookies.*|cookie (settings|policy).*)$"#,
        #"(?i)^(advertisement|sponsored( content)?)$"#,
        #"^\W*$"#,
    ].compactMap { try? NSRegularExpression(pattern: $0) }

    static let datePattern = try! NSRegularExpression(
        pattern: #"(?i)\b((jan|feb|mar|apr|may|jun|jul|aug|sep|sept|oct|nov|dec)[a-z]*\.?\s+\d{1,2},?\s+\d{4}|\d{1,2}/\d{1,2}/\d{2,4}|\d{4}-\d{2}-\d{2})\b"#)

    /// Keywords whose appearance in a changed line suggests a substantive update.
    static let substantiveTerms = ["require", "must", "deadline", "effective", "eligib", "fee", "certif", "standard", "policy", "exam",
                                   "application", "case log", "residency", "accredit", "bylaw", "resolution", "rule", "board",
                                   "scope", "medicare", "reimburse", "comment", "vote", "approved", "rescind", "amend", "new"]

    /// Visible text → normalised lines (boilerplate removed, noise dropped, dates masked for hashing stability).
    public static func normalize(html: String, extraIgnore: [String] = []) -> [String] {
        let extra = extraIgnore.compactMap { try? NSRegularExpression(pattern: $0, options: [.caseInsensitive]) }
        return HTMLText.lines(from: html, stripBoilerplate: true).compactMap { line -> String? in
            let ns = NSRange(line.startIndex..., in: line)
            if (noisePatterns + extra).contains(where: { $0.firstMatch(in: line, range: ns) != nil }) { return nil }
            if line.count < 2 { return nil }
            return line
        }
    }

    /// Hash ignores dates so that a page whose only change is a date stamp is not flagged.
    public static func stableHash(_ lines: [String]) -> String {
        let masked = lines.map { line -> String in
            datePattern.stringByReplacingMatches(in: line, range: NSRange(line.startIndex..., in: line), withTemplate: "<date>")
        }
        return Hashing.sha256(masked.joined(separator: "\n"))
    }

    public struct Assessment: Sendable {
        public var added: [String]
        public var removed: [String]
        public var significance: Double  // 0–1
        public var summary: String
    }

    public static func assess(old: [String], new: [String]) -> Assessment {
        let ops = TextDiff.diff(old, new)
        var added: [String] = [], removed: [String] = []
        for op in ops {
            if case .added(let s) = op { added.append(s) }
            if case .removed(let s) = op { removed.append(s) }
        }
        // Ignore pairs that differ only in dates.
        let maskedRemoved = Set(removed.map(mask))
        let maskedAdded = Set(added.map(mask))
        added = added.filter { !maskedRemoved.contains(mask($0)) }
        removed = removed.filter { !maskedAdded.contains(mask($0)) }

        let changedChars = (added + removed).reduce(0) { $0 + $1.count }
        let totalChars = max(1, new.reduce(0) { $0 + $1.count })
        let ratio = min(1, Double(changedChars) / Double(totalChars))
        let changedText = (added + removed).joined(separator: " ").lowercased()
        let termHits = substantiveTerms.filter { changedText.contains($0) }.count
        var sig = min(1, ratio * 2.5) * 0.5 + min(1, Double(termHits) / 5) * 0.4
        if changedChars > 400 { sig += 0.1 }
        if added.isEmpty && removed.isEmpty { sig = 0 }
        sig = min(1, sig)

        var parts: [String] = []
        if !added.isEmpty { parts.append("\(added.count) line(s) added") }
        if !removed.isEmpty { parts.append("\(removed.count) line(s) removed") }
        let preview = (added.first ?? removed.first).map { " — “\($0.truncated(140))”" } ?? ""
        return Assessment(added: added, removed: removed, significance: sig,
                          summary: (parts.isEmpty ? "Formatting-only change" : parts.joined(separator: ", ")) + preview)
    }

    static func mask(_ s: String) -> String {
        datePattern.stringByReplacingMatches(in: s, range: NSRange(s.startIndex..., in: s), withTemplate: "<date>")
    }
}
