import Foundation

/// Everything an adapter may need at fetch time.
public struct AdapterContext: Sendable {
    public var http: HTTPClient
    public var secrets: SecretsProvider
    public var store: Store
    /// Present when AI is configured; adapters may use it (e.g. to split newsletters into stories).
    public var ai: AIAnalyzer?

    public init(http: HTTPClient, secrets: SecretsProvider, store: Store, ai: AIAnalyzer? = nil) {
        self.http = http; self.secrets = secrets; self.store = store; self.ai = ai
    }
}

/// Supplies API keys / passwords (Keychain-backed in the app, in-memory in tests).
public protocol SecretsProvider: Sendable {
    func secret(_ name: String) -> String?
}

public struct StaticSecrets: SecretsProvider {
    public var values: [String: String]
    public init(_ values: [String: String] = [:]) { self.values = values }
    public func secret(_ name: String) -> String? { values[name] }
}

/// A source adapter turns one configured source into fetched items. Adding a new kind of website = one new adapter.
public protocol SourceAdapter: Sendable {
    func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem]
}

public enum AdapterRegistry {
    public static func adapter(for kind: SourceKind) -> SourceAdapter? {
        switch kind {
        case .rss: return RSSAdapter()
        case .pubmed: return PubMedAdapter()
        case .federalRegister: return FederalRegisterAdapter()
        case .congress: return CongressAdapter()
        case .openFDA: return OpenFDAAdapter()
        case .legiscan: return LegiScanAdapter()
        case .linkList: return LinkListAdapter()
        case .email: return EmailNewsletterAdapter()
        case .reddit: return RedditAdapter()
        case .webpage: return nil   // handled by PageMonitor
        }
    }
}

// MARK: - RSS / Atom

public struct RSSAdapter: SourceAdapter {
    public init() {}

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let (data, _) = try await ctx.http.get(source.url, headers: ["Accept": "application/rss+xml, application/atom+xml, application/xml;q=0.9, */*;q=0.5"])
        let parsed = try FeedParser.parse(data)
        let kind = ArticleKind(rawValue: source.config["itemKind"] ?? "") ?? (source.category == .discussion ? .discussion : .news)
        let requireTerms = (source.config["requireAny"] ?? "").split(separator: ",").map { $0.trimmed.lowercased() }.filter { !$0.isEmpty }
        return parsed.entries.compactMap { e in
            var title = e.title
            var extra: [String: String] = [:]
            // Google News titles end with " - Publisher".
            if source.url.contains("news.google.com"), let r = title.range(of: " - ", options: .backwards) {
                extra["publisher"] = String(title[r.upperBound...])
                title = String(title[..<r.lowerBound])
            }
            let body = e.content.isEmpty ? e.summary : e.content
            let summary = HTMLText.plain(e.summary.isEmpty ? e.content : e.summary, limit: 700)
            let content = HTMLText.text(from: body)
            if !requireTerms.isEmpty {
                let hay = (title + " " + content).lowercased()
                guard requireTerms.contains(where: { hay.contains($0) }) else { return nil }
            }
            if let s = e.sourceURL { extra["publisherURL"] = s }
            return FetchedItem(url: e.link, title: title.isEmpty ? "(untitled)" : title, summary: summary,
                               content: content, author: e.author, publishedAt: e.published, kind: kind, extra: extra,
                               imageURL: e.imageURL)
        }
    }
}

// MARK: - PubMed

public struct PubMedAdapter: SourceAdapter {
    public init() {}

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let term = source.config["term"] ?? source.url
        let days = Int(source.config["days"] ?? "") ?? 14
        let client = PubMedClient(http: ctx.http, apiKey: ctx.secrets.secret("ncbi.apiKey"))
        let pmids = try await client.search(term: term, maxResults: Int(source.config["max"] ?? "") ?? 60, relDays: days, sortByDate: true)
        let articles = try await client.fetch(pmids: pmids)
        for a in articles { ctx.store.upsertResearch(a) }
        return articles.map { a in
            let date = PubMedClient.approximateDate(a)
            return FetchedItem(url: a.pubmedURL, title: a.title, summary: a.abstract.truncated(700), content: a.abstract,
                               author: a.firstAuthorEtAl, publishedAt: date, kind: .research, categoryHint: .research,
                               extra: ["pmid": a.pmid, "journal": a.journal, "studyType": a.studyType.rawValue, "doi": a.doi ?? ""])
        }
    }
}

// MARK: - Federal Register

public struct FederalRegisterAdapter: SourceAdapter {
    public init() {}

    struct Response: Decodable {
        struct Doc: Decodable {
            let title: String?
            let abstract: String?
            let html_url: String?
            let publication_date: String?
            let type: String?
            let document_number: String?
            let comments_close_on: String?
            let agencies: [Agency]?
        }
        struct Agency: Decodable { let name: String? }
        let results: [Doc]?
    }

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let term = source.config["term"] ?? "podiatrist OR podiatric OR podiatry"
        var comps = URLComponents(string: "https://www.federalregister.gov/api/v1/documents.json")!
        var items: [URLQueryItem] = [
            URLQueryItem(name: "conditions[term]", value: term),
            URLQueryItem(name: "order", value: "newest"),
            URLQueryItem(name: "per_page", value: source.config["max"] ?? "40"),
        ]
        for f in ["title", "abstract", "html_url", "publication_date", "type", "document_number", "comments_close_on", "agencies"] {
            items.append(URLQueryItem(name: "fields[]", value: f))
        }
        if let agency = source.config["agency"], !agency.isEmpty {
            items.append(URLQueryItem(name: "conditions[agencies][]", value: agency))
        }
        comps.queryItems = items
        let (data, _) = try await ctx.http.get(comps.url!.absoluteString)
        guard let resp = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.parse("Federal Register JSON") }
        return (resp.results ?? []).compactMap { d in
            guard let url = d.html_url, let title = d.title else { return nil }
            let agencies = (d.agencies ?? []).compactMap(\.name).joined(separator: ", ")
            var extra = ["documentType": d.type ?? "", "agencies": agencies, "documentNumber": d.document_number ?? ""]
            if let c = d.comments_close_on { extra["commentsClose"] = c }
            let summary = [d.type.map { "\($0)." } ?? "", agencies.isEmpty ? "" : "Agencies: \(agencies).", d.abstract ?? ""]
                .filter { !$0.isEmpty }.joined(separator: " ")
            return FetchedItem(url: url, title: title, summary: summary.truncated(800), content: d.abstract ?? "",
                               publishedAt: DateParsing.parse(d.publication_date), kind: .regulation,
                               eventDate: DateParsing.parse(d.comments_close_on), categoryHint: .legislation, extra: extra)
        }
    }
}

// MARK: - Congress.gov

public struct CongressAdapter: SourceAdapter {
    public init() {}

    struct Response: Decodable {
        struct Bill: Decodable {
            let congress: Int?
            let type: String?
            let number: String?
            let title: String?
            let updateDate: String?
            let latestAction: Action?
        }
        struct Action: Decodable { let actionDate: String?; let text: String? }
        let bills: [Bill]?
    }

    static let typeSlug: [String: String] = [
        "HR": "house-bill", "S": "senate-bill", "HRES": "house-resolution", "SRES": "senate-resolution",
        "HJRES": "house-joint-resolution", "SJRES": "senate-joint-resolution",
        "HCONRES": "house-concurrent-resolution", "SCONRES": "senate-concurrent-resolution",
    ]

    static let defaultKeywords = "podiatr,foot and ankle,diabetic foot,physician fee schedule,medicare physician,physician payment,"
        + "scope of practice,coverage determination,skin substitute,wound care,therapeutic shoe"

    static func ordinal(_ n: Int) -> String {
        let suffix: String
        switch (n % 100, n % 10) {
        case (11...13, _): suffix = "th"
        case (_, 1): suffix = "st"
        case (_, 2): suffix = "nd"
        case (_, 3): suffix = "rd"
        default: suffix = "th"
        }
        return "\(n)\(suffix)"
    }

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let key = ctx.secrets.secret("congress.apiKey").flatMap { $0.isEmpty ? nil : $0 } ?? "DEMO_KEY"
        let keywords = (source.config["keywords"] ?? Self.defaultKeywords)
            .split(separator: ",").map { $0.trimmed.lowercased() }.filter { !$0.isEmpty }
        // The API has no title search, so scan recently updated bills page by page (250 per page) until the
        // window passes `days` or `pages` is reached. Podiatry-relevant bills are rare in any single page.
        let maxPages = max(1, Int(source.config["pages"] ?? "") ?? 4)
        let windowStart = Date().daysAgo(Int(source.config["days"] ?? "") ?? 30)
        var bills: [Response.Bill] = []
        var seen = Set<String>()
        for page in 0..<maxPages {
            let url = "https://api.congress.gov/v3/bill?format=json&limit=250&offset=\(page * 250)&sort=updateDate+desc&api_key=\(key)"
            let (data, _) = try await ctx.http.get(url)
            guard let resp = try? JSONDecoder().decode(Response.self, from: data) else { throw FetchError.parse("Congress.gov JSON") }
            let batch = resp.bills ?? []
            for b in batch where seen.insert("\(b.congress ?? 0)-\(b.type ?? "")-\(b.number ?? "")").inserted { bills.append(b) }
            guard batch.count == 250, let oldest = batch.last?.updateDate.flatMap({ DateParsing.parse($0) }), oldest > windowStart else { break }
        }
        return bills.compactMap { b in
            guard let title = b.title, let congress = b.congress, let type = b.type, let number = b.number else { return nil }
            let lower = title.lowercased()
            guard keywords.contains(where: { lower.contains($0) }) else { return nil }
            let slug = Self.typeSlug[type.uppercased()] ?? "bill"
            let link = "https://www.congress.gov/bill/\(Self.ordinal(congress))-congress/\(slug)/\(number)"
            let action = b.latestAction.map { "Latest action (\($0.actionDate ?? "?")): \($0.text ?? "")" } ?? ""
            return FetchedItem(url: link, title: "\(type.uppercased()) \(number): \(title)", summary: action, content: action,
                               publishedAt: DateParsing.parse(b.latestAction?.actionDate ?? b.updateDate), kind: .regulation,
                               categoryHint: .legislation, extra: ["congress": "\(congress)"])
        }
    }
}

// MARK: - openFDA

public struct OpenFDAAdapter: SourceAdapter {
    public init() {}

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let endpoint = source.config["endpoint"] ?? "device/recall"
        let search = source.config["search"] ?? "product_description:(ankle OR foot OR toe OR hallux OR calcaneal OR metatarsal)"
        let sort = endpoint == "device/510k" ? "decision_date:desc" : "event_date_initiated:desc"
        var comps = URLComponents(string: "https://api.fda.gov/\(endpoint).json")!
        var q = [URLQueryItem(name: "search", value: search), URLQueryItem(name: "limit", value: "40"), URLQueryItem(name: "sort", value: sort)]
        if let k = ctx.secrets.secret("openfda.apiKey"), !k.isEmpty { q.append(URLQueryItem(name: "api_key", value: k)) }
        comps.queryItems = q
        let (data, _) = try await ctx.http.get(comps.url!.absoluteString)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any],
              let results = obj["results"] as? [[String: Any]] else { throw FetchError.parse("openFDA JSON") }
        return results.compactMap { r in
            func s(_ k: String) -> String { (r[k] as? String) ?? "" }
            if endpoint == "device/510k" {
                let k = s("k_number")
                guard !k.isEmpty else { return nil }
                let title = "510(k) \(k): \(s("device_name")) — \(s("applicant"))"
                let summary = "FDA 510(k) decision \(s("decision_description")) on \(s("decision_date")). Product code \(s("product_code")). Applicant: \(s("applicant"))."
                return FetchedItem(url: "https://www.accessdata.fda.gov/scripts/cdrh/cfdocs/cfpmn/pmn.cfm?ID=\(k)", title: title,
                                   summary: summary, content: summary, publishedAt: DateParsing.parse(s("decision_date")),
                                   kind: .news, categoryHint: .industry, extra: ["fda": "510k"])
            } else {
                let id = (r["cfres_id"] as? String) ?? (r["res_event_number"] as? String) ?? ""
                guard !id.isEmpty else { return nil }
                let firm = s("recalling_firm")
                let product = s("product_description").collapsedWhitespace
                let title = "Device recall: \(product.truncated(110))" + (firm.isEmpty ? "" : " (\(firm))")
                let summary = "Reason: \(s("reason_for_recall").collapsedWhitespace) Status: \(s("recall_status")). Class: \(s("product_res_number").isEmpty ? "n/a" : s("product_res_number"))."
                let raw = s("event_date_initiated")
                let date = raw.count == 8 ? DateParsing.parse("\(raw.prefix(4))-\(raw.dropFirst(4).prefix(2))-\(raw.suffix(2))") : DateParsing.parse(raw)
                return FetchedItem(url: "https://www.accessdata.fda.gov/scripts/cdrh/cfdocs/cfRES/res.cfm?id=\(id)", title: title,
                                   summary: summary.truncated(700), content: summary, publishedAt: date, kind: .news,
                                   categoryHint: .industry, extra: ["fda": "recall", "firm": firm])
            }
        }
    }
}

// MARK: - LegiScan (state legislation)

public struct LegiScanAdapter: SourceAdapter {
    public init() {}

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        guard let key = ctx.secrets.secret("legiscan.apiKey"), !key.isEmpty else {
            throw FetchError.missingCredential("LegiScan API key (free at legiscan.com) — add it in Settings › Integrations")
        }
        let query = source.config["query"] ?? "podiatr*"
        var comps = URLComponents(string: "https://api.legiscan.com/")!
        comps.queryItems = [URLQueryItem(name: "key", value: key), URLQueryItem(name: "op", value: "getSearch"),
                            URLQueryItem(name: "state", value: source.config["state"] ?? "ALL"), URLQueryItem(name: "query", value: query)]
        let (data, _) = try await ctx.http.get(comps.url!.absoluteString)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw FetchError.parse("LegiScan JSON") }
        if (obj["status"] as? String) != "OK" { throw FetchError.parse("LegiScan status \(obj["status"] ?? "unknown")") }
        guard let result = obj["searchresult"] as? [String: Any] else { return [] }
        return result.values.compactMap { v -> FetchedItem? in
            guard let b = v as? [String: Any], let url = b["url"] as? String, let title = b["title"] as? String else { return nil }
            let state = (b["state"] as? String) ?? ""
            let number = (b["bill_number"] as? String) ?? ""
            let action = (b["last_action"] as? String) ?? ""
            let date = (b["last_action_date"] as? String) ?? ""
            return FetchedItem(url: url, title: "\(state) \(number): \(title)", summary: "Last action (\(date)): \(action)",
                               content: action, publishedAt: DateParsing.parse(date), kind: .regulation, categoryHint: .legislation,
                               extra: ["state": state, "bill": number])
        }
    }
}

// MARK: - Link-list scraping (news pages without feeds)

public struct LinkListAdapter: SourceAdapter {
    public init() {}

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        // Always honours robots.txt.
        let html = try await ctx.http.getString(source.url, respectRobots: true)
        let base = URL(string: source.url)
        let host = base?.host?.replacingOccurrences(of: "www.", with: "")
        let pathFilters = (source.config["pathContains"] ?? "").split(separator: ",").map { $0.trimmed.lowercased() }.filter { !$0.isEmpty }
        let minText = Int(source.config["minTextLength"] ?? "") ?? 24
        let kind = ArticleKind(rawValue: source.config["itemKind"] ?? "") ?? (source.category == .discussion ? .discussion : .news)
        var seen = Set<String>()
        var out: [FetchedItem] = []
        for link in HTMLText.links(from: html, baseURL: base, stripBoilerplate: true) {
            guard let u = URL(string: link.href), u.scheme?.hasPrefix("http") == true else { continue }
            if let h = host, u.host?.replacingOccurrences(of: "www.", with: "") != h, source.config["allowExternal"] != "1" { continue }
            let path = u.path.lowercased()
            if !pathFilters.isEmpty && !pathFilters.contains(where: { path.contains($0) }) { continue }
            if link.text.count < minText || link.text.count > 220 { continue }
            if ["read more", "learn more", "click here", "view all", "more news"].contains(link.text.lowercased()) { continue }
            let canon = Dedup.canonicalURL(link.href)
            guard seen.insert(canon).inserted else { continue }
            out.append(FetchedItem(url: link.href, title: link.text, summary: "", publishedAt: nil, kind: kind))
            if out.count >= 40 { break }
        }
        if out.isEmpty { throw FetchError.parse("No article links found on page (layout may have changed)") }
        return out
    }
}
