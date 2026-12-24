import Foundation
import Testing
@testable import PulseCore

func tempStore() throws -> Store {
    let path = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-test-\(UUID().uuidString).sqlite").path
    return try Store(path: path)
}

@Suite("Database")
struct DatabaseTests {
    @Test func migrationsApplyAndAreIdempotent() throws {
        let path = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-mig-\(UUID().uuidString).sqlite").path
        _ = try Store(path: path)
        let again = try Store(path: path)
        #expect(again.db.userVersion == Migrations.all.count)
    }

    @Test func insertQueryAndFullTextSearch() throws {
        let store = try tempStore()
        store.seedSourcesIfNeeded(DefaultSources.all)
        let src = try #require(store.sources().first)
        let item = FetchedItem(url: "https://example.com/a?utm_source=x", title: "APMA backs physician parity bill",
                               summary: "The association endorsed legislation.", content: "Podiatric physician recognition in Medicare.",
                               publishedAt: Date())
        let engine = IngestionEngine(store: store, secrets: StaticSecrets())
        #expect(engine.ingest([item], from: src, watchlists: []) == 1)
        // Same URL with different tracking params is a duplicate.
        let again = FetchedItem(url: "https://www.example.com/a/", title: "APMA backs physician parity bill", publishedAt: Date())
        #expect(engine.ingest([again], from: src, watchlists: []) == 0)

        var q = ArticleQuery()
        q.search = "parity"
        let hits = store.articles(q)
        #expect(hits.count == 1)
        #expect(hits[0].tags.contains("Physician recognition"))
        #expect(hits[0].entities.contains { $0.name == "APMA" })
    }

    @Test func savedAndReadState() throws {
        let store = try tempStore()
        store.seedSourcesIfNeeded(DefaultSources.all)
        let src = store.sources()[0]
        let engine = IngestionEngine(store: store, secrets: StaticSecrets())
        engine.ingest([FetchedItem(url: "https://x.org/1", title: "One story about ankle fractures in athletes", publishedAt: Date())], from: src, watchlists: [])
        let a = try #require(store.articles(ArticleQuery()).first)
        store.setSaved(a.id, true)
        store.setRead(a.id, true)
        let b = try #require(store.article(id: a.id))
        #expect(b.isSaved && b.isRead)
        #expect(store.counts().saved == 1)
    }

    /// Mark All Read must clear stories past the list limit, and respect the date range.
    @Test func markAllReadIgnoresListLimitButHonorsFilters() throws {
        let store = try tempStore()
        store.seedSourcesIfNeeded(DefaultSources.all)
        for i in 0..<12 {
            try store.db.run("""
                INSERT INTO articles(source_id, url, url_hash, title, title_key, published_at, discovered_at, category, kind, extra)
                VALUES(?,?,?,?,?,?,?,?,?,?)
                """, [store.sources()[0].id, "https://x.org/\(i)", "https://x.org/\(i)", "Story \(i)", "story \(i)",
                      Date().daysAgo(i < 8 ? 2 : 60), Date(), "research", "research", "{\"pmid\":\"\(i)\"}"])
        }
        var q = ArticleQuery()
        q.limit = 3
        #expect(store.articles(q).count == 3 && store.articleCount(q) == 12)
        #expect(store.unreadResearchPMIDs().count == 12)
        store.setResearchRead(pmid: "11")
        #expect(!store.unreadResearchPMIDs().contains("11") && store.counts().unreadTotal == 11)
        q.since = Date().daysAgo(30)
        store.markAllRead(matching: q)
        #expect(store.counts().unreadTotal == 3)   // only the older ones are left
        q.since = nil
        store.markAllRead(matching: q)
        #expect(store.counts().unreadTotal == 0)
    }

    @Test func markAllChangesReadClearsBadge() throws {
        let store = try tempStore()
        store.seedPagesIfNeeded(DefaultSources.pages)
        let pages = store.monitoredPages()
        for p in pages.prefix(2) {
            _ = store.insertChange(pageID: p.id, pageName: p.name, old: 0, new: 0, added: 1, removed: 0, significance: 1, summary: "s", diffText: "d")
        }
        #expect(store.counts().unreadChanges == 2)
        store.markAllChangesRead(pageID: pages[0].id)
        #expect(store.counts().unreadChanges == 1)
        store.markAllChangesRead()
        #expect(store.counts().unreadChanges == 0)
    }
}

@Suite("Parsing")
struct ParsingTests {
    @Test func parsesRSS() throws {
        let xml = """
        <?xml version="1.0"?><rss version="2.0"><channel><title>Test Feed</title>
        <item><title>First &amp; best</title><link>https://a.com/1</link><description><![CDATA[<p>Hello <b>world</b></p>]]></description>
        <pubDate>Tue, 08 Dec 2026 10:00:00 +0000</pubDate></item>
        <item><title>Second</title><link>https://a.com/2</link></item>
        </channel></rss>
        """
        let parsed = try FeedParser.parse(Data(xml.utf8))
        #expect(parsed.title == "Test Feed")
        #expect(parsed.entries.count == 2)
        #expect(parsed.entries[0].title == "First & best")
        #expect(parsed.entries[0].published != nil)
        #expect(parsed.entries[1].published == nil)   // undated items stay undated
        #expect(HTMLText.plain(parsed.entries[0].summary) == "Hello world")
    }

    @Test func parsesAtom() throws {
        let xml = """
        <feed xmlns="http://www.w3.org/2005/Atom"><title>Atom</title>
        <entry><title>Entry</title><link rel="alternate" href="https://b.com/e"/><updated>2026-12-01T12:00:00Z</updated><summary>S</summary></entry>
        </feed>
        """
        let parsed = try FeedParser.parse(Data(xml.utf8))
        #expect(parsed.entries.first?.link == "https://b.com/e")
        #expect(parsed.entries.first?.published != nil)
    }

    @Test func htmlTextStripsBoilerplate() {
        let html = """
        <html><head><title>T</title><script>var x=1;</script></head><body>
        <nav><a href="/">Home</a></nav><div class="cookie-banner">We use cookies</div>
        <main><h1>Certification requirements</h1><p>Candidates must submit 2 case logs.</p></main>
        <footer>© 2026 Org</footer></body></html>
        """
        let lines = HTMLText.lines(from: html)
        #expect(lines.contains("Certification requirements"))
        #expect(lines.contains("Candidates must submit 2 case logs."))
        #expect(!lines.contains { $0.contains("cookies") || $0.contains("Home") || $0.contains("var x") })
    }

    @Test func boilerplateMatchesWholeTokensOnly() {
        let html = """
        <div class="layout-2col-sidebar-left"><aside class="page-sidebar">Menu links</aside>
        <div class="card-header"><button class="accordion-toggle">ACFAS Supports Scope Bill</button></div>
        <div class="site-footer">Copyright</div></div>
        """
        let lines = HTMLText.lines(from: html)
        #expect(lines.contains("ACFAS Supports Scope Bill"))
        #expect(!lines.contains { $0.contains("Menu links") || $0.contains("Copyright") })
    }

    @Test func loginRedirectIsDetected() {
        let page = URL(string: "https://www.apma.org/advocacy/federal/")
        let login = URL(string: "https://www.apma.org/advocacy/federal/?display=login&returnURL=x")
        #expect(HTTPClient.redirectedToLogin(from: page, to: login))
        #expect(HTTPClient.redirectedToLogin(from: URL(string: "https://old.reddit.com/r/podiatry/.rss"),
                                             to: URL(string: "https://old.reddit.com/login/?dest=x")))
        #expect(!HTTPClient.redirectedToLogin(from: URL(string: "https://www.acfas.org/news"),
                                              to: URL(string: "https://www.acfas.org/professional-resources/latest-news")))
        #expect(FetchError.loginRequired("x").isRestriction)
    }

    @Test func robotsRules() {
        let r = RobotsRules.parse("User-agent: *\nDisallow: /private\nAllow: /private/ok\n", agent: "PodiatryPulse")
        #expect(r.allows("/news"))
        #expect(!r.allows("/private/x"))
        #expect(r.allows("/private/ok/page"))
    }

    @Test func mimeQuotedPrintableAndHeaders() {
        let raw = """
        From: News <bblock@podiatricnews.com>\r
        Subject: =?utf-8?Q?Podiatric_News_=E2=80=93_Dec?=\r
        Message-ID: <abc@x>\r
        Content-Type: text/html; charset="utf-8"\r
        Content-Transfer-Encoding: quoted-printable\r
        \r
        <p>Caf=C3=A9 story <a href=3D"https://x.com/s">A long enough headline for the newsletter</a></p>\r
        """
        let m = MIMEMessage.parse(Data(raw.utf8))
        #expect(m.subject == "Podiatric News – Dec")
        #expect(m.messageID == "abc@x")
        #expect(m.html?.contains("Café") == true)
    }

    @Test func ftsQuerySanitises() {
        #expect(Search.ftsQuery("scope practice") == "\"scope\"* \"practice\"*")
        #expect(Search.ftsQuery("\"board certification\" -abpm") == "\"board certification\" NOT \"abpm\"*")
        #expect(Search.ftsQuery("OR") == "\"\"")
    }
}

@Suite("Intelligence")
struct IntelligenceTests {
    @Test func dedupTitleSimilarity() {
        let a = Dedup.titleKey("CMS finalizes 2027 physician fee schedule with conversion factor cut - Becker's")
        let b = Dedup.titleKey("CMS Finalizes 2027 Physician Fee Schedule, Conversion Factor Cut")
        #expect(Dedup.similarity(a, b) >= 0.6)
        #expect(Dedup.findDuplicate(key: b, among: [(1, a, "s")]) == 1)
        #expect(Dedup.findDuplicate(key: Dedup.titleKey("Bunion study"), among: [(1, a, "s")]) == nil)
    }

    @Test func canonicalURLDropsTracking() {
        #expect(Dedup.canonicalURL("http://www.Example.com/x/?utm_source=a&id=2#frag") == "https://example.com/x/?id=2")
    }

    @Test func scoringIsTransparentAndRecencyAware() {
        let s = RelevanceScorer(interestKeywords: ["ABFAS"])
        let (fresh, parts) = s.score(title: "ABFAS changes board certification case requirements", text: "podiatric surgeons",
                                     tags: ["Board certification"], entities: [Entity(name: "ABFAS", type: "organization")],
                                     category: .politics, publishedAt: Date(), sourceReliability: 0.8, watchlistHits: 1)
        let (old, _) = s.score(title: "ABFAS changes board certification case requirements", text: "podiatric surgeons",
                               tags: ["Board certification"], entities: [Entity(name: "ABFAS", type: "organization")],
                               category: .politics, publishedAt: Date().daysAgo(60), sourceReliability: 0.8, watchlistHits: 1)
        #expect(fresh > old)
        #expect(parts.count == 6)
        #expect(parts.allSatisfy { !$0.reason.isEmpty })
        let (undated, _) = s.score(title: "x", text: "", tags: [], entities: [], category: .general, publishedAt: nil,
                                   sourceReliability: 0.5, watchlistHits: 0)
        #expect(undated < fresh)
    }

    @Test func taxonomyAndEntities() {
        let text = "Dr. Jane Smith said the Indiana legislature passed a scope of practice bill opposed by AOFAS; Paragon 28 launched an implant."
        let tags = Taxonomy.tags(for: text)
        #expect(tags.contains("Scope of practice"))
        let ents = EntityExtractor.extract(text)
        #expect(ents.contains { $0.type == "person" && $0.name.contains("Smith") })
        #expect(ents.contains { $0.name == "AOFAS" })
        #expect(ents.contains { $0.name == "Paragon 28" })
        #expect(!EntityExtractor.personNames("Dr. Scholl's inserts").contains { $0.contains("Scholl") })
    }

    @Test func watchlistMatching() {
        let w = Watchlist(name: "Indiana", keywords: ["indiana+podiatr"], excluded: ["veterinary"])
        #expect(WatchlistMatcher.matches(w, title: "Indiana podiatrist hiring", text: "", sourceID: "s", category: .employment, entities: [], relevance: 50))
        #expect(!WatchlistMatcher.matches(w, title: "Indiana hiring", text: "", sourceID: "s", category: .employment, entities: [], relevance: 50))
        #expect(!WatchlistMatcher.matches(w, title: "Indiana podiatrist veterinary", text: "", sourceID: "s", category: .employment, entities: [], relevance: 50))
    }

    @Test func studyTypeClassification() {
        #expect(PubMedClient.classify(publicationTypes: ["Journal Article", "Meta-Analysis"], title: "", abstract: "") == .metaAnalysis)
        #expect(PubMedClient.classify(publicationTypes: ["Journal Article"], title: "A randomized controlled trial of offloading", abstract: "") == .rct)
        #expect(PubMedClient.classify(publicationTypes: ["Case Reports"], title: "", abstract: "") == .caseReport)
        #expect(PubMedClient.classify(publicationTypes: ["Journal Article"], title: "Retrospective cohort of Lapidus", abstract: "") == .cohort)
    }

    @Test func trendDetection() {
        let t = TrendDetector.trends(current: ["Private equity": 9, "Medicare": 4], baseline: ["Private equity": 3, "Medicare": 12])
        #expect(t.first?.term == "Private equity")
        #expect(!t.contains { $0.term == "Medicare" })
    }

    @Test func citationValidationRemovesPhantomRefs() {
        let out = DigestBuilder.validateCitations("Claim one [1]. Claim two [7]. Both [2, 9].", maxRef: 3)
        #expect(out == "Claim one [1]. Claim two . Both [2].")
    }
}

@Suite("Monitoring")
struct MonitoringTests {
    @Test func diffFindsAdditionsAndRemovals() {
        let ops = TextDiff.diff(["a", "b", "c"], ["a", "x", "c", "d"])
        #expect(ops.contains(.removed("b")))
        #expect(ops.contains(.added("x")))
        #expect(ops.contains(.added("d")))
        let rows = TextDiff.sideBySide(ops)
        #expect(rows.contains { $0.kind == .changed && $0.left == "b" && $0.right == "x" })
    }

    @Test func dateOnlyChangesAreIgnored() {
        let old = ["Board policy", "Updated on Jan 5, 2026 by staff member", "Applicants must submit logs"]
        let new = ["Board policy", "Updated on Feb 9, 2026 by staff member", "Applicants must submit logs"]
        #expect(ChangeDetector.stableHash(old) == ChangeDetector.stableHash(new))
        let a = ChangeDetector.assess(old: old, new: new)
        #expect(a.added.isEmpty && a.removed.isEmpty)
    }

    @Test func substantiveChangeScoresHigher() {
        let base = (0..<20).map { "Line \($0) of the certification page" }
        var changed = base
        changed[5] = "Candidates must now submit 100 case logs before the new deadline effective March 2027"
        let sig = ChangeDetector.assess(old: base, new: changed).significance
        var trivial = base
        trivial[5] = "Line 5 of the certification page!"
        let triv = ChangeDetector.assess(old: base, new: trivial).significance
        #expect(sig > triv)
    }

    @Test func normalizeDropsNoise() {
        let html = "<body><p>Skip to main content</p><p>Policy text here</p><p>© 2026 APMA</p><p>Last updated 12/01/2026</p></body>"
        let lines = ChangeDetector.normalize(html: html)
        #expect(lines == ["Policy text here"])
    }
}

@Suite("Export")
struct ExportTests {
    let sample = ResearchArticle(pmid: "123", doi: "10.1/abc", title: "Early weightbearing after ankle fracture.", abstract: "Background.",
                                 journal: "J Foot Ankle Surg", pubDate: "2026 Nov", pubYear: 2026, authors: ["Smith J", "Doe A"],
                                 publicationTypes: ["Randomized Controlled Trial"], studyType: .rct, mesh: [], fetchedAt: Date())

    @Test func citationFormats() {
        #expect(CitationExporter.cite(sample, format: .ris).contains("TY  - JOUR"))
        #expect(CitationExporter.cite(sample, format: .bibtex).contains("doi = {10.1/abc}"))
        #expect(CitationExporter.cite(sample, format: .ama).contains("PMID: 123"))
    }

    @Test func digestHTMLAndPlainText() {
        let md = "# Title\n\n## Section\n\n- **Bold** item [1]\n  - *Why:* reason\n\n1. Source — <https://x.com>"
        let html = DigestExporter.html(md)
        #expect(html.contains("<h2>Section</h2>"))
        #expect(html.contains("<strong>Bold</strong>"))
        #expect(html.contains("href=\"https://x.com\""))
        let txt = DigestExporter.plainText(md)
        #expect(!txt.contains("**"))
    }

    @Test func pubmedQueryBuilder() {
        var f = PubMedClient.Filters()
        f.journal = "Foot Ankle Int"
        f.studyTypes = [.rct]
        f.fromYear = 2020
        let q = PubMedClient.buildQuery("lapidus", filters: f)
        #expect(q.contains("(lapidus)"))
        #expect(q.contains("\"Foot Ankle Int\"[ta]"))
        #expect(q.contains("randomized controlled trial[pt]"))
        #expect(q.contains("2020"))
    }
}

@Suite("Reddit")
struct RedditTests {
    @Test func tokenParsing() throws {
        let now = Date(timeIntervalSince1970: 1_000_000)
        let ok = Data(#"{"access_token":"abc123","token_type":"bearer","expires_in":86400,"scope":"*"}"#.utf8)
        let t = try RedditAPI.parseToken(ok, now: now)
        #expect(t.accessToken == "abc123")
        #expect(t.expiresAt == now.addingTimeInterval(86400))
        #expect(t.isValid(at: now))
        #expect(!t.isValid(at: now.addingTimeInterval(86400)))

        let bad = Data(#"{"error":"invalid_grant"}"#.utf8)
        do {
            _ = try RedditAPI.parseToken(bad)
            Issue.record("invalid_grant should throw")
        } catch let e as FetchError {
            #expect(e.isRestriction)
        }
        #expect(throws: FetchError.self) { try RedditAPI.parseToken(Data("not json".utf8)) }
    }

    @Test func listingParsing() throws {
        let json = #"""
        {"kind":"Listing","data":{"children":[
          {"kind":"t3","data":{"title":"Dr. Jane Smith &amp; residency match","selftext":"Anyone hear from Dr. Jane Smith about PMSR?",
            "permalink":"/r/podiatry/comments/abc/x/","author":"footdoc","created_utc":1765900000,"subreddit":"podiatry",
            "num_comments":12,"score":40,"thumbnail":"self","url":"https://www.reddit.com/r/podiatry/comments/abc/x/",
            "preview":{"images":[{"source":{"url":"https://preview.redd.it/a.jpg?width=640&amp;s=xyz"}}]}}},
          {"kind":"t3","data":{"title":"","permalink":"/r/podiatry/comments/def/"}}
        ]}}
        """#
        let items = try RedditAPI.parseListing(Data(json.utf8))
        #expect(items.count == 1)
        let i = try #require(items.first)
        #expect(i.title == "Dr. Jane Smith & residency match")
        #expect(i.url == "https://www.reddit.com/r/podiatry/comments/abc/x/")
        #expect(i.kind == .discussion)
        #expect(i.author == "u/footdoc")
        #expect(i.publishedAt == Date(timeIntervalSince1970: 1765900000))
        #expect(i.extra["comments"] == "12")
        #expect(i.imageURL == "https://preview.redd.it/a.jpg?width=640&s=xyz")
        // Names-mentioned tagging still works off the person-name extractor.
        #expect(!EntityExtractor.personNames(i.title + " " + i.content).isEmpty)
    }

    @Test func feedTokenURLAndRouting() {
        let u = RedditAPI.tokenizedFeedURL("https://www.reddit.com/r/podiatry/new/.rss", token: "tok", user: "me")
        #expect(u == "https://www.reddit.com/r/podiatry/new/.rss?feed=tok&user=me")
        #expect(RedditAdapter.route(secrets: StaticSecrets()) == .anonymous)
        #expect(RedditAdapter.route(secrets: StaticSecrets([RedditSecrets.feedToken: "t", RedditSecrets.feedUser: "u"])) == .feedToken)
        let all = StaticSecrets([RedditSecrets.clientID: "i", RedditSecrets.clientSecret: "s", RedditSecrets.username: "u",
                                 RedditSecrets.password: "p", RedditSecrets.feedToken: "t", RedditSecrets.feedUser: "u"])
        #expect(RedditAdapter.route(secrets: all) == .oauth)
        #expect(RedditAPI.userAgent(username: "footdoc") == "macos:com.soleintelligence.podiatrypulse:v1.0 (by /u/footdoc)")
    }
}

@Suite("Images")
struct ImageTests {
    @Test func feedMediaIsParsed() throws {
        let rss = """
        <rss xmlns:media="http://search.yahoo.com/mrss/"><channel><title>T</title>
        <item><title>A</title><link>https://ex.com/a</link><media:thumbnail url="https://ex.com/t.jpg"/><media:content url="https://ex.com/big.jpg" medium="image"/></item>
        <item><title>B</title><link>https://ex.com/b</link><enclosure url="https://ex.com/b.png" type="image/png" length="1"/></item>
        <item><title>C</title><link>https://ex.com/c</link><description><![CDATA[<img src="https://ex.com/pixel.gif"><p>x</p><img src="https://ex.com/c.jpg">]]></description></item>
        <item><title>D</title><link>https://news.google.com/rss/articles/x</link><source url="https://www.podiatrytoday.com">Podiatry Today</source></item>
        </channel></rss>
        """
        let entries = try FeedParser.parse(Data(rss.utf8)).entries
        #expect(entries.map(\.imageURL) == ["https://ex.com/big.jpg", "https://ex.com/b.png", "https://ex.com/c.jpg", nil])
        #expect(entries[3].sourceURL == "https://www.podiatrytoday.com")
    }

    @Test func ogImageIsFound() {
        let html = """
        <html><head><meta name="twitter:image" content="https://cdn.ex.com/tw.jpg">
        <meta content="/img/og.jpg" property="og:image"></head></html>
        """
        #expect(ImageFetcher.metaImage(in: html, base: URL(string: "https://www.ex.com/news/1")) == "https://www.ex.com/img/og.jpg")
        #expect(ImageFetcher.metaImage(in: "<meta name=\"twitter:image\" content=\"https://a.com/t.png\">", base: nil) == "https://a.com/t.png")
        #expect(ImageFetcher.metaImage(in: "<p>none</p>", base: nil) == nil)
    }

    @Test func cachePrunesOldestOverCap() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-img-\(UUID().uuidString)")
        let cache = ImageCache(directory: dir, maxBytes: 25_000)
        var paths: [String] = []
        for i in 0..<4 {
            paths.append(try cache.store(Data(repeating: UInt8(i), count: 10_000), for: "https://ex.com/\(i).jpg", contentType: "image/jpeg"))
            try FileManager.default.setAttributes([.modificationDate: Date(timeIntervalSinceNow: Double(i) * 60)], ofItemAtPath: paths[i])
        }
        let stray = try cache.store(Data(count: 10), for: "https://ex.com/stray.png", contentType: "image/png")
        let deleted = cache.prune(referenced: Set(paths))
        #expect(!FileManager.default.fileExists(atPath: stray), "unreferenced file should be removed: \(deleted)")
        #expect(cache.totalBytes <= 20_000)
        #expect(FileManager.default.fileExists(atPath: paths[3]))
        try? FileManager.default.removeItem(at: dir)
    }

    @Test func publisherHostSkipsGoogleNews() throws {
        let store = try Store(path: ":memory:")
        store.seedSourcesIfNeeded(DefaultSources.all)
        let item = FetchedItem(url: "https://news.google.com/rss/articles/x", title: "T", extra: ["publisherURL": "https://www.podiatrytoday.com"],
                               imageURL: "https://ex.com/i.jpg")
        let id = try store.insertArticle(Store.NewArticle(sourceID: "news.podiatry", sourceName: "x", item: item, urlHash: "h1", titleKey: "t",
                                                          category: .general, tags: [], entities: [], relevance: 10, breakdown: [], duplicateOf: nil))
        let a = try #require(store.article(id: id))
        #expect(a.publisherHost == "podiatrytoday.com")
        #expect(a.imageURL == "https://ex.com/i.jpg")
        #expect(store.articlesNeedingImages(limit: 5).map(\.id) == [id])
        store.setImage(id, url: nil, path: "/tmp/x.jpg")
        #expect(store.articlesNeedingImages(limit: 5).isEmpty)
        #expect(store.article(id: id)?.imagePath == "/tmp/x.jpg")
    }
}

@Suite("Card summaries")
struct CardSummaryTests {
    func article(title: String, summary: String, publisher: String) throws -> Article {
        let store = try Store(path: ":memory:")
        store.seedSourcesIfNeeded(DefaultSources.all)
        let item = FetchedItem(url: "https://news.google.com/rss/articles/y", title: title, summary: summary, extra: ["publisher": publisher])
        let id = try store.insertArticle(Store.NewArticle(sourceID: "news.podiatry", sourceName: "Google News", item: item, urlHash: "h2", titleKey: "k",
                                                          category: .general, tags: [], entities: [], relevance: 10, breakdown: [], duplicateOf: nil))
        return try #require(store.article(id: id))
    }

    @Test func headlineEchoIsDropped() throws {
        let a = try article(title: "CMS finalizes 2027 fee schedule", summary: "CMS finalizes 2027 fee schedule  Healio", publisher: "Healio")
        #expect(a.cardSummary.isEmpty)
    }

    @Test func realSummaryIsKept() throws {
        let a = try article(title: "CMS finalizes 2027 fee schedule", summary: "The final rule cuts the conversion factor by 2.8 percent.", publisher: "Healio")
        #expect(a.cardSummary == "The final rule cuts the conversion factor by 2.8 percent.")
    }
}

@Suite("Freshness")
struct FreshnessTests {
    @Test func oldYearHeadlinesAreNotBreaking() throws {
        let store = try Store(path: ":memory:")
        store.seedSourcesIfNeeded(DefaultSources.all)
        let year = Calendar.current.component(.year, from: Date())
        func insert(_ title: String, _ hash: String) throws -> Article {
            let item = FetchedItem(url: "https://ex.com/\(hash)", title: title, publishedAt: Date().addingTimeInterval(-3600))
            let id = try store.insertArticle(Store.NewArticle(sourceID: "news.podiatry", sourceName: "x", item: item, urlHash: hash, titleKey: hash,
                                                              category: .general, tags: [], entities: [], relevance: 10, breakdown: [], duplicateOf: nil))
            return try #require(store.article(id: id))
        }
        let old = try insert("CMS Releases Final 2008 Medicare Physician Fee Schedule", "a")
        #expect(old.headlineLooksOld)
        #expect(!old.isBreaking)
        let current = try insert("\(year + 1) Medicare Physician Fee Schedule changes", "b")
        #expect(!current.headlineLooksOld)
        #expect(current.isBreaking)
        let noYear = try insert("APMA names new president", "c")
        #expect(noYear.isBreaking)
    }
}

@Suite("Digest HTML")
struct DigestHTMLTests {
    @Test func imagesRenderInsideTheirItem() {
        let md = "## Major\n- **Story** — Source, Dec 1. Text [1]\n  ![](https://ex.com/a.jpg)\n- **Next** [2]"
        let html = DigestExporter.html(md)
        #expect(html.contains("<li><strong>Story</strong>"))
        #expect(html.contains("<figure><img src=\"https://ex.com/a.jpg\" alt=\"\" loading=\"lazy\"></figure></li>"))
        #expect(!html.contains("!["))
    }
}

@Suite("State shapes")
struct StateShapeTests {
    @Test func loadsFiftyStatesAndDC() {
        let all = StateShapes.all
        #expect(all.count == 51)
        #expect(Set(all.map(\.abbr)).count == 51)
        #expect(all.contains { $0.abbr == "DC" })
        for s in all {
            #expect(!s.rings.isEmpty, "\(s.name) has no outline")
            for ring in s.rings { for p in ring {
                #expect(p.x >= -60 && p.x <= 975 && p.y >= 0 && p.y <= 610)
            } }
        }
    }

    @Test func insetsAndMainlandAreWhereExpected() throws {
        let ak = try #require(StateShapes.all.first { $0.abbr == "AK" })
        let me = try #require(StateShapes.all.first { $0.abbr == "ME" })
        let tx = try #require(StateShapes.all.first { $0.abbr == "TX" })
        #expect(ak.labelPoint.y > 400)        // Alaska is inset bottom-left
        #expect(me.labelPoint.x > 850)        // Maine is far right
        #expect(tx.labelPoint.y > 350 && tx.labelPoint.x > 350 && tx.labelPoint.x < 600)
    }
}
