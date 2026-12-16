import Foundation

/// Builds the weekly intelligence digest as Markdown with numbered source references.
public struct DigestBuilder: Sendable {
    let store: Store
    let ai: AIClient?

    public init(store: Store, ai: AIClient?) {
        self.store = store; self.ai = ai
    }

    public struct Result: Sendable {
        public var markdown: String
        public var usedAI: Bool
        public var weekStart: Date
        public var weekEnd: Date
    }

    public func build(weekEnding end: Date = Date()) async -> Result {
        let start = end.daysAgo(7)
        var q = ArticleQuery()
        q.since = start
        q.until = end
        q.limit = 2000
        q.sort = .relevance
        let all = store.articles(q).filter { !$0.isLateDiscovery }
        var refs: [Article] = []
        func ref(_ a: Article) -> Int {
            if let i = refs.firstIndex(where: { $0.id == a.id }) { return i + 1 }
            refs.append(a); return refs.count
        }
        func line(_ a: Article, note: String? = nil) -> String {
            let n = ref(a)
            let date = a.publishedAt.map { Formatters.shortDate.string(from: $0) } ?? "date n/a"
            let summary = a.displaySummary.collapsedWhitespace.truncated(320)
            var s = "- **\(a.title.trimmed)** — \(a.sourceName), \(date). \(summary) [\(n)]"
            if let img = a.imageURL, img.hasPrefix("https://") { s += "\n  ![](\(img))" }
            if let why = a.ai?.whyItMatters, !why.isEmpty { s += "\n  - *Why it matters (AI interpretation):* \(why.collapsedWhitespace)" }
            if let note { s += "\n  - \(note)" }
            return s
        }

        let news = all.filter { $0.kind != .research && $0.kind != .discussion && $0.kind != .newsletter }
        let major = Array(news.prefix(6))
        let politics = all.filter { ($0.category == .politics || $0.tags.contains("Controversy")) && !major.contains($0) }.prefix(6)
        let legislative = all.filter { $0.category == .legislation && !major.contains($0) }.prefix(8)
        let research = all.filter { $0.kind == .research }
            .sorted { (StudyType(rawValue: $0.extra["studyType"] ?? "")?.evidenceRank ?? 0, $0.relevance) >
                      (StudyType(rawValue: $1.extra["studyType"] ?? "")?.evidenceRank ?? 0, $1.relevance) }
            .prefix(6)
        let discussions = all.filter { $0.kind == .discussion }.prefix(6)
        let industry = all.filter { $0.category == .industry && !major.contains($0) }.prefix(6)

        var upcomingQ = ArticleQuery()
        upcomingQ.since = Date().daysAgo(60)
        upcomingQ.limit = 500
        let upcoming = store.articles(upcomingQ)
            .filter { ($0.eventDate ?? .distantPast) > Date() }
            .sorted { ($0.eventDate ?? .distantFuture) < ($1.eventDate ?? .distantFuture) }
            .prefix(8)
        let changes = store.pageChanges(limit: 50).filter { $0.detectedAt >= start && $0.significance >= 0.3 }.prefix(6)

        let current = store.tagCounts(since: start, until: end)
        let baseline = store.tagCounts(since: start.daysAgo(21), until: start)
        let trends = TrendDetector.trends(current: current, baseline: baseline).prefix(8)

        var md: [String] = []
        let range = "\(Formatters.shortDate.string(from: start)) – \(Formatters.shortDate.string(from: end))"
        md.append("# Podiatry Pulse Weekly Intelligence Digest")
        md.append("*\(range) · \(all.count) items reviewed from \(Set(all.map(\.sourceID)).count) sources*")

        // Sections first (so reference numbers exist), executive summary inserted afterwards.
        var body: [String] = []
        func section(_ title: String, _ items: [Article], empty: String, note: ((Article) -> String?)? = nil) {
            body.append("## \(title)")
            body.append(items.isEmpty ? "_\(empty)_" : items.map { line($0, note: note?($0)) }.joined(separator: "\n"))
        }
        section("Major professional developments", major, empty: "No major developments collected this week.")
        section("Professional politics and controversies", Array(politics), empty: "Nothing notable collected.")
        section("Legislative and regulatory developments", Array(legislative), empty: "No new legislative or regulatory items collected.") { a in
            a.extra["commentsClose"].map { "Comment deadline: \($0)" }
        }
        section("Noteworthy clinical research", Array(research), empty: "No new research matched your PubMed sources.") { a in
            let st = StudyType(rawValue: a.extra["studyType"] ?? "") ?? .unknown
            return "Design (from PubMed metadata/abstract): \(st.title). Abstract-level summary only — not a full-text critical appraisal."
        }
        section("Trending community discussions", Array(discussions), empty: "No community discussions collected.") { a in
            a.tags.contains("Names mentioned") ? "Names individuals: \(a.entities.filter { $0.type == "person" }.map(\.name).joined(separator: ", "))" : nil
        }
        section("Industry developments", Array(industry), empty: "No industry items collected.")

        body.append("## Upcoming events and deadlines")
        if upcoming.isEmpty { body.append("_No dated events or deadlines on file._") }
        for a in upcoming {
            let n = ref(a)
            body.append("- **\(Formatters.shortDate.string(from: a.eventDate!))** — \(a.title) (\(a.sourceName)) [\(n)]")
        }

        var aiNarrative: String?
        if let ai, ai.isAvailable, !refs.isEmpty {
            let items = refs.enumerated().map { (index: $0.offset + 1, title: $0.element.title, source: $0.element.sourceName,
                                                 summary: $0.element.displaySummary, category: $0.element.category.title) }
            if let text = try? await AIAnalyzer(client: ai).digestNarrative(items: items, trends: trends.map(\.term)) {
                aiNarrative = Self.validateCitations(text, maxRef: refs.count)
            }
        }

        if let narrative = aiNarrative, let split = narrative.range(of: "## Issues worth monitoring") {
            md.append(String(narrative[..<split.lowerBound]).trimmed)
            md.append("> AI-written synthesis of the items below. Bracketed numbers link to the original sources; verify before republishing.")
            md += body
            md.append(String(narrative[split.lowerBound...]).trimmed)
        } else {
            md.append("## Executive summary")
            md.append(Self.ruleBasedSummary(all: all, major: major, legislative: Array(legislative), research: Array(research), ref: ref))
            md += body
            md.append("## Issues worth monitoring")
            if trends.isEmpty && changes.isEmpty { md.append("_No unusual activity detected._") }
            for t in trends {
                md.append("- **\(t.term)** — \(t.current) mentions this week vs ~\(String(format: "%.1f", t.baselineWeekly))/week over the prior three weeks.")
            }
        }
        if !changes.isEmpty {
            md.append("### Recently changed webpages")
            for c in changes {
                md.append("- **\(c.pageName)** (\(Formatters.shortDate.string(from: c.detectedAt))): \(c.summary) — <\(c.pageURL)>")
            }
        }

        md.append("## Sources")
        for (i, a) in refs.enumerated() {
            let link = a.url.hasPrefix("pulse-email://") ? "(email newsletter)" : "<\(a.url)>"
            md.append("\(i + 1). \(a.title.trimmed) — \(a.sourceName). \(link)")
        }
        md.append("\n---\n*Generated by Podiatry Pulse on \(Formatters.dateTime.string(from: Date())). Publication dates are shown where the source provides them; items discovered late are excluded from this week's digest.*")
        return Result(markdown: md.joined(separator: "\n\n"), usedAI: aiNarrative != nil, weekStart: start, weekEnd: end)
    }

    static func ruleBasedSummary(all: [Article], major: [Article], legislative: [Article], research: [Article], ref: (Article) -> Int) -> String {
        guard !all.isEmpty else { return "No items were collected this week. Check Sources for failing integrations." }
        var parts: [String] = []
        let cats = Dictionary(grouping: all, by: \.category).mapValues(\.count).sorted { $0.value > $1.value }.prefix(3)
        parts.append("This week Podiatry Pulse collected \(all.count) items; the busiest areas were " +
                     cats.map { "\($0.key.title.lowercased()) (\($0.value))" }.joined(separator: ", ") + ".")
        if let top = major.first { parts.append("The highest-scoring development was “\(top.title.trimmed)” from \(top.sourceName) [\(ref(top))].") }
        if !legislative.isEmpty { parts.append("\(legislative.count) legislative or regulatory item(s) were tracked, led by “\(legislative[0].title.trimmed)” [\(ref(legislative[0]))].") }
        if !research.isEmpty { parts.append("\(research.count) new research article(s) were flagged, including “\(research[0].title.trimmed)” [\(ref(research[0]))].") }
        parts.append("_(Automatic summary — enable AI in Settings for an editorial synthesis.)_")
        return parts.joined(separator: " ")
    }

    /// Removes citation markers that do not point to a real reference, so the AI cannot cite phantom sources.
    public static func validateCitations(_ text: String, maxRef: Int) -> String {
        guard let re = try? NSRegularExpression(pattern: #"\[(\d+(?:\s*,\s*\d+)*)\]"#) else { return text }
        var result = text
        for m in re.matches(in: text, range: NSRange(text.startIndex..., in: text)).reversed() {
            guard let whole = Range(m.range, in: text), let inner = Range(m.range(at: 1), in: text) else { continue }
            let nums = text[inner].split(separator: ",").compactMap { Int($0.trimmed) }.filter { $0 >= 1 && $0 <= maxRef }
            let replacement = nums.isEmpty ? "" : "[" + nums.map(String.init).joined(separator: ", ") + "]"
            result.replaceSubrange(whole, with: replacement)
        }
        return result
    }
}

/// Export helpers for digests.
public enum DigestExporter {
    public static func plainText(_ markdown: String) -> String {
        var s = markdown
        s = s.replacingOccurrences(of: #"(?m)^\s*!\[[^\]]*\]\([^)]*\)\s*\n?"#, with: "", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)\*"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?<!\w)_(.+?)_(?!\w)"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"<(https?://[^>]+)>"#, with: "$1", options: .regularExpression)
        s = s.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)]+)\)"#, with: "$1 ($2)", options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^#{1,6}\s*(.+)$"#, with: "$1\n" , options: .regularExpression)
        s = s.replacingOccurrences(of: #"(?m)^>\s?"#, with: "", options: .regularExpression)
        return s
    }

    /// Converts the digest Markdown subset (headings, lists, emphasis, links, quotes, rules) to a styled HTML document.
    public static func html(_ markdown: String, title: String = "Podiatry Pulse Weekly Digest") -> String {
        func inline(_ text: String) -> String {
            var s = text.replacingOccurrences(of: "&", with: "&amp;").replacingOccurrences(of: "<(?!https?://)", with: "&lt;", options: .regularExpression)
            s = s.replacingOccurrences(of: #"!\[([^\]]*)\]\((https://[^)\s"]+)\)"#, with: "<img src=\"$2\" alt=\"$1\" loading=\"lazy\">", options: .regularExpression)
            s = s.replacingOccurrences(of: #"<(https?://[^>\s]+)>"#, with: "<a href=\"$1\">$1</a>", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\[([^\]]+)\]\((https?://[^)]+)\)"#, with: "<a href=\"$2\">$1</a>", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\*\*(.+?)\*\*"#, with: "<strong>$1</strong>", options: .regularExpression)
            s = s.replacingOccurrences(of: #"(?<![\w*])\*(?!\s)(.+?)\*"#, with: "<em>$1</em>", options: .regularExpression)
            s = s.replacingOccurrences(of: #"(?<!\w)_(.+?)_(?!\w)"#, with: "<em>$1</em>", options: .regularExpression)
            s = s.replacingOccurrences(of: #"\[(\d+(?:, \d+)*)\]"#, with: "<sup class=\"ref\">[$1]</sup>", options: .regularExpression)
            return s
        }
        var out: [String] = []
        var listStack: [String] = []
        func closeLists(to depth: Int = 0) { while listStack.count > depth { out.append("</\(listStack.removeLast())>") } }
        for raw in markdown.components(separatedBy: "\n") {
            let line = raw
            let trimmed = line.trimmed
            if trimmed.isEmpty { continue }
            let indent = line.prefix { $0 == " " }.count
            if trimmed.hasPrefix("#") {
                closeLists()
                let level = min(6, trimmed.prefix { $0 == "#" }.count)
                out.append("<h\(level)>\(inline(String(trimmed.dropFirst(level)).trimmed))</h\(level)>")
            } else if trimmed.hasPrefix("![") {
                let fig = "<figure>\(inline(trimmed))</figure>"
                if let last = out.last, last.hasSuffix("</li>") { out[out.count - 1] = String(last.dropLast(5)) + fig + "</li>" }
                else { out.append(fig) }
            } else if trimmed.hasPrefix("- ") {
                let depth = indent >= 2 ? 2 : 1
                if listStack.count < depth { while listStack.count < depth { out.append("<ul>"); listStack.append("ul") } }
                else { closeLists(to: depth) }
                out.append("<li>\(inline(String(trimmed.dropFirst(2))))</li>")
            } else if let r = trimmed.range(of: #"^\d+\.\s"#, options: .regularExpression) {
                if listStack.last != "ol" { closeLists(); out.append("<ol>"); listStack.append("ol") }
                out.append("<li>\(inline(String(trimmed[r.upperBound...])))</li>")
            } else if trimmed == "---" {
                closeLists(); out.append("<hr>")
            } else if trimmed.hasPrefix(">") {
                closeLists(); out.append("<blockquote>\(inline(String(trimmed.dropFirst()).trimmed))</blockquote>")
            } else {
                closeLists(); out.append("<p>\(inline(trimmed))</p>")
            }
        }
        closeLists()
        return """
        <!DOCTYPE html>
        <html lang="en"><head><meta charset="utf-8"><title>\(title)</title>
        <style>
        :root { color-scheme: light dark; }
        body { font: 15px/1.55 -apple-system, "SF Pro Text", "Helvetica Neue", sans-serif; max-width: 760px; margin: 40px auto; padding: 0 24px; color: #1d1d1f; }
        h1 { font: 700 32px/1.15 "New York", Georgia, serif; margin-bottom: 6px; padding-bottom: 14px;
             border-bottom: 4px solid; border-image: linear-gradient(90deg, #6D3FC0 0 14%, #B4441A 14% 28%, #0E7C7B 28% 42%, #1F5FBF 42% 56%, #9A6A00 56% 70%, #2E7D32 70% 84%, #B0254F 84% 100%) 1; }
        figure { margin: 6px 0 14px; } figure img { width: 100%; max-height: 260px; object-fit: cover; border-radius: 10px; display: block; }
        h2 { font-size: 13px; letter-spacing: .08em; text-transform: uppercase; color: #6e6e73; border-top: 1px solid #d2d2d7; padding-top: 18px; margin-top: 32px; }
        h2::before { content: ""; display: inline-block; width: 10px; height: 10px; border-radius: 3px; background: #B4441A; margin-right: 8px; vertical-align: -1px; }
        body > ul > li { padding: 10px 14px; border: 1px solid #e5e5ea; border-radius: 12px; list-style: none; margin-left: -40px; }
        h3 { font-size: 15px; margin-top: 20px; }
        li { margin: 8px 0; } ul ul { margin-top: 4px; color: #424245; font-size: 14px; }
        a { color: #0a66c2; text-decoration: none; } a:hover { text-decoration: underline; }
        blockquote { margin: 12px 0; padding: 8px 14px; border-left: 3px solid #0a84ff; color: #424245; background: rgba(10,132,255,.06); }
        sup.ref { color: #0a66c2; font-size: 11px; }
        hr { border: 0; border-top: 1px solid #d2d2d7; margin: 32px 0 12px; }
        ol { font-size: 13px; color: #424245; }
        @media (prefers-color-scheme: dark) { body { background: #1c1c1e; color: #f5f5f7; } h2 { color: #a1a1a6; border-color: #3a3a3c; }
          ul ul, ol, blockquote { color: #c7c7cc; } body > ul > li { border-color: #3a3a3c; } a, sup.ref { color: #64a8ff; } hr { border-color: #3a3a3c; } }
        @media print { body { margin: 0 auto; } a { color: inherit; } }
        </style></head><body>
        \(out.joined(separator: "\n"))
        </body></html>
        """
    }
}
