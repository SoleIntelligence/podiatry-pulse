import Foundation

/// Spaces out E-utilities calls across every PubMed source and the Research view. NCBI allows 3 requests/second
/// without an API key and 10 with one; going over returns HTTP 429.
actor NCBIRateLimiter {
    static let shared = NCBIRateLimiter()
    private var nextSlot = Date.distantPast

    func waitTurn(hasKey: Bool) async {
        let spacing: TimeInterval = hasKey ? 0.12 : 0.4
        let now = Date()
        let slot = max(now, nextSlot)
        nextSlot = slot.addingTimeInterval(spacing)
        let delay = slot.timeIntervalSince(now)
        if delay > 0 { try? await Task.sleep(nanoseconds: UInt64(delay * 1_000_000_000)) }
    }
}

/// NCBI E-utilities client (esearch + efetch). Without an API key NCBI allows ~3 requests/second.
public struct PubMedClient: Sendable {
    public let http: HTTPClient
    public let apiKey: String?
    static let base = "https://eutils.ncbi.nlm.nih.gov/entrez/eutils/"

    public init(http: HTTPClient, apiKey: String? = nil) {
        self.http = http
        self.apiKey = (apiKey?.isEmpty ?? true) ? nil : apiKey
    }

    public struct Filters: Sendable, Equatable {
        public var journal: String = ""
        public var studyTypes: Set<StudyType> = []
        public var fromYear: Int?
        public var toYear: Int?
        public var abstractOnly = false
        public init() {}
    }

    /// Builds a PubMed query string from free text plus structured filters.
    public static func buildQuery(_ text: String, filters: Filters) -> String {
        var parts: [String] = []
        let t = text.trimmed
        if !t.isEmpty { parts.append("(\(t))") }
        if !filters.journal.trimmed.isEmpty { parts.append("\"\(filters.journal.trimmed)\"[ta]") }
        if !filters.studyTypes.isEmpty {
            let pts = filters.studyTypes.compactMap { st -> String? in
                switch st {
                case .metaAnalysis: return "meta-analysis[pt]"
                case .systematicReview: return "systematic review[pt]"
                case .rct: return "randomized controlled trial[pt]"
                case .cohort: return "cohort studies[mh]"
                case .caseControl: return "case-control studies[mh]"
                case .crossSectional: return "cross-sectional studies[mh]"
                case .caseSeries: return "case series[tiab]"
                case .caseReport: return "case reports[pt]"
                case .expertOpinion: return "(editorial[pt] OR comment[pt])"
                case .review: return "review[pt]"
                case .guideline: return "(guideline[pt] OR practice guideline[pt])"
                case .other, .unknown: return nil
                }
            }
            if !pts.isEmpty { parts.append("(" + pts.joined(separator: " OR ") + ")") }
        }
        if filters.fromYear != nil || filters.toYear != nil {
            parts.append("(\"\(filters.fromYear ?? 1900)\"[dp] : \"\(filters.toYear ?? 3000)\"[dp])")
        }
        if filters.abstractOnly { parts.append("hasabstract") }
        return parts.joined(separator: " AND ")
    }

    struct ESearch: Decodable {
        struct Result: Decodable { let idlist: [String]?; let count: String? }
        let esearchresult: Result?
    }

    /// GET with NCBI's rate limit respected, retrying a 429 twice with backoff.
    func eutilsGet(_ url: URL) async throws -> Data {
        var attempt = 0
        while true {
            await NCBIRateLimiter.shared.waitTurn(hasKey: apiKey != nil)
            do {
                return try await http.get(url.absoluteString).0
            } catch FetchError.http(429, let host) {
                attempt += 1
                if attempt > 2 { throw FetchError.http(429, host) }
                try? await Task.sleep(nanoseconds: UInt64(attempt) * 1_500_000_000)
            }
        }
    }

    public func search(term: String, maxResults: Int = 50, relDays: Int? = nil, sortByDate: Bool = true) async throws -> [String] {
        var comps = URLComponents(string: Self.base + "esearch.fcgi")!
        var q = [URLQueryItem(name: "db", value: "pubmed"), URLQueryItem(name: "term", value: term),
                 URLQueryItem(name: "retmax", value: "\(maxResults)"), URLQueryItem(name: "retmode", value: "json"),
                 URLQueryItem(name: "tool", value: "PodiatryPulse")]
        if sortByDate { q.append(URLQueryItem(name: "sort", value: "pub_date")) }
        if let d = relDays { q += [URLQueryItem(name: "reldate", value: "\(d)"), URLQueryItem(name: "datetype", value: "edat")] }
        if let k = apiKey { q.append(URLQueryItem(name: "api_key", value: k)) }
        comps.queryItems = q
        let data = try await eutilsGet(comps.url!)
        guard let r = try? JSONDecoder().decode(ESearch.self, from: data) else { throw FetchError.parse("PubMed esearch") }
        return r.esearchresult?.idlist ?? []
    }

    public func fetch(pmids: [String]) async throws -> [ResearchArticle] {
        guard !pmids.isEmpty else { return [] }
        var all: [ResearchArticle] = []
        for chunk in stride(from: 0, to: pmids.count, by: 100).map({ Array(pmids[$0..<min($0 + 100, pmids.count)]) }) {
            var comps = URLComponents(string: Self.base + "efetch.fcgi")!
            var q = [URLQueryItem(name: "db", value: "pubmed"), URLQueryItem(name: "id", value: chunk.joined(separator: ",")),
                     URLQueryItem(name: "retmode", value: "xml"), URLQueryItem(name: "tool", value: "PodiatryPulse")]
            if let k = apiKey { q.append(URLQueryItem(name: "api_key", value: k)) }
            comps.queryItems = q
            let data = try await eutilsGet(comps.url!)
            all += PubMedXMLParser.parse(data)
        }
        // Preserve search order.
        let byID = Dictionary(all.map { ($0.pmid, $0) }, uniquingKeysWith: { a, _ in a })
        return pmids.compactMap { byID[$0] }
    }

    /// Looks up a PMID, DOI, or PMCID.
    public func lookup(identifier raw: String) async throws -> [ResearchArticle] {
        let id = raw.trimmed
            .replacingOccurrences(of: "https://doi.org/", with: "")
            .replacingOccurrences(of: "doi:", with: "", options: .caseInsensitive)
            .replacingOccurrences(of: "PMID:", with: "", options: .caseInsensitive).trimmed
        if id.allSatisfy(\.isNumber) { return try await fetch(pmids: [id]) }
        let term = id.hasPrefix("10.") ? "\(id)[doi]" : (id.uppercased().hasPrefix("PMC") ? "\(id)[pmcid]" : id)
        let ids = try await search(term: term, maxResults: 5, sortByDate: false)
        return try await fetch(pmids: ids)
    }

    /// Best-effort publication date from PubMed's free-form date string.
    public static func approximateDate(_ a: ResearchArticle) -> Date? {
        DateParsing.parse(a.pubDate) ?? a.pubYear.flatMap { DateParsing.parse("\($0)") }
    }

    /// Classifies study design from PubMed publication types first, then title/abstract wording.
    /// Note: derived from metadata and abstract text only, never a full-text appraisal.
    public static func classify(publicationTypes: [String], title: String, abstract: String) -> StudyType {
        let pts = Set(publicationTypes.map { $0.lowercased() })
        if pts.contains("meta-analysis") { return .metaAnalysis }
        if pts.contains("systematic review") { return .systematicReview }
        if pts.contains("randomized controlled trial") || pts.contains("equivalence trial") || pts.contains("pragmatic clinical trial") { return .rct }
        if pts.contains("practice guideline") || pts.contains("guideline") || pts.contains("consensus development conference") { return .guideline }
        if pts.contains("case reports") { return .caseReport }
        let text = (title + " " + abstract).lowercased()
        if text.contains("meta-analysis") || text.contains("meta analysis") { return .metaAnalysis }
        if text.contains("systematic review") { return .systematicReview }
        if text.contains("randomized controlled") || text.contains("randomised controlled") || text.contains("randomized clinical trial") { return .rct }
        if text.contains("case-control") || text.contains("case control") { return .caseControl }
        if text.contains("cohort") || text.contains("prospective study") || text.contains("retrospective review") || text.contains("retrospective study") { return .cohort }
        if text.contains("cross-sectional") || text.contains("survey") { return .crossSectional }
        if text.contains("case series") || text.contains("consecutive patients") { return .caseSeries }
        if text.contains("case report") || text.contains("we report a") || text.contains("we present a") { return .caseReport }
        if pts.contains("editorial") || pts.contains("comment") || pts.contains("letter") || text.contains("expert opinion") { return .expertOpinion }
        if pts.contains("review") { return .review }
        if pts.contains("journal article") { return .other }
        return .unknown
    }
}

/// Parses PubMed efetch XML (PubmedArticleSet).
final class PubMedXMLParser: NSObject, XMLParserDelegate {
    private var articles: [ResearchArticle] = []
    private var path: [String] = []
    private var text = ""
    private var pmid = "", doi: String?, title = "", abstractParts: [String] = [], journal = ""
    private var year = "", month = "", day = "", medlineDate = ""
    private var authors: [String] = [], lastName = "", initials = "", collective = ""
    private var pubTypes: [String] = [], mesh: [String] = []
    private var abstractLabel: String?
    private var currentIdType: String?

    static let inline: Set<String> = ["i", "b", "u", "sup", "sub", "em", "strong", "mml:math", "mml:mi", "mml:mo", "mml:mn", "mml:mrow", "mml:msub", "mml:msup"]

    static func parse(_ data: Data) -> [ResearchArticle] {
        let p = PubMedXMLParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.parse()
        return p.articles
    }

    func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?, qualifiedName qName: String?,
                attributes: [String: String] = [:]) {
        if Self.inline.contains(elementName) { return }
        path.append(elementName)
        text = ""
        switch elementName {
        case "PubmedArticle":
            pmid = ""; doi = nil; title = ""; abstractParts = []; journal = ""; year = ""; month = ""; day = ""; medlineDate = ""
            authors = []; pubTypes = []; mesh = []
        case "Author": lastName = ""; initials = ""; collective = ""
        case "AbstractText": abstractLabel = attributes["Label"]
        case "ArticleId", "ELocationID": currentIdType = attributes["IdType"] ?? attributes["EIdType"]
        default: break
        }
    }

    func parser(_ parser: XMLParser, foundCharacters string: String) { text += string }

    func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        if Self.inline.contains(elementName) { return }
        let value = text.collapsedWhitespace
        let parent = path.count >= 2 ? path[path.count - 2] : ""
        switch elementName {
        case "PMID" where parent == "MedlineCitation": if pmid.isEmpty { pmid = value }
        case "ArticleTitle": title = value
        case "AbstractText":
            abstractParts.append(abstractLabel.map { "\($0): \(value)" } ?? value)
        case "Title" where parent == "Journal": journal = value
        case "Year" where parent == "PubDate": year = value
        case "Month" where parent == "PubDate": month = value
        case "Day" where parent == "PubDate": day = value
        case "MedlineDate": medlineDate = value
        case "LastName": lastName = value
        case "Initials": initials = value
        case "CollectiveName": collective = value
        case "Author":
            if !lastName.isEmpty { authors.append(initials.isEmpty ? lastName : "\(lastName) \(initials)") }
            else if !collective.isEmpty { authors.append(collective) }
        case "PublicationType": pubTypes.append(value)
        case "DescriptorName": mesh.append(value)
        case "ArticleId", "ELocationID":
            if currentIdType == "doi", doi == nil, !value.isEmpty { doi = value }
        case "PubmedArticle":
            let dateString = medlineDate.isEmpty ? [year, month, day].filter { !$0.isEmpty }.joined(separator: " ") : medlineDate
            let abstract = abstractParts.joined(separator: "\n\n")
            articles.append(ResearchArticle(
                pmid: pmid, doi: doi, title: title, abstract: abstract, journal: journal, pubDate: dateString,
                pubYear: Int(year) ?? Int(medlineDate.prefix(4)), authors: authors, publicationTypes: pubTypes,
                studyType: PubMedClient.classify(publicationTypes: pubTypes, title: title, abstract: abstract),
                mesh: mesh, fetchedAt: Date()))
        default: break
        }
        path.removeLast()
        text = ""
    }
}

/// Citation export formats.
public enum CitationFormat: String, CaseIterable, Identifiable, Sendable {
    case ama = "AMA", apa = "APA", bibtex = "BibTeX", ris = "RIS"
    public var id: String { rawValue }
    public var fileExtension: String {
        switch self { case .bibtex: return "bib"; case .ris: return "ris"; default: return "txt" }
    }
}

public enum CitationExporter {
    public static func export(_ articles: [ResearchArticle], format: CitationFormat) -> String {
        articles.enumerated().map { i, a in cite(a, format: format, index: i + 1) }.joined(separator: format == .ris ? "\n" : "\n\n")
    }

    public static func cite(_ a: ResearchArticle, format: CitationFormat, index: Int = 1) -> String {
        let year = a.pubYear.map(String.init) ?? "n.d."
        switch format {
        case .ama:
            let au = a.authors.count > 6 ? a.authors.prefix(3).joined(separator: ", ") + ", et al" : a.authors.joined(separator: ", ")
            return "\(index). \(au). \(a.title.trimmingCharacters(in: CharacterSet(charactersIn: "."))). \(a.journal). \(year).\(a.doi.map { " doi:\($0)" } ?? "") PMID: \(a.pmid)"
        case .apa:
            let au = a.authors.map { name -> String in
                let parts = name.split(separator: " ")
                guard parts.count > 1 else { return name }
                let initials = parts.last!.map { "\($0)." }.joined(separator: " ")
                return "\(parts.dropLast().joined(separator: " ")), \(initials)"
            }
            let auStr = au.count > 1 ? au.dropLast().joined(separator: ", ") + ", & " + au.last! : (au.first ?? "")
            return "\(auStr) (\(year)). \(a.title) \(a.journal).\(a.doiURL.map { " \($0)" } ?? "")"
        case .bibtex:
            let key = (a.authors.first?.split(separator: " ").first.map(String.init) ?? "pmid") + year + "_" + a.pmid
            var lines = ["@article{\(key),", "  title = {\(a.title)},", "  author = {\(a.authors.joined(separator: " and "))},",
                         "  journal = {\(a.journal)},", "  year = {\(year)},", "  pmid = {\(a.pmid)},"]
            if let d = a.doi { lines.append("  doi = {\(d)},") }
            lines.append("  url = {\(a.pubmedURL)}")
            lines.append("}")
            return lines.joined(separator: "\n")
        case .ris:
            var lines = ["TY  - JOUR", "TI  - \(a.title)"]
            lines += a.authors.map { "AU  - \($0)" }
            lines += ["JO  - \(a.journal)", "PY  - \(year)", "AN  - PMID:\(a.pmid)", "UR  - \(a.pubmedURL)"]
            if let d = a.doi { lines.append("DO  - \(d)") }
            if !a.abstract.isEmpty { lines.append("AB  - \(a.abstract.replacingOccurrences(of: "\n", with: " "))") }
            lines.append("ER  - ")
            return lines.joined(separator: "\n")
        }
    }
}
