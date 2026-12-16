import Foundation

/// The intelligence categories shown in the sidebar.
public enum IntelCategory: String, CaseIterable, Codable, Identifiable, Sendable {
    case politics, legislation, discussion, organization, conference, employment, industry, research, general

    public var id: String { rawValue }

    public var title: String {
        switch self {
        case .politics: return "Professional Politics"
        case .legislation: return "Legislation & Policy"
        case .discussion: return "Online Discussions"
        case .organization: return "Organizations"
        case .conference: return "Conferences"
        case .employment: return "Employment"
        case .industry: return "Industry & Technology"
        case .research: return "Research"
        case .general: return "General"
        }
    }

    public var shortTitle: String {
        switch self {
        case .politics: return "Politics"
        case .legislation: return "Policy"
        case .discussion: return "Discussion"
        case .organization: return "Orgs"
        case .conference: return "Events"
        case .employment: return "Jobs"
        case .industry: return "Industry"
        case .research: return "Research"
        case .general: return "General"
        }
    }

    public var symbol: String {
        switch self {
        case .politics: return "building.columns"
        case .legislation: return "doc.text.magnifyingglass"
        case .discussion: return "bubble.left.and.bubble.right"
        case .organization: return "person.3"
        case .conference: return "calendar"
        case .employment: return "briefcase"
        case .industry: return "cpu"
        case .research: return "books.vertical"
        case .general: return "newspaper"
        }
    }
}

public enum ArticleKind: String, Codable, Sendable {
    case news, discussion, research, regulation, pageChange, event, job, newsletter
}

/// How a source is collected.
public enum SourceKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case rss, pubmed, federalRegister, congress, openFDA, legiscan, linkList, webpage, email, reddit

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .rss: return "RSS / Atom"
        case .pubmed: return "PubMed query"
        case .federalRegister: return "Federal Register API"
        case .congress: return "Congress.gov API"
        case .openFDA: return "openFDA API"
        case .legiscan: return "LegiScan API"
        case .linkList: return "Web page (link scrape)"
        case .webpage: return "Web page (change monitor)"
        case .email: return "Email newsletter (IMAP)"
        case .reddit: return "Reddit (API or feed token)"
        }
    }
}

/// Operational status. A source is only `operational` after a real fetch has succeeded.
public enum SourceStatus: String, Codable, Sendable {
    case untested, operational, degraded, failing, restricted, disabled

    public var title: String {
        switch self {
        case .untested: return "Untested"
        case .operational: return "Operational"
        case .degraded: return "Degraded"
        case .failing: return "Failing"
        case .restricted: return "Restricted"
        case .disabled: return "Disabled"
        }
    }
}

public struct Source: Identifiable, Hashable, Sendable {
    public var id: String
    public var name: String
    public var website: String
    public var kind: SourceKind
    public var url: String
    /// Kind-specific options (search terms, filters, sender lists, etc.).
    public var config: [String: String]
    public var category: IntelCategory
    /// 0–1 prior on how reliable the source is.
    public var reliability: Double
    public var refreshMinutes: Int
    public var enabled: Bool
    public var status: SourceStatus
    public var lastSuccess: Date?
    public var lastAttempt: Date?
    public var lastError: String?
    public var articleCount: Int
    public var notes: String
    public var isBuiltin: Bool
    public var consecutiveFailures: Int

    public init(id: String, name: String, website: String, kind: SourceKind, url: String,
                config: [String: String] = [:], category: IntelCategory, reliability: Double = 0.7,
                refreshMinutes: Int = 120, enabled: Bool = true, status: SourceStatus = .untested,
                lastSuccess: Date? = nil, lastAttempt: Date? = nil, lastError: String? = nil,
                articleCount: Int = 0, notes: String = "", isBuiltin: Bool = false, consecutiveFailures: Int = 0) {
        self.id = id; self.name = name; self.website = website; self.kind = kind; self.url = url
        self.config = config; self.category = category; self.reliability = reliability
        self.refreshMinutes = refreshMinutes; self.enabled = enabled; self.status = status
        self.lastSuccess = lastSuccess; self.lastAttempt = lastAttempt; self.lastError = lastError
        self.articleCount = articleCount; self.notes = notes; self.isBuiltin = isBuiltin
        self.consecutiveFailures = consecutiveFailures
    }

    public var isDue: Bool {
        guard enabled else { return false }
        guard let last = lastAttempt else { return true }
        return Date().timeIntervalSince(last) >= Double(refreshMinutes) * 60
    }
}

public struct Entity: Codable, Hashable, Sendable {
    public var name: String
    /// organization | person | company | agency | place | product
    public var type: String
    public init(name: String, type: String) { self.name = name; self.type = type }
}

/// One component of the transparent relevance score.
public struct ScoreComponent: Codable, Hashable, Sendable, Identifiable {
    public var id: String { name }
    public var name: String
    public var value: Double   // 0–1
    public var weight: Double  // relative weight
    public var reason: String
    public init(name: String, value: Double, weight: Double, reason: String) {
        self.name = name; self.value = value; self.weight = weight; self.reason = reason
    }
}

public struct AIAnalysis: Codable, Hashable, Sendable {
    public var summary: String
    public var category: String?
    public var secondaryCategories: [String]?
    public var entities: [Entity]?
    public var whyItMatters: String?
    public var facts: [String]?
    public var commentary: [String]?
    public var evidenceType: String?
    public var professionalSignificance: Double?
    public var clinicalImpact: Double?
    public var regulatoryImpact: Double?
    public var model: String?
    public var generatedAt: Date?

    enum CodingKeys: String, CodingKey {
        case summary, category, entities, facts, commentary, model
        case secondaryCategories = "secondary_categories"
        case whyItMatters = "why_it_matters"
        case evidenceType = "evidence_type"
        case professionalSignificance = "professional_significance"
        case clinicalImpact = "clinical_impact"
        case regulatoryImpact = "regulatory_impact"
        case generatedAt = "generated_at"
    }
}

public struct Article: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var sourceID: String
    public var sourceName: String
    public var url: String
    public var title: String
    public var summary: String
    public var content: String
    public var author: String?
    public var publishedAt: Date?
    public var discoveredAt: Date
    public var category: IntelCategory
    public var tags: [String]
    public var entities: [Entity]
    public var relevance: Double
    public var scoreBreakdown: [ScoreComponent]
    public var isRead: Bool
    public var isSaved: Bool
    public var duplicateOf: Int64?
    public var duplicateCount: Int
    public var kind: ArticleKind
    public var eventDate: Date?
    public var ai: AIAnalysis?
    public var extra: [String: String]
    /// Remote image the picture came from (feed media or the page's og:image), if any.
    public var imageURL: String? = nil
    /// Cached image file on disk, if one was downloaded.
    public var imagePath: String? = nil

    /// Host to fetch a favicon for: the real publisher when known, never news.google.com.
    public var publisherHost: String? {
        for candidate in [extra["publisherURL"], extra["linkedURL"], url] {
            guard let c = candidate, let host = URL(string: c)?.host?.lowercased() else { continue }
            if host.hasSuffix("news.google.com") { continue }
            return host.hasPrefix("www.") ? String(host.dropFirst(4)) : host
        }
        return nil
    }

    /// Breaking = publication date known and within 48 hours. Undated items are never breaking.
    public var isBreaking: Bool {
        guard let p = publishedAt, !headlineLooksOld else { return false }
        return Date().timeIntervalSince(p) < 48 * 3600
    }

    /// True when an item was discovered well after it was published (older content, not news).
    public var isLateDiscovery: Bool {
        guard let p = publishedAt else { return false }
        return discoveredAt.timeIntervalSince(p) > 7 * 86_400
    }

    public var effectiveDate: Date { publishedAt ?? discoveredAt }
    /// True when every year named in the headline is at least two years back ("Final 2008 Fee Schedule").
    /// Aggregators sometimes stamp old pages with a fresh date; those must not look like breaking news.
    public var headlineLooksOld: Bool {
        let thisYear = Calendar.current.component(.year, from: Date())
        let years = title.split(whereSeparator: { !$0.isNumber }).compactMap { Int($0) }.filter { $0 >= 1980 && $0 <= thisYear + 2 }
        guard let newest = years.max() else { return false }
        return newest <= thisYear - 2
    }

    public var displaySummary: String { ai?.summary ?? summary }

    /// Summary for cards: empty when the feed only repeated the headline and publisher (as Google News does).
    public var cardSummary: String {
        if let s = ai?.summary, !s.isEmpty { return s }
        var s = summary.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        let t = title.split(whereSeparator: \.isWhitespace).joined(separator: " ")
        if s.lowercased().hasPrefix(t.lowercased()) { s = String(s.dropFirst(t.count)) }
        for name in [extra["publisher"], sourceName].compactMap({ $0 }) where !name.isEmpty {
            if s.trimmed.lowercased().hasSuffix(name.lowercased()) { s = String(s.trimmed.dropLast(name.count)) }
        }
        s = s.trimmingCharacters(in: CharacterSet.whitespacesAndNewlines.union(CharacterSet(charactersIn: "-\u{2013}\u{2014}|:\u{00B7}")))
        return s.count < 12 ? "" : s
    }
}

/// Raw item returned by an adapter before persistence.
public struct FetchedItem: Sendable {
    public var url: String
    public var title: String
    public var summary: String
    public var content: String
    public var author: String?
    public var publishedAt: Date?
    public var kind: ArticleKind
    public var eventDate: Date?
    public var categoryHint: IntelCategory?
    public var extra: [String: String]
    /// Lead image supplied by the feed or API itself (media:content, enclosure, Reddit preview).
    public var imageURL: String?

    public init(url: String, title: String, summary: String = "", content: String = "", author: String? = nil,
                publishedAt: Date? = nil, kind: ArticleKind = .news, eventDate: Date? = nil,
                categoryHint: IntelCategory? = nil, extra: [String: String] = [:], imageURL: String? = nil) {
        self.url = url; self.title = title; self.summary = summary; self.content = content
        self.author = author; self.publishedAt = publishedAt; self.kind = kind; self.eventDate = eventDate
        self.categoryHint = categoryHint; self.extra = extra; self.imageURL = imageURL
    }
}

public struct Watchlist: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var keywords: [String]
    public var excluded: [String]
    public var organizations: [String]
    public var sourceIDs: [String]
    public var categories: [String]
    public var notify: Bool
    public var minScore: Double
    public var isBuiltin: Bool
    public var matchCount: Int
    public var unreadCount: Int

    public init(id: Int64 = 0, name: String, keywords: [String], excluded: [String] = [], organizations: [String] = [],
                sourceIDs: [String] = [], categories: [String] = [], notify: Bool = true, minScore: Double = 0,
                isBuiltin: Bool = false, matchCount: Int = 0, unreadCount: Int = 0) {
        self.id = id; self.name = name; self.keywords = keywords; self.excluded = excluded
        self.organizations = organizations; self.sourceIDs = sourceIDs; self.categories = categories
        self.notify = notify; self.minScore = minScore; self.isBuiltin = isBuiltin
        self.matchCount = matchCount; self.unreadCount = unreadCount
    }
}

public struct MonitoredPage: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var url: String
    public var organization: String
    public var category: IntelCategory
    public var intervalMinutes: Int
    public var enabled: Bool
    public var lastChecked: Date?
    public var lastChanged: Date?
    public var lastHash: String?
    public var status: SourceStatus
    public var lastError: String?
    public var ignorePatterns: [String]
    public var snapshotCount: Int
    public var changeCount: Int

    public init(id: Int64 = 0, name: String, url: String, organization: String, category: IntelCategory = .organization,
                intervalMinutes: Int = 720, enabled: Bool = true, lastChecked: Date? = nil, lastChanged: Date? = nil,
                lastHash: String? = nil, status: SourceStatus = .untested, lastError: String? = nil,
                ignorePatterns: [String] = [], snapshotCount: Int = 0, changeCount: Int = 0) {
        self.id = id; self.name = name; self.url = url; self.organization = organization; self.category = category
        self.intervalMinutes = intervalMinutes; self.enabled = enabled; self.lastChecked = lastChecked
        self.lastChanged = lastChanged; self.lastHash = lastHash; self.status = status; self.lastError = lastError
        self.ignorePatterns = ignorePatterns; self.snapshotCount = snapshotCount; self.changeCount = changeCount
    }

    public var isDue: Bool {
        guard enabled else { return false }
        guard let last = lastChecked else { return true }
        return Date().timeIntervalSince(last) >= Double(intervalMinutes) * 60
    }
}

public struct PageSnapshot: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var pageID: Int64
    public var capturedAt: Date
    public var hash: String
    public var text: String
}

public struct PageChange: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var pageID: Int64
    public var pageName: String
    public var pageURL: String
    public var detectedAt: Date
    public var oldSnapshotID: Int64
    public var newSnapshotID: Int64
    public var added: Int
    public var removed: Int
    public var significance: Double
    public var summary: String
    public var aiExplanation: String?
    public var isRead: Bool
}

public struct ResearchArticle: Identifiable, Hashable, Sendable {
    public var id: String { pmid }
    public var pmid: String
    public var doi: String?
    public var title: String
    public var abstract: String
    public var journal: String
    public var pubDate: String
    public var pubYear: Int?
    public var authors: [String]
    public var publicationTypes: [String]
    public var studyType: StudyType
    public var mesh: [String]
    public var fetchedAt: Date

    public var pubmedURL: String { "https://pubmed.ncbi.nlm.nih.gov/\(pmid)/" }
    public var doiURL: String? { doi.map { "https://doi.org/\($0)" } }
    public var firstAuthorEtAl: String {
        guard let f = authors.first else { return "Unknown author" }
        return authors.count > 1 ? "\(f) et al." : f
    }
}

public enum StudyType: String, CaseIterable, Codable, Sendable, Identifiable {
    case metaAnalysis, systematicReview, rct, cohort, caseControl, crossSectional, caseSeries, caseReport,
         expertOpinion, review, guideline, other, unknown

    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .metaAnalysis: return "Meta-analysis"
        case .systematicReview: return "Systematic review"
        case .rct: return "RCT"
        case .cohort: return "Cohort study"
        case .caseControl: return "Case-control"
        case .crossSectional: return "Cross-sectional"
        case .caseSeries: return "Case series"
        case .caseReport: return "Case report"
        case .expertOpinion: return "Expert opinion"
        case .review: return "Narrative review"
        case .guideline: return "Guideline"
        case .other: return "Other"
        case .unknown: return "Unclassified"
        }
    }
    /// Rough evidence hierarchy rank for sorting and badges (higher = stronger design).
    public var evidenceRank: Int {
        switch self {
        case .metaAnalysis: return 9
        case .systematicReview: return 8
        case .guideline: return 7
        case .rct: return 7
        case .cohort: return 5
        case .caseControl: return 4
        case .crossSectional: return 3
        case .caseSeries: return 2
        case .caseReport: return 1
        case .review: return 2
        case .expertOpinion: return 1
        case .other, .unknown: return 0
        }
    }
}

public struct SavedSearch: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var query: String
    public var notify: Bool
    public var lastRun: Date?
    public var lastNewCount: Int
}

public struct ResearchCollection: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var name: String
    public var itemCount: Int
}

public struct Digest: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var weekStart: Date
    public var weekEnd: Date
    public var generatedAt: Date
    public var markdown: String
    public var usedAI: Bool
}

public struct LogEntry: Identifiable, Hashable, Sendable {
    public var id: Int64
    public var at: Date
    public var level: String
    public var source: String
    public var message: String
}

public struct AIUsageSummary: Sendable {
    public var monthCost: Double
    public var monthCalls: Int
    public var monthCachedHits: Int
    public var monthInputTokens: Int
    public var monthOutputTokens: Int
    public var allTimeCost: Double

    public init(monthCost: Double, monthCalls: Int, monthCachedHits: Int, monthInputTokens: Int, monthOutputTokens: Int, allTimeCost: Double) {
        self.monthCost = monthCost
        self.monthCalls = monthCalls
        self.monthCachedHits = monthCachedHits
        self.monthInputTokens = monthInputTokens
        self.monthOutputTokens = monthOutputTokens
        self.allTimeCost = allTimeCost
    }
}
