import Foundation

/// Filters for article queries.
public struct ArticleQuery: Sendable {
    public var categories: [IntelCategory] = []
    public var sourceIDs: [String] = []
    public var kinds: [ArticleKind] = []
    public var savedOnly = false
    public var unreadOnly = false
    public var watchlistID: Int64?
    public var since: Date?
    public var until: Date?
    public var search: String?
    public var tag: String?
    public var minRelevance: Double?
    public var includeDuplicates = false
    public var sort: Sort = .relevance
    public var limit = 300

    public enum Sort: String, CaseIterable, Sendable { case relevance, published, discovered }

    public init() {}
}

/// All persistence for Podiatry Pulse. Thread-safe (the underlying connection serialises access).
public final class Store: @unchecked Sendable {
    public let db: SQLiteDatabase

    public init(path: String) throws {
        db = try SQLiteDatabase(path: path)
        try Migrations.migrate(db)
    }

    public static func defaultURL() -> URL {
        let base = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
            .appendingPathComponent("Podiatry Pulse", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("pulse.sqlite")
    }

    // MARK: - Settings

    public func setting(_ key: String) -> String? {
        (try? db.query("SELECT value FROM settings WHERE key = ?", [key]))?.first?.string("value")
    }

    public func setSetting(_ key: String, _ value: String) {
        _ = try? db.run("INSERT INTO settings(key, value) VALUES(?, ?) ON CONFLICT(key) DO UPDATE SET value = excluded.value", [key, value])
    }

    // MARK: - Logs

    public func log(level: String, source: String, message: String) {
        _ = try? db.run("INSERT INTO logs(at, level, source, message) VALUES(?, ?, ?, ?)", [Date(), level, source, message])
    }

    public func recentLogs(limit: Int = 200) -> [LogEntry] {
        ((try? db.query("SELECT * FROM logs ORDER BY id DESC LIMIT ?", [limit])) ?? []).map {
            LogEntry(id: $0.int64("id") ?? 0, at: $0.date("at") ?? Date(), level: $0.string("level") ?? "",
                     source: $0.string("source") ?? "", message: $0.string("message") ?? "")
        }
    }

    public func pruneLogs(keep: Int = 2000) {
        _ = try? db.run("DELETE FROM logs WHERE id < (SELECT COALESCE(MAX(id), 0) - ? FROM logs)", [keep])
    }

    // MARK: - Sources

    public func upsertSource(_ s: Source) throws {
        try db.run("""
            INSERT INTO sources(id, name, website, kind, url, config, category, reliability, refresh_minutes, enabled,
                                status, notes, is_builtin, created_at)
            VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?)
            ON CONFLICT(id) DO UPDATE SET name=excluded.name, website=excluded.website, kind=excluded.kind,
                url=excluded.url, config=excluded.config, category=excluded.category, reliability=excluded.reliability,
                refresh_minutes=excluded.refresh_minutes, enabled=excluded.enabled, notes=excluded.notes
            """, [s.id, s.name, s.website, s.kind.rawValue, s.url, JSON.encode(s.config), s.category.rawValue,
                  s.reliability, s.refreshMinutes, s.enabled, s.status.rawValue, s.notes, s.isBuiltin, Date()])
    }

    /// Inserts built-in sources that are not yet present; never overwrites user edits.
    public func seedSourcesIfNeeded(_ sources: [Source]) {
        for s in sources {
            _ = try? db.run("""
                INSERT OR IGNORE INTO sources(id, name, website, kind, url, config, category, reliability, refresh_minutes,
                    enabled, status, notes, is_builtin, created_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,1,?)
                """, [s.id, s.name, s.website, s.kind.rawValue, s.url, JSON.encode(s.config), s.category.rawValue,
                      s.reliability, s.refreshMinutes, s.enabled, s.status.rawValue, s.notes, Date()])
        }
    }

    /// Rewrites built-in sources whose definition changed (kind, URL, config, notes), once per upgrade version.
    /// Status is reset to the shipped value so nothing shows Operational without a fresh successful fetch.
    public func upgradeBuiltinSources(_ all: [Source], version: String, ids: [String]) {
        let key = "upgraded.sources.\(version)"
        guard setting(key) == nil else { return }
        for s in all where ids.contains(s.id) {
            _ = try? db.run("""
                UPDATE sources SET kind = ?, url = ?, config = ?, enabled = ?, status = ?, notes = ?, last_error = NULL,
                    consecutive_failures = 0 WHERE id = ? AND is_builtin = 1
                """, [s.kind.rawValue, s.url, JSON.encode(s.config), s.enabled, s.status.rawValue, s.notes, s.id])
        }
        setSetting(key, "1")
    }

    public func sources() -> [Source] {
        let rows = (try? db.query("""
            SELECT s.*, (SELECT COUNT(*) FROM articles a WHERE a.source_id = s.id) AS article_count
            FROM sources s ORDER BY s.category, s.name
            """)) ?? []
        return rows.map(Self.source(from:))
    }

    public func source(id: String) -> Source? {
        guard let row = (try? db.query("""
            SELECT s.*, (SELECT COUNT(*) FROM articles a WHERE a.source_id = s.id) AS article_count
            FROM sources s WHERE s.id = ?
            """, [id]))?.first else { return nil }
        return Self.source(from: row)
    }

    static func source(from r: Row) -> Source {
        Source(id: r.string("id") ?? "", name: r.string("name") ?? "", website: r.string("website") ?? "",
               kind: SourceKind(rawValue: r.string("kind") ?? "") ?? .rss, url: r.string("url") ?? "",
               config: JSON.decode([String: String].self, r.string("config")) ?? [:],
               category: IntelCategory(rawValue: r.string("category") ?? "") ?? .general,
               reliability: r.double("reliability") ?? 0.7, refreshMinutes: r.int("refresh_minutes") ?? 120,
               enabled: r.bool("enabled"), status: SourceStatus(rawValue: r.string("status") ?? "") ?? .untested,
               lastSuccess: r.date("last_success"), lastAttempt: r.date("last_attempt"), lastError: r.string("last_error"),
               articleCount: r.int("article_count") ?? 0, notes: r.string("notes") ?? "", isBuiltin: r.bool("is_builtin"),
               consecutiveFailures: r.int("consecutive_failures") ?? 0)
    }

    public func setSourceEnabled(_ id: String, _ enabled: Bool) {
        _ = try? db.run("UPDATE sources SET enabled = ?, status = CASE WHEN ? = 0 THEN 'disabled' WHEN status = 'disabled' THEN 'untested' ELSE status END WHERE id = ?",
                        [enabled, enabled, id])
    }

    public func recordSourceSuccess(_ id: String, itemCount: Int) {
        _ = try? db.run("""
            UPDATE sources SET status = 'operational', last_success = ?, last_attempt = ?, last_error = NULL,
                consecutive_failures = 0 WHERE id = ?
            """, [Date(), Date(), id])
    }

    /// Records a failure. Restricted = access denied (401/403/robots); a source with a prior success becomes degraded first.
    public func recordSourceFailure(_ id: String, error: String, restricted: Bool) {
        let src = source(id: id)
        let failures = (src?.consecutiveFailures ?? 0) + 1
        let status: SourceStatus
        if restricted { status = .restricted }
        else if src?.lastSuccess != nil && failures < 3 { status = .degraded }
        else { status = .failing }
        _ = try? db.run("UPDATE sources SET status = ?, last_attempt = ?, last_error = ?, consecutive_failures = ? WHERE id = ?",
                        [status.rawValue, Date(), error, failures, id])
    }

    public func deleteSource(_ id: String) {
        _ = try? db.run("DELETE FROM articles_fts WHERE rowid IN (SELECT id FROM articles WHERE source_id = ?)", [id])
        _ = try? db.run("DELETE FROM sources WHERE id = ?", [id])
    }

    // MARK: - Articles

    /// Returns the existing article id for a canonical URL hash, if any.
    public func articleID(urlHash: String) -> Int64? {
        (try? db.query("SELECT id FROM articles WHERE url_hash = ?", [urlHash]))?.first?.int64("id")
    }

    /// Recent title keys for near-duplicate detection.
    public func recentTitleKeys(days: Int = 21) -> [(id: Int64, key: String, sourceID: String)] {
        ((try? db.query("SELECT id, title_key, source_id FROM articles WHERE discovered_at > ? AND duplicate_of IS NULL",
                        [Date().daysAgo(days)])) ?? []).compactMap {
            guard let id = $0.int64("id"), let k = $0.string("title_key"), !k.isEmpty else { return nil }
            return (id, k, $0.string("source_id") ?? "")
        }
    }

    public struct NewArticle {
        public var sourceID: String
        public var sourceName: String
        public var item: FetchedItem
        public var urlHash: String
        public var titleKey: String
        public var category: IntelCategory
        public var tags: [String]
        public var entities: [Entity]
        public var relevance: Double
        public var breakdown: [ScoreComponent]
        public var duplicateOf: Int64?
    }

    @discardableResult
    public func insertArticle(_ a: NewArticle) throws -> Int64 {
        try db.transaction {
            try db.run("""
                INSERT INTO articles(source_id, url, url_hash, title, title_key, summary, content, author, published_at,
                    discovered_at, category, tags, entities, relevance, score_breakdown, duplicate_of, kind, event_date, extra, image_url)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?,?)
                """, [a.sourceID, a.item.url, a.urlHash, a.item.title, a.titleKey, a.item.summary, a.item.content,
                      a.item.author, a.item.publishedAt, Date(), a.category.rawValue, JSON.encode(a.tags),
                      JSON.encode(a.entities), a.relevance, JSON.encode(a.breakdown), a.duplicateOf.map { Int64($0) },
                      a.item.kind.rawValue, a.item.eventDate, JSON.encode(a.item.extra), a.item.imageURL])
            let id = db.lastInsertRowID
            try db.run("INSERT INTO articles_fts(rowid, title, summary, content, tags, entities, ai_text, source_name) VALUES(?,?,?,?,?,?,?,?)",
                       [id, a.item.title, a.item.summary, String(a.item.content.prefix(20_000)), a.tags.joined(separator: " "),
                        a.entities.map(\.name).joined(separator: " "), "", a.sourceName])
            return id
        }
    }

    private static let articleSelect = """
        SELECT a.*, s.name AS source_name,
            (SELECT COUNT(*) FROM articles d WHERE d.duplicate_of = a.id) AS dup_count
        FROM articles a JOIN sources s ON s.id = a.source_id
        """

    /// WHERE clause and parameters for a query, shared by listing, counting and marking read so they always agree.
    private static func filter(_ q: ArticleQuery) -> (sql: String, params: [Any?]) {
        var whereClauses: [String] = []
        var params: [Any?] = []
        if !q.categories.isEmpty {
            whereClauses.append("a.category IN (\(q.categories.map { _ in "?" }.joined(separator: ",")))")
            params += q.categories.map { $0.rawValue }
        }
        if !q.sourceIDs.isEmpty {
            whereClauses.append("a.source_id IN (\(q.sourceIDs.map { _ in "?" }.joined(separator: ",")))")
            params += q.sourceIDs
        }
        if !q.kinds.isEmpty {
            whereClauses.append("a.kind IN (\(q.kinds.map { _ in "?" }.joined(separator: ",")))")
            params += q.kinds.map { $0.rawValue }
        }
        if q.savedOnly { whereClauses.append("a.is_saved = 1") }
        if q.unreadOnly { whereClauses.append("a.is_read = 0") }
        if !q.includeDuplicates && !q.savedOnly { whereClauses.append("a.duplicate_of IS NULL") }
        if let w = q.watchlistID {
            whereClauses.append("a.id IN (SELECT article_id FROM watch_matches WHERE watchlist_id = ?)")
            params.append(w)
        }
        if let s = q.since {
            whereClauses.append("COALESCE(a.published_at, a.discovered_at) >= ?")
            params.append(s)
        }
        if let u = q.until {
            whereClauses.append("COALESCE(a.published_at, a.discovered_at) <= ?")
            params.append(u)
        }
        if let m = q.minRelevance { whereClauses.append("a.relevance >= ?"); params.append(m) }
        if let tag = q.tag { whereClauses.append("a.tags LIKE ?"); params.append("%\"\(tag)\"%") }
        if let text = q.search?.trimmed, !text.isEmpty {
            whereClauses.append("a.id IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ?)")
            params.append(Search.ftsQuery(text))
        }
        return (whereClauses.isEmpty ? "" : "WHERE " + whereClauses.joined(separator: " AND "), params)
    }

    public func articles(_ q: ArticleQuery) -> [Article] {
        var (whereSQL, params) = Self.filter(q)
        let order: String
        switch q.sort {
        case .relevance: order = "a.relevance DESC, COALESCE(a.published_at, a.discovered_at) DESC"
        case .published: order = "COALESCE(a.published_at, 0) DESC, a.discovered_at DESC"
        case .discovered: order = "a.discovered_at DESC"
        }
        params.append(q.limit)
        let sql = "\(Self.articleSelect) \(whereSQL) ORDER BY \(order) LIMIT ?"
        do {
            return try db.query(sql, params).map(Self.article(from:))
        } catch {
            Log.error("Article query failed: \(error)", source: "db")
            return []
        }
    }

    /// How many stories match, ignoring `limit`.
    public func articleCount(_ q: ArticleQuery) -> Int {
        let (whereSQL, params) = Self.filter(q)
        return (try? db.scalarInt("SELECT COUNT(*) FROM articles a \(whereSQL)", params)) ?? 0
    }

    /// Marks every matching story read, ignoring `limit`, so long lists clear completely.
    public func markAllRead(matching q: ArticleQuery) {
        let (whereSQL, params) = Self.filter(q)
        _ = try? db.run("UPDATE articles SET is_read = 1 WHERE is_read = 0 AND id IN (SELECT a.id FROM articles a \(whereSQL))", params)
    }

    public func article(id: Int64) -> Article? {
        (try? db.query("\(Self.articleSelect) WHERE a.id = ?", [id]))?.first.map(Self.article(from:))
    }

    public func duplicates(of id: Int64) -> [Article] {
        ((try? db.query("\(Self.articleSelect) WHERE a.duplicate_of = ? ORDER BY a.discovered_at", [id])) ?? []).map(Self.article(from:))
    }

    static func article(from r: Row) -> Article {
        var a = Article(id: r.int64("id") ?? 0, sourceID: r.string("source_id") ?? "", sourceName: r.string("source_name") ?? "",
                url: r.string("url") ?? "", title: r.string("title") ?? "", summary: r.string("summary") ?? "",
                content: r.string("content") ?? "", author: r.string("author"), publishedAt: r.date("published_at"),
                discoveredAt: r.date("discovered_at") ?? Date(),
                category: IntelCategory(rawValue: r.string("category") ?? "") ?? .general,
                tags: r.stringArray("tags"), entities: JSON.decode([Entity].self, r.string("entities")) ?? [],
                relevance: r.double("relevance") ?? 0,
                scoreBreakdown: JSON.decode([ScoreComponent].self, r.string("score_breakdown")) ?? [],
                isRead: r.bool("is_read"), isSaved: r.bool("is_saved"), duplicateOf: r.int64("duplicate_of"),
                duplicateCount: r.int("dup_count") ?? 0, kind: ArticleKind(rawValue: r.string("kind") ?? "") ?? .news,
                eventDate: r.date("event_date"), ai: JSON.decode(AIAnalysis.self, r.string("ai_json")),
                extra: JSON.decode([String: String].self, r.string("extra")) ?? [:])
        a.imageURL = r.string("image_url")
        a.imagePath = r.string("image_path")
        return a
    }

    // MARK: - Images

    /// Newest articles that have not been checked for an image yet.
    public func articlesNeedingImages(limit: Int) -> [Article] {
        ((try? db.query("\(Self.articleSelect) WHERE a.image_checked_at IS NULL AND a.duplicate_of IS NULL ORDER BY a.discovered_at DESC LIMIT ?",
                        [limit])) ?? []).map(Self.article(from:))
    }

    public func setImage(_ id: Int64, url: String?, path: String?) {
        _ = try? db.run("UPDATE articles SET image_url = COALESCE(?, image_url), image_path = ?, image_checked_at = ? WHERE id = ?",
                        [url, path, Date(), id])
    }

    /// Forgets cached files that were pruned from disk (the remote URL is kept so it can be re-fetched).
    public func clearImagePaths(_ paths: [String]) {
        guard !paths.isEmpty else { return }
        _ = try? db.transaction {
            for p in paths { try db.run("UPDATE articles SET image_path = NULL, image_checked_at = NULL WHERE image_path = ?", [p]) }
        }
    }

    /// Image files still referenced by an article.
    public func referencedImagePaths() -> Set<String> {
        Set(((try? db.query("SELECT image_path FROM articles WHERE image_path IS NOT NULL")) ?? []).compactMap { $0.string("image_path") })
    }

    public func setRead(_ id: Int64, _ read: Bool) {
        _ = try? db.run("UPDATE articles SET is_read = ? WHERE id = ?", [read, id])
    }

    public func setSaved(_ id: Int64, _ saved: Bool) {
        _ = try? db.run("UPDATE articles SET is_saved = ? WHERE id = ?", [saved, id])
    }

    public func updateScore(_ id: Int64, relevance: Double, breakdown: [ScoreComponent]) {
        _ = try? db.run("UPDATE articles SET relevance = ?, score_breakdown = ? WHERE id = ?", [relevance, JSON.encode(breakdown), id])
    }

    public func applyAI(_ id: Int64, analysis: AIAnalysis, category: IntelCategory?, entities: [Entity]?) {
        let aiText = [analysis.summary, analysis.whyItMatters ?? ""].joined(separator: " ")
        _ = try? db.transaction {
            try db.run("UPDATE articles SET ai_json = ?, ai_text = ? WHERE id = ?", [JSON.encode(analysis), aiText, id])
            if let c = category { try db.run("UPDATE articles SET category = ? WHERE id = ?", [c.rawValue, id]) }
            if let e = entities, !e.isEmpty { try db.run("UPDATE articles SET entities = ? WHERE id = ?", [JSON.encode(e), id]) }
            try db.run("UPDATE articles_fts SET ai_text = ? WHERE rowid = ?", [aiText, id])
        }
    }

    public func articlesNeedingAI(limit: Int) -> [Article] {
        ((try? db.query("\(Self.articleSelect) WHERE a.ai_json IS NULL AND a.duplicate_of IS NULL ORDER BY a.relevance DESC, a.discovered_at DESC LIMIT ?",
                        [limit])) ?? []).map(Self.article(from:))
    }

    /// Stories that share entities or tags with the given article.
    public func related(to article: Article, limit: Int = 6) -> [Article] {
        let terms = (article.entities.map(\.name) + article.tags).prefix(6)
        guard !terms.isEmpty else { return [] }
        let match = terms.map { "\"\($0.replacingOccurrences(of: "\"", with: ""))\"" }.joined(separator: " OR ")
        let sql = """
            \(Self.articleSelect)
            WHERE a.id IN (SELECT rowid FROM articles_fts WHERE articles_fts MATCH ? ORDER BY rank LIMIT 40)
              AND a.id != ? AND a.duplicate_of IS NULL AND (a.duplicate_of IS NULL OR a.duplicate_of != ?)
            ORDER BY COALESCE(a.published_at, a.discovered_at) DESC LIMIT ?
            """
        return ((try? db.query(sql, [match, article.id, article.id, limit])) ?? []).map(Self.article(from:))
    }

    public struct Counts: Sendable {
        public var unreadByCategory: [IntelCategory: Int] = [:]
        public var saved = 0
        public var unreadChanges = 0
        public var total = 0
        public var unreadTotal = 0
        public init() {}
    }

    public func counts() -> Counts {
        var c = Counts()
        for r in (try? db.query("SELECT category, COUNT(*) AS n FROM articles WHERE is_read = 0 AND duplicate_of IS NULL GROUP BY category")) ?? [] {
            if let cat = IntelCategory(rawValue: r.string("category") ?? "") { c.unreadByCategory[cat] = r.int("n") ?? 0 }
        }
        c.saved = (try? db.scalarInt("SELECT COUNT(*) FROM articles WHERE is_saved = 1")) ?? 0
        c.unreadChanges = (try? db.scalarInt("SELECT COUNT(*) FROM page_changes WHERE is_read = 0")) ?? 0
        c.total = (try? db.scalarInt("SELECT COUNT(*) FROM articles WHERE duplicate_of IS NULL")) ?? 0
        c.unreadTotal = c.unreadByCategory.values.reduce(0, +)
        return c
    }

    /// Items per day for the activity chart.
    public func dailyVolume(days: Int) -> [(day: Date, category: IntelCategory, count: Int)] {
        let since = Calendar.current.startOfDay(for: Date().daysAgo(days - 1))
        let rows = (try? db.query("""
            SELECT CAST((discovered_at - ?) / 86400 AS INTEGER) AS d, category, COUNT(*) AS n
            FROM articles WHERE discovered_at >= ? AND duplicate_of IS NULL GROUP BY d, category
            """, [since, since])) ?? []
        return rows.compactMap { r in
            guard let d = r.int("d"), let cat = IntelCategory(rawValue: r.string("category") ?? "") else { return nil }
            return (since.addingTimeInterval(Double(d) * 86_400), cat, r.int("n") ?? 0)
        }
    }

    /// Tag frequency within a window (used for trend detection).
    public func tagCounts(since: Date, until: Date = Date()) -> [String: Int] {
        var counts: [String: Int] = [:]
        let rows = (try? db.query("SELECT tags, entities FROM articles WHERE discovered_at >= ? AND discovered_at < ? AND duplicate_of IS NULL",
                                  [since, until])) ?? []
        for r in rows {
            for t in r.stringArray("tags") { counts[t, default: 0] += 1 }
            for e in JSON.decode([Entity].self, r.string("entities")) ?? [] where e.type != "person" {
                counts[e.name, default: 0] += 1
            }
        }
        return counts
    }

    public func pruneOldArticles(olderThanDays days: Int) -> Int {
        let cutoff = Date().daysAgo(days)
        _ = try? db.run("DELETE FROM articles_fts WHERE rowid IN (SELECT id FROM articles WHERE discovered_at < ? AND is_saved = 0)", [cutoff])
        return (try? db.run("DELETE FROM articles WHERE discovered_at < ? AND is_saved = 0", [cutoff])) ?? 0
    }

    // MARK: - Watchlists

    public func watchlists() -> [Watchlist] {
        let rows = (try? db.query("""
            SELECT w.*,
              (SELECT COUNT(*) FROM watch_matches m WHERE m.watchlist_id = w.id) AS match_count,
              (SELECT COUNT(*) FROM watch_matches m JOIN articles a ON a.id = m.article_id WHERE m.watchlist_id = w.id AND a.is_read = 0) AS unread_count
            FROM watchlists w ORDER BY w.name
            """)) ?? []
        return rows.map { r in
            Watchlist(id: r.int64("id") ?? 0, name: r.string("name") ?? "", keywords: r.stringArray("keywords"),
                      excluded: r.stringArray("excluded"), organizations: r.stringArray("organizations"),
                      sourceIDs: r.stringArray("source_ids"), categories: r.stringArray("categories"),
                      notify: r.bool("notify"), minScore: r.double("min_score") ?? 0, isBuiltin: r.bool("is_builtin"),
                      matchCount: r.int("match_count") ?? 0, unreadCount: r.int("unread_count") ?? 0)
        }
    }

    @discardableResult
    public func saveWatchlist(_ w: Watchlist) -> Int64 {
        if w.id == 0 {
            _ = try? db.run("""
                INSERT INTO watchlists(name, keywords, excluded, organizations, source_ids, categories, notify, min_score, is_builtin, created_at)
                VALUES(?,?,?,?,?,?,?,?,?,?)
                """, [w.name, w.keywords, w.excluded, w.organizations, w.sourceIDs, w.categories, w.notify, w.minScore, w.isBuiltin, Date()])
            return db.lastInsertRowID
        } else {
            _ = try? db.run("""
                UPDATE watchlists SET name=?, keywords=?, excluded=?, organizations=?, source_ids=?, categories=?, notify=?, min_score=?
                WHERE id = ?
                """, [w.name, w.keywords, w.excluded, w.organizations, w.sourceIDs, w.categories, w.notify, w.minScore, w.id])
            return w.id
        }
    }

    public func deleteWatchlist(_ id: Int64) {
        _ = try? db.run("DELETE FROM watchlists WHERE id = ?", [id])
    }

    public func seedWatchlistsIfNeeded(_ lists: [Watchlist]) {
        guard setting("seeded.watchlists") == nil else { return }
        for w in lists { saveWatchlist(w) }
        setSetting("seeded.watchlists", "1")
    }

    public func addWatchMatch(watchlistID: Int64, articleID: Int64) -> Bool {
        ((try? db.run("INSERT OR IGNORE INTO watch_matches(watchlist_id, article_id, matched_at) VALUES(?,?,?)",
                      [watchlistID, articleID, Date()])) ?? 0) > 0
    }

    public func clearWatchMatches(_ watchlistID: Int64) {
        _ = try? db.run("DELETE FROM watch_matches WHERE watchlist_id = ?", [watchlistID])
    }

    public func watchlistNames(forArticle id: Int64) -> [String] {
        ((try? db.query("SELECT w.name FROM watch_matches m JOIN watchlists w ON w.id = m.watchlist_id WHERE m.article_id = ?", [id])) ?? [])
            .compactMap { $0.string("name") }
    }

    // MARK: - Monitored pages

    public func monitoredPages() -> [MonitoredPage] {
        let rows = (try? db.query("""
            SELECT p.*, (SELECT COUNT(*) FROM page_snapshots s WHERE s.page_id = p.id) AS snap_count,
                        (SELECT COUNT(*) FROM page_changes c WHERE c.page_id = p.id) AS change_count
            FROM monitored_pages p ORDER BY p.organization, p.name
            """)) ?? []
        return rows.map { r in
            MonitoredPage(id: r.int64("id") ?? 0, name: r.string("name") ?? "", url: r.string("url") ?? "",
                          organization: r.string("organization") ?? "",
                          category: IntelCategory(rawValue: r.string("category") ?? "") ?? .organization,
                          intervalMinutes: r.int("interval_minutes") ?? 720, enabled: r.bool("enabled"),
                          lastChecked: r.date("last_checked"), lastChanged: r.date("last_changed"),
                          lastHash: r.string("last_hash"), status: SourceStatus(rawValue: r.string("status") ?? "") ?? .untested,
                          lastError: r.string("last_error"), ignorePatterns: r.stringArray("ignore_patterns"),
                          snapshotCount: r.int("snap_count") ?? 0, changeCount: r.int("change_count") ?? 0)
        }
    }

    @discardableResult
    public func saveMonitoredPage(_ p: MonitoredPage) -> Int64 {
        if p.id == 0 {
            _ = try? db.run("""
                INSERT OR IGNORE INTO monitored_pages(name, url, organization, category, interval_minutes, enabled, ignore_patterns, created_at)
                VALUES(?,?,?,?,?,?,?,?)
                """, [p.name, p.url, p.organization, p.category.rawValue, p.intervalMinutes, p.enabled, p.ignorePatterns, Date()])
            return db.lastInsertRowID
        }
        _ = try? db.run("UPDATE monitored_pages SET name=?, url=?, organization=?, category=?, interval_minutes=?, enabled=?, ignore_patterns=? WHERE id=?",
                        [p.name, p.url, p.organization, p.category.rawValue, p.intervalMinutes, p.enabled, p.ignorePatterns, p.id])
        return p.id
    }

    public func seedPagesIfNeeded(_ pages: [MonitoredPage]) {
        guard setting("seeded.pages") == nil else { return }
        for p in pages { saveMonitoredPage(p) }
        setSetting("seeded.pages", "1")
    }

    public func deleteMonitoredPage(_ id: Int64) {
        _ = try? db.run("DELETE FROM changes_fts WHERE rowid IN (SELECT id FROM page_changes WHERE page_id = ?)", [id])
        _ = try? db.run("DELETE FROM monitored_pages WHERE id = ?", [id])
    }

    public func latestSnapshot(pageID: Int64) -> PageSnapshot? {
        (try? db.query("SELECT * FROM page_snapshots WHERE page_id = ? ORDER BY captured_at DESC LIMIT 1", [pageID]))?.first.map(Self.snapshot(from:))
    }

    public func snapshot(id: Int64) -> PageSnapshot? {
        (try? db.query("SELECT * FROM page_snapshots WHERE id = ?", [id]))?.first.map(Self.snapshot(from:))
    }

    public func snapshots(pageID: Int64) -> [PageSnapshot] {
        ((try? db.query("SELECT * FROM page_snapshots WHERE page_id = ? ORDER BY captured_at DESC", [pageID])) ?? []).map(Self.snapshot(from:))
    }

    static func snapshot(from r: Row) -> PageSnapshot {
        PageSnapshot(id: r.int64("id") ?? 0, pageID: r.int64("page_id") ?? 0, capturedAt: r.date("captured_at") ?? Date(),
                     hash: r.string("hash") ?? "", text: r.string("text") ?? "")
    }

    public func insertSnapshot(pageID: Int64, hash: String, text: String) -> Int64 {
        _ = try? db.run("INSERT INTO page_snapshots(page_id, captured_at, hash, text) VALUES(?,?,?,?)", [pageID, Date(), hash, text])
        return db.lastInsertRowID
    }

    public func recordPageCheck(_ id: Int64, hash: String?, changed: Bool, error: String?, restricted: Bool = false) {
        if let e = error {
            _ = try? db.run("UPDATE monitored_pages SET last_checked = ?, last_error = ?, status = ? WHERE id = ?",
                            [Date(), e, restricted ? "restricted" : "failing", id])
        } else {
            _ = try? db.run("""
                UPDATE monitored_pages SET last_checked = ?, last_error = NULL, status = 'operational', last_hash = ?,
                    last_changed = CASE WHEN ? THEN ? ELSE last_changed END WHERE id = ?
                """, [Date(), hash, changed, Date(), id])
        }
    }

    public func insertChange(pageID: Int64, pageName: String, old: Int64, new: Int64, added: Int, removed: Int,
                             significance: Double, summary: String, diffText: String) -> Int64 {
        _ = try? db.run("""
            INSERT INTO page_changes(page_id, detected_at, old_snapshot_id, new_snapshot_id, added, removed, significance, summary, diff_text)
            VALUES(?,?,?,?,?,?,?,?,?)
            """, [pageID, Date(), old, new, added, removed, significance, summary, diffText])
        let id = db.lastInsertRowID
        _ = try? db.run("INSERT INTO changes_fts(rowid, page_name, summary, diff_text) VALUES(?,?,?,?)", [id, pageName, summary, diffText])
        return id
    }

    public func pageChanges(pageID: Int64? = nil, search: String? = nil, limit: Int = 200) -> [PageChange] {
        var sql = """
            SELECT c.*, p.name AS page_name, p.url AS page_url FROM page_changes c JOIN monitored_pages p ON p.id = c.page_id
            """
        var clauses: [String] = []
        var params: [Any?] = []
        if let p = pageID { clauses.append("c.page_id = ?"); params.append(p) }
        if let s = search?.trimmed, !s.isEmpty {
            clauses.append("c.id IN (SELECT rowid FROM changes_fts WHERE changes_fts MATCH ?)")
            params.append(Search.ftsQuery(s))
        }
        if !clauses.isEmpty { sql += " WHERE " + clauses.joined(separator: " AND ") }
        sql += " ORDER BY c.detected_at DESC LIMIT ?"
        params.append(limit)
        return ((try? db.query(sql, params)) ?? []).map { r in
            PageChange(id: r.int64("id") ?? 0, pageID: r.int64("page_id") ?? 0, pageName: r.string("page_name") ?? "",
                       pageURL: r.string("page_url") ?? "", detectedAt: r.date("detected_at") ?? Date(),
                       oldSnapshotID: r.int64("old_snapshot_id") ?? 0, newSnapshotID: r.int64("new_snapshot_id") ?? 0,
                       added: r.int("added") ?? 0, removed: r.int("removed") ?? 0, significance: r.double("significance") ?? 0,
                       summary: r.string("summary") ?? "", aiExplanation: r.string("ai_explanation"), isRead: r.bool("is_read"))
        }
    }

    public func setChangeExplanation(_ id: Int64, _ text: String) {
        _ = try? db.run("UPDATE page_changes SET ai_explanation = ? WHERE id = ?", [text, id])
    }

    public func setChangeRead(_ id: Int64) {
        _ = try? db.run("UPDATE page_changes SET is_read = 1 WHERE id = ?", [id])
    }

    /// Marks every matching change read. With no filters this clears the whole Page Changes badge.
    public func markAllChangesRead(pageID: Int64? = nil, search: String? = nil) {
        let ids = pageChanges(pageID: pageID, search: search, limit: Int.max).filter { !$0.isRead }.map(\.id)
        _ = try? db.transaction {
            for id in ids { try db.run("UPDATE page_changes SET is_read = 1 WHERE id = ?", [id]) }
        }
    }

    // MARK: - Research

    /// PMIDs of unread research stories: the ones behind the Research badge.
    public func unreadResearchPMIDs() -> Set<String> {
        var q = ArticleQuery()
        q.categories = [.research]
        q.unreadOnly = true
        q.limit = Int.max
        return Set(articles(q).compactMap { $0.extra["pmid"] })
    }

    /// Marks the feed stories for one PubMed record read.
    public func setResearchRead(pmid: String) {
        _ = try? db.run("UPDATE articles SET is_read = 1 WHERE is_read = 0 AND json_extract(extra, '$.pmid') = ?", [pmid])
    }

    public func upsertResearch(_ a: ResearchArticle) {
        _ = try? db.transaction {
            try db.run("""
                INSERT INTO research_articles(pmid, doi, title, abstract, journal, pub_date, pub_year, authors, pub_types, study_type, mesh, fetched_at)
                VALUES(?,?,?,?,?,?,?,?,?,?,?,?)
                ON CONFLICT(pmid) DO UPDATE SET doi=excluded.doi, title=excluded.title, abstract=excluded.abstract,
                    journal=excluded.journal, pub_date=excluded.pub_date, pub_year=excluded.pub_year, authors=excluded.authors,
                    pub_types=excluded.pub_types, study_type=excluded.study_type, mesh=excluded.mesh, fetched_at=excluded.fetched_at
                """, [a.pmid, a.doi, a.title, a.abstract, a.journal, a.pubDate, a.pubYear, a.authors, a.publicationTypes,
                      a.studyType.rawValue, a.mesh, a.fetchedAt])
            try db.run("DELETE FROM research_fts WHERE pmid = ?", [a.pmid])
            try db.run("INSERT INTO research_fts(pmid, title, abstract, journal, authors, mesh) VALUES(?,?,?,?,?,?)",
                       [a.pmid, a.title, a.abstract, a.journal, a.authors.joined(separator: " "), a.mesh.joined(separator: " ")])
        }
    }

    public func research(pmid: String) -> ResearchArticle? {
        (try? db.query("SELECT * FROM research_articles WHERE pmid = ?", [pmid]))?.first.map(Self.research(from:))
    }

    public func research(pmids: [String]) -> [ResearchArticle] {
        guard !pmids.isEmpty else { return [] }
        let rows = (try? db.query("SELECT * FROM research_articles WHERE pmid IN (\(pmids.map { _ in "?" }.joined(separator: ",")))", pmids)) ?? []
        let byID = Dictionary(uniqueKeysWithValues: rows.map { ($0.string("pmid") ?? "", Self.research(from: $0)) })
        return pmids.compactMap { byID[$0] }
    }

    public func searchLocalResearch(_ text: String, limit: Int = 100) -> [ResearchArticle] {
        let rows = (try? db.query("""
            SELECT r.* FROM research_articles r WHERE r.pmid IN (SELECT pmid FROM research_fts WHERE research_fts MATCH ?)
            ORDER BY r.pub_year DESC LIMIT ?
            """, [Search.ftsQuery(text), limit])) ?? []
        return rows.map(Self.research(from:))
    }

    static func research(from r: Row) -> ResearchArticle {
        ResearchArticle(pmid: r.string("pmid") ?? "", doi: r.string("doi"), title: r.string("title") ?? "",
                        abstract: r.string("abstract") ?? "", journal: r.string("journal") ?? "",
                        pubDate: r.string("pub_date") ?? "", pubYear: r.int("pub_year"), authors: r.stringArray("authors"),
                        publicationTypes: r.stringArray("pub_types"),
                        studyType: StudyType(rawValue: r.string("study_type") ?? "") ?? .unknown,
                        mesh: r.stringArray("mesh"), fetchedAt: r.date("fetched_at") ?? Date())
    }

    public func savedSearches() -> [SavedSearch] {
        ((try? db.query("SELECT * FROM saved_searches ORDER BY name")) ?? []).map {
            SavedSearch(id: $0.int64("id") ?? 0, name: $0.string("name") ?? "", query: $0.string("query") ?? "",
                        notify: $0.bool("notify"), lastRun: $0.date("last_run"), lastNewCount: $0.int("last_new_count") ?? 0)
        }
    }

    @discardableResult
    public func addSavedSearch(name: String, query: String, notify: Bool) -> Int64 {
        _ = try? db.run("INSERT INTO saved_searches(name, query, notify, created_at) VALUES(?,?,?,?)", [name, query, notify, Date()])
        return db.lastInsertRowID
    }

    public func deleteSavedSearch(_ id: Int64) {
        _ = try? db.run("DELETE FROM saved_searches WHERE id = ?", [id])
    }

    /// Records hits and returns PMIDs never seen before for this search.
    public func recordSearchHits(searchID: Int64, pmids: [String]) -> [String] {
        var fresh: [String] = []
        _ = try? db.transaction {
            for p in pmids {
                if try db.run("INSERT OR IGNORE INTO saved_search_hits(search_id, pmid, first_seen) VALUES(?,?,?)", [searchID, p, Date()]) > 0 {
                    fresh.append(p)
                }
            }
        }
        return fresh
    }

    public func markSearchRun(_ id: Int64, newCount: Int) {
        _ = try? db.run("UPDATE saved_searches SET last_run = ?, last_new_count = ? WHERE id = ?", [Date(), newCount, id])
    }

    public func collections() -> [ResearchCollection] {
        ((try? db.query("SELECT c.*, (SELECT COUNT(*) FROM collection_items i WHERE i.collection_id = c.id) AS n FROM collections c ORDER BY c.name")) ?? []).map {
            ResearchCollection(id: $0.int64("id") ?? 0, name: $0.string("name") ?? "", itemCount: $0.int("n") ?? 0)
        }
    }

    @discardableResult
    public func addCollection(_ name: String) -> Int64 {
        _ = try? db.run("INSERT INTO collections(name, created_at) VALUES(?,?)", [name, Date()])
        return db.lastInsertRowID
    }

    public func deleteCollection(_ id: Int64) {
        _ = try? db.run("DELETE FROM collections WHERE id = ?", [id])
    }

    public func addToCollection(_ collectionID: Int64, pmid: String) {
        _ = try? db.run("INSERT OR IGNORE INTO collection_items(collection_id, pmid, added_at) VALUES(?,?,?)", [collectionID, pmid, Date()])
    }

    public func removeFromCollection(_ collectionID: Int64, pmid: String) {
        _ = try? db.run("DELETE FROM collection_items WHERE collection_id = ? AND pmid = ?", [collectionID, pmid])
    }

    public func collectionItems(_ collectionID: Int64) -> [ResearchArticle] {
        let pmids = ((try? db.query("SELECT pmid FROM collection_items WHERE collection_id = ? ORDER BY added_at DESC", [collectionID])) ?? [])
            .compactMap { $0.string("pmid") }
        return research(pmids: pmids)
    }

    // MARK: - AI cache & usage

    public func cachedAI(key: String) -> String? {
        (try? db.query("SELECT response FROM ai_cache WHERE key = ?", [key]))?.first?.string("response")
    }

    public func storeAI(key: String, model: String, response: String) {
        _ = try? db.run("INSERT OR REPLACE INTO ai_cache(key, model, response, created_at) VALUES(?,?,?,?)", [key, model, response, Date()])
    }

    public func recordUsage(model: String, purpose: String, input: Int, output: Int, cost: Double, cached: Bool) {
        _ = try? db.run("INSERT INTO ai_usage(at, model, purpose, input_tokens, output_tokens, cost, cached) VALUES(?,?,?,?,?,?,?)",
                        [Date(), model, purpose, input, output, cost, cached])
    }

    public func usageSummary() -> AIUsageSummary {
        let cal = Calendar.current
        let monthStart = cal.date(from: cal.dateComponents([.year, .month], from: Date())) ?? Date()
        let r = (try? db.query("""
            SELECT COALESCE(SUM(cost),0) AS cost, COUNT(*) AS calls, COALESCE(SUM(cached),0) AS cached,
                   COALESCE(SUM(input_tokens),0) AS inp, COALESCE(SUM(output_tokens),0) AS outp
            FROM ai_usage WHERE at >= ?
            """, [monthStart]))?.first
        let all = (try? db.query("SELECT COALESCE(SUM(cost),0) AS cost FROM ai_usage"))?.first?.double("cost") ?? 0
        return AIUsageSummary(monthCost: r?.double("cost") ?? 0, monthCalls: r?.int("calls") ?? 0,
                              monthCachedHits: r?.int("cached") ?? 0, monthInputTokens: r?.int("inp") ?? 0,
                              monthOutputTokens: r?.int("outp") ?? 0, allTimeCost: all)
    }

    // MARK: - Digests

    @discardableResult
    public func saveDigest(weekStart: Date, weekEnd: Date, markdown: String, usedAI: Bool) -> Int64 {
        _ = try? db.run("INSERT INTO digests(week_start, week_end, generated_at, markdown, used_ai) VALUES(?,?,?,?,?)",
                        [weekStart, weekEnd, Date(), markdown, usedAI])
        return db.lastInsertRowID
    }

    public func digests() -> [Digest] {
        ((try? db.query("SELECT * FROM digests ORDER BY generated_at DESC LIMIT 100")) ?? []).map {
            Digest(id: $0.int64("id") ?? 0, weekStart: $0.date("week_start") ?? Date(), weekEnd: $0.date("week_end") ?? Date(),
                   generatedAt: $0.date("generated_at") ?? Date(), markdown: $0.string("markdown") ?? "", usedAI: $0.bool("used_ai"))
        }
    }

    public func deleteDigest(_ id: Int64) {
        _ = try? db.run("DELETE FROM digests WHERE id = ?", [id])
    }

    // MARK: - Email

    public func emailSeen(_ messageID: String) -> Bool {
        ((try? db.scalarInt("SELECT COUNT(*) FROM email_seen WHERE message_id = ?", [messageID])) ?? 0) > 0
    }

    public func markEmailSeen(_ messageID: String, sourceID: String, trashed: Bool) {
        _ = try? db.run("INSERT OR REPLACE INTO email_seen(message_id, source_id, processed_at, trashed) VALUES(?,?,?,?)",
                        [messageID, sourceID, Date(), trashed])
    }
}
