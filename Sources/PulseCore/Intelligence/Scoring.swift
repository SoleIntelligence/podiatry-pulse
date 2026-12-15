import Foundation

/// URL canonicalisation and near-duplicate detection.
public enum Dedup {
    static let trackingParams: Set<String> = ["utm_source", "utm_medium", "utm_campaign", "utm_term", "utm_content", "fbclid",
                                              "gclid", "mc_cid", "mc_eid", "ref", "ref_src", "cmpid", "s_cid", "oc"]

    public static func canonicalURL(_ raw: String) -> String {
        guard var comps = URLComponents(string: raw.trimmed) else { return raw.trimmed.lowercased() }
        comps.fragment = nil
        comps.scheme = comps.scheme?.lowercased()
        comps.host = comps.host?.lowercased().replacingOccurrences(of: "www.", with: "")
        if let items = comps.queryItems {
            let kept = items.filter { !trackingParams.contains($0.name.lowercased()) }.sorted { $0.name < $1.name }
            comps.queryItems = kept.isEmpty ? nil : kept
        }
        var s = comps.string ?? raw
        if s.hasSuffix("/") { s.removeLast() }
        return s.replacingOccurrences(of: "http://", with: "https://")
    }

    static let stopwords: Set<String> = ["the", "a", "an", "of", "and", "or", "to", "in", "on", "for", "with", "at", "by", "from",
                                         "is", "are", "was", "be", "as", "its", "it", "this", "that", "new", "how", "why", "what"]

    /// Normalised, sorted token key for a headline (source suffixes like " - Becker's" removed).
    public static func titleKey(_ title: String) -> String {
        var t = title.lowercased()
        for sep in [" - ", " | ", " — ", " – "] {
            if let r = t.range(of: sep, options: .backwards), t.distance(from: r.upperBound, to: t.endIndex) < 40 {
                t = String(t[..<r.lowerBound])
            }
        }
        let tokens = t.components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { $0.count > 1 && !stopwords.contains($0) }
        return Array(Set(tokens)).sorted().joined(separator: " ")
    }

    public static func similarity(_ a: String, _ b: String) -> Double {
        let sa = Set(a.split(separator: " ")), sb = Set(b.split(separator: " "))
        guard !sa.isEmpty, !sb.isEmpty else { return 0 }
        return Double(sa.intersection(sb).count) / Double(sa.union(sb).count)
    }

    /// Finds the canonical article this headline duplicates, if any. Requires ≥ 4 meaningful tokens to avoid false merges.
    public static func findDuplicate(key: String, among candidates: [(id: Int64, key: String, sourceID: String)], threshold: Double = 0.6) -> Int64? {
        guard key.split(separator: " ").count >= 4 else { return nil }
        var best: (Int64, Double)?
        for c in candidates {
            let s = similarity(key, c.key)
            if s >= threshold, s > (best?.1 ?? 0) { best = (c.id, s) }
        }
        return best?.0
    }
}

/// User-tunable weights for the transparent relevance score.
public struct ScoringWeights: Codable, Sendable, Equatable {
    public var significance = 0.30
    public var recency = 0.20
    public var reliability = 0.15
    public var interests = 0.15
    public var clinical = 0.10
    public var regulatory = 0.10
    public init() {}
}

/// Transparent relevance scoring. Each component is 0–1 with a stated reason; the final score is 0–100.
public struct RelevanceScorer: Sendable {
    public var weights: ScoringWeights
    public var interestKeywords: [String]

    public init(weights: ScoringWeights = ScoringWeights(), interestKeywords: [String] = []) {
        self.weights = weights
        self.interestKeywords = interestKeywords
    }

    static let highSignificanceTags: Set<String> = ["Scope of practice", "Board certification", "Physician recognition", "Legislation",
                                                     "Reimbursement", "Medicare", "Controversy", "Licensure", "Private equity"]
    static let clinicalTerms = ["randomized", "trial", "systematic review", "meta-analysis", "outcomes", "complication", "guideline",
                                "evidence", "cohort", "patients", "efficacy", "safety", "recall", "adverse"]
    static let regulatoryTerms = ["cms", "medicare", "federal register", "proposed rule", "final rule", "fda", "legislation", "bill",
                                  "statute", "licensure", "lcd", "fee schedule", "cpt", "comment period", "effective"]

    public func score(title: String, text: String, tags: [String], entities: [Entity], category: IntelCategory,
                      publishedAt: Date?, discoveredAt: Date = Date(), sourceReliability: Double, watchlistHits: Int,
                      ai: AIAnalysis? = nil, studyType: StudyType? = nil) -> (Double, [ScoreComponent]) {
        let lower = (title + " " + text).lowercased()

        // Professional significance
        var sig = 0.2
        var sigReasons: [String] = []
        let hiTags = tags.filter { Self.highSignificanceTags.contains($0) }
        if !hiTags.isEmpty { sig += min(0.45, Double(hiTags.count) * 0.18); sigReasons.append(hiTags.prefix(3).joined(separator: ", ")) }
        let orgs = entities.filter { $0.type == "organization" || $0.type == "agency" }
        if !orgs.isEmpty { sig += min(0.2, Double(orgs.count) * 0.08); sigReasons.append("mentions " + orgs.prefix(3).map(\.name).joined(separator: ", ")) }
        if lower.contains("podiatr") || lower.contains("foot and ankle") || lower.contains("foot & ankle") { sig += 0.15; sigReasons.append("podiatry-specific") }
        if let p = ai?.professionalSignificance { sig = (sig + p / 10) / 2; sigReasons.append("AI rated \(Int(p))/10") }
        sig = min(1, sig)

        // Recency — publication date drives it; undated items are discounted.
        let rec: Double
        let recReason: String
        if let p = publishedAt {
            let days = max(0, Date().timeIntervalSince(p) / 86_400)
            rec = pow(0.5, days / 4)   // half-life 4 days
            recReason = days < 1 ? "published today" : "published \(Int(days.rounded())) day(s) ago"
        } else {
            let days = max(0, Date().timeIntervalSince(discoveredAt) / 86_400)
            rec = 0.35 * pow(0.5, days / 4)
            recReason = "publication date unknown; discovered \(Int(days.rounded())) day(s) ago"
        }

        // Source reliability
        let rel = max(0, min(1, sourceReliability))

        // User interests
        var interestHits = interestKeywords.filter { !$0.isEmpty && lower.contains($0.lowercased()) }
        if interestHits.count > 4 { interestHits = Array(interestHits.prefix(4)) }
        var interest = min(1, Double(interestHits.count) * 0.25 + Double(watchlistHits) * 0.3)
        if interest == 0 && category == .general { interest = 0 }
        var interestReason = interestHits.isEmpty ? "" : "matches interests: " + interestHits.joined(separator: ", ")
        if watchlistHits > 0 { interestReason += (interestReason.isEmpty ? "" : "; ") + "\(watchlistHits) watchlist match(es)" }

        // Clinical impact
        var clin = min(0.6, Double(Self.clinicalTerms.filter { lower.contains($0) }.count) * 0.12)
        if let s = studyType { clin = max(clin, Double(s.evidenceRank) / 9) }
        if let c = ai?.clinicalImpact { clin = (clin + c / 10) / 2 }

        // Regulatory impact
        var reg = min(0.8, Double(Self.regulatoryTerms.filter { lower.contains($0) }.count) * 0.15)
        if category == .legislation { reg = max(reg, 0.5) }
        if let r = ai?.regulatoryImpact { reg = (reg + r / 10) / 2 }

        let comps = [
            ScoreComponent(name: "Professional significance", value: sig, weight: weights.significance,
                           reason: sigReasons.isEmpty ? "general relevance" : sigReasons.joined(separator: "; ")),
            ScoreComponent(name: "Recency", value: rec, weight: weights.recency, reason: recReason),
            ScoreComponent(name: "Source reliability", value: rel, weight: weights.reliability, reason: String(format: "source prior %.0f%%", rel * 100)),
            ScoreComponent(name: "Your interests", value: interest, weight: weights.interests, reason: interestReason.isEmpty ? "no interest matches" : interestReason),
            ScoreComponent(name: "Clinical impact", value: clin, weight: weights.clinical,
                           reason: studyType.map { "study design: \($0.title)" } ?? (clin > 0 ? "clinical terms present" : "none detected")),
            ScoreComponent(name: "Regulatory impact", value: reg, weight: weights.regulatory, reason: reg > 0 ? "regulatory terms present" : "none detected"),
        ]
        let totalWeight = comps.reduce(0) { $0 + $1.weight }
        let raw = comps.reduce(0) { $0 + $1.value * $1.weight } / max(totalWeight, 0.0001)
        return ((raw * 100).rounded(), comps)
    }
}

/// Matches articles against watchlists.
public enum WatchlistMatcher {
    public static func matches(_ w: Watchlist, title: String, text: String, sourceID: String, category: IntelCategory,
                               entities: [Entity], relevance: Double) -> Bool {
        let hay = (title + " " + text).lowercased()
        if !w.sourceIDs.isEmpty && !w.sourceIDs.contains(sourceID) { return false }
        if !w.categories.isEmpty && !w.categories.contains(category.rawValue) { return false }
        if relevance < w.minScore { return false }
        if w.excluded.contains(where: { !$0.isEmpty && hay.contains($0.lowercased()) }) { return false }
        let kwHit = w.keywords.isEmpty || w.keywords.contains { k in
            let kl = k.lowercased().trimmed
            guard !kl.isEmpty else { return false }
            // Support AND within a keyword using "+": "indiana+podiatr"
            if kl.contains("+") { return kl.split(separator: "+").allSatisfy { hay.contains($0.trimmed) } }
            return hay.contains(kl)
        }
        let orgHit = w.organizations.isEmpty || w.organizations.contains { o in
            entities.contains { $0.name.caseInsensitiveCompare(o) == .orderedSame } || hay.contains(o.lowercased())
        }
        // If both are specified, either matching is enough; if only one is specified it must match.
        if !w.keywords.isEmpty && !w.organizations.isEmpty { return (w.keywords.isEmpty ? false : kwHit) || orgHit }
        return kwHit && orgHit
    }
}

/// Emerging-topic detection: compares this week's tag/entity frequency to the prior baseline.
public enum TrendDetector {
    public struct Trend: Identifiable, Sendable {
        public var id: String { term }
        public var term: String
        public var current: Int
        public var baselineWeekly: Double
        public var lift: Double
    }

    public static func trends(current: [String: Int], baseline: [String: Int], baselineWeeks: Double = 3, minCount: Int = 3) -> [Trend] {
        current.compactMap { term, n in
            guard n >= minCount else { return nil }
            let base = Double(baseline[term] ?? 0) / baselineWeeks
            let lift = (Double(n) + 1) / (base + 1)
            guard lift >= 1.5 else { return nil }
            return Trend(term: term, current: n, baselineWeekly: base, lift: lift)
        }
        .sorted { $0.lift == $1.lift ? $0.current > $1.current : $0.lift > $1.lift }
    }
}
