import Foundation

/// Events emitted during collection; the app turns them into notifications.
public enum PulseEvent: Sendable {
    case highPriority(Article)
    case watchlistMatch(watchlist: String, article: Article)
    case namesMentioned(names: [String], article: Article)
    case legislative(Article)
    case pageChanged(pageName: String, summary: String, significance: Double, changeID: Int64)
    case newResearch(searchName: String, count: Int)
    case digestReady(weekOf: Date)
}

public struct SourceRunResult: Sendable {
    public var sourceID: String
    public var fetched: Int
    public var inserted: Int
    public var error: String?
}

public struct RefreshReport: Sendable {
    public var results: [SourceRunResult] = []
    public var analyzed = 0
    public var pageChanges = 0
    public var startedAt = Date()
    public var finishedAt = Date()
    public var inserted: Int { results.reduce(0) { $0 + $1.inserted } }
    public var failures: Int { results.filter { $0.error != nil }.count }
}

/// Orchestrates collection: every source is isolated so one failure never blocks the others.
public final class IngestionEngine: @unchecked Sendable {
    public let store: Store
    public let http: HTTPClient
    public let secrets: SecretsProvider
    public var ai: AIClient?
    public var scorer: RelevanceScorer
    public var onEvent: (@Sendable (PulseEvent) -> Void)?
    public var onProgress: (@Sendable (String) -> Void)?
    public var maxConcurrent = 6

    public init(store: Store, http: HTTPClient = HTTPClient(), secrets: SecretsProvider, ai: AIClient? = nil,
                scorer: RelevanceScorer = RelevanceScorer()) {
        self.store = store; self.http = http; self.secrets = secrets; self.ai = ai; self.scorer = scorer
    }

    var analyzer: AIAnalyzer? {
        guard let ai, ai.isAvailable else { return nil }
        return AIAnalyzer(client: ai)
    }

    var context: AdapterContext { AdapterContext(http: http, secrets: secrets, store: store, ai: analyzer) }

    // MARK: Refresh

    /// Refreshes due sources (or all enabled sources when `force`).
    public func refresh(force: Bool = false, only: [String]? = nil) async -> RefreshReport {
        var report = RefreshReport()
        let candidates = store.sources().filter { s in
            guard s.enabled, s.kind != .webpage else { return false }
            if let only { return only.contains(s.id) }
            return force || s.isDue
        }
        onProgress?("Checking \(candidates.count) source(s)…")
        let watchlists = store.watchlists()

        let limit = maxConcurrent
        var results: [SourceRunResult] = []
        await withTaskGroup(of: SourceRunResult.self) { group in
            var index = 0
            while index < min(limit, candidates.count) {
                let s = candidates[index]
                group.addTask { await self.run(source: s, watchlists: watchlists) }
                index += 1
            }
            while let r = await group.next() {
                results.append(r)
                onProgress?("Collected \(results.count)/\(candidates.count) sources")
                if index < candidates.count {
                    let s = candidates[index]
                    group.addTask { await self.run(source: s, watchlists: watchlists) }
                    index += 1
                }
            }
        }
        report.results = results
        report.analyzed = await analyzePending()
        report.finishedAt = Date()
        store.setSetting("lastRefresh", Formatters.iso.string(from: Date()))
        Log.info("Refresh: \(report.inserted) new item(s) from \(report.results.count) source(s), \(report.failures) failure(s), \(report.analyzed) analysed", source: "engine")
        return report
    }

    /// Fetches one source without saving anything; marks it operational only if real items came back.
    public func test(source: Source) async -> (ok: Bool, message: String, sample: [FetchedItem]) {
        guard let adapter = AdapterRegistry.adapter(for: source.kind) else { return (false, "No adapter for \(source.kind.title)", []) }
        do {
            let items = try await adapter.fetch(source, ctx: context)
            if items.isEmpty {
                store.recordSourceFailure(source.id, error: "Fetched successfully but returned 0 items", restricted: false)
                return (false, "Reachable, but returned no items. Check the URL or filters.", [])
            }
            store.recordSourceSuccess(source.id, itemCount: items.count)
            return (true, "OK — \(items.count) item(s) parsed.", Array(items.prefix(5)))
        } catch {
            let fe = error as? FetchError
            // A source already known to block anonymous readers stays restricted until a fetch succeeds.
            store.recordSourceFailure(source.id, error: "\(error)", restricted: (fe?.isRestriction ?? false) || source.status == .restricted)
            return (false, "\(error)", [])
        }
    }

    func run(source: Source, watchlists: [Watchlist]) async -> SourceRunResult {
        guard let adapter = AdapterRegistry.adapter(for: source.kind) else {
            return SourceRunResult(sourceID: source.id, fetched: 0, inserted: 0, error: "No adapter")
        }
        do {
            let items = try await adapter.fetch(source, ctx: context)
            let inserted = ingest(items, from: source, watchlists: watchlists)
            store.recordSourceSuccess(source.id, itemCount: items.count)
            return SourceRunResult(sourceID: source.id, fetched: items.count, inserted: inserted, error: nil)
        } catch {
            let fe = error as? FetchError
            // A source already known to block anonymous readers stays restricted until a fetch succeeds.
            store.recordSourceFailure(source.id, error: "\(error)", restricted: (fe?.isRestriction ?? false) || source.status == .restricted)
            Log.warn("\(source.name): \(error)", source: source.id)
            return SourceRunResult(sourceID: source.id, fetched: 0, inserted: 0, error: "\(error)")
        }
    }

    /// Normalises, deduplicates, tags, scores, stores and matches a batch of items. Returns the number inserted.
    @discardableResult
    public func ingest(_ items: [FetchedItem], from source: Source, watchlists: [Watchlist]) -> Int {
        var inserted = 0
        var titleKeys = store.recentTitleKeys()
        for item in items {
            guard !item.url.isEmpty, !item.title.trimmed.isEmpty else { continue }
            let canonical = Dedup.canonicalURL(item.url)
            let urlHash = Hashing.sha256(canonical)
            if store.articleID(urlHash: urlHash) != nil { continue }

            let fullText = item.title + "\n" + item.summary + "\n" + item.content
            var tags = Taxonomy.tags(for: fullText)
            var entities = EntityExtractor.extract(fullText)
            let names = entities.filter { $0.type == "person" }.map(\.name)
            if item.kind == .discussion && !names.isEmpty { tags.append("Names mentioned") }
            if item.kind == .newsletter { tags.append("Newsletter") }
            if let st = item.extra["studyType"], let s = StudyType(rawValue: st), s != .unknown { tags.append(s.title) }
            entities = Array(entities.prefix(25))
            let category = Taxonomy.categorize(text: fullText, sourceCategory: source.category, hint: item.categoryHint, kind: item.kind)
            let titleKey = Dedup.titleKey(item.title)
            let dup = Dedup.findDuplicate(key: titleKey, among: titleKeys.filter { $0.sourceID != source.id || item.kind != .discussion })

            // Watchlists are matched before scoring so matches can boost relevance.
            let matched = watchlists.filter {
                WatchlistMatcher.matches($0, title: item.title, text: item.summary + " " + item.content, sourceID: source.id,
                                         category: category, entities: entities, relevance: 100)
            }
            let studyType = item.extra["studyType"].flatMap(StudyType.init(rawValue:))
            let (score, breakdown) = scorer.score(title: item.title, text: item.summary + " " + item.content, tags: tags,
                                                  entities: entities, category: category, publishedAt: item.publishedAt,
                                                  sourceReliability: source.reliability, watchlistHits: matched.count,
                                                  studyType: studyType)
            let new = Store.NewArticle(sourceID: source.id, sourceName: source.name, item: item, urlHash: urlHash, titleKey: titleKey,
                                       category: category, tags: Array(Set(tags)).sorted(), entities: entities, relevance: score,
                                       breakdown: breakdown, duplicateOf: dup)
            guard let id = try? store.insertArticle(new) else { continue }
            inserted += 1
            if dup == nil { titleKeys.append((id, titleKey, source.id)) }
            guard dup == nil, let article = store.article(id: id) else { continue }

            for w in matched where score >= w.minScore {
                if store.addWatchMatch(watchlistID: w.id, articleID: id), w.notify {
                    onEvent?(.watchlistMatch(watchlist: w.name, article: article))
                }
            }
            if article.kind == .discussion && !names.isEmpty { onEvent?(.namesMentioned(names: names, article: article)) }
            // Never alert on old content that was merely discovered now.
            if !article.isLateDiscovery && (article.publishedAt.map { Date().timeIntervalSince($0) < 7 * 86_400 } ?? false) {
                if category == .legislation { onEvent?(.legislative(article)) }
                onEvent?(.highPriority(article))   // app applies the user's threshold
            }
        }
        return inserted
    }

    /// Re-applies watchlists to recent articles (after a watchlist is created or edited).
    public func rematch(watchlist w: Watchlist, days: Int = 60) {
        store.clearWatchMatches(w.id)
        var q = ArticleQuery()
        q.since = Date().daysAgo(days)
        q.limit = 5000
        q.includeDuplicates = false
        for a in store.articles(q) where WatchlistMatcher.matches(w, title: a.title, text: a.summary + " " + a.content + " " + (a.ai?.summary ?? ""),
                                                                    sourceID: a.sourceID, category: a.category, entities: a.entities,
                                                                    relevance: a.relevance) {
            _ = store.addWatchMatch(watchlistID: w.id, articleID: a.id)
        }
    }

    // MARK: AI

    /// Runs AI analysis on the most relevant un-analysed articles, within the configured per-refresh cap.
    public func analyzePending() async -> Int {
        guard let analyzer, let cfg = ai?.config else { return 0 }
        let pending = store.articlesNeedingAI(limit: cfg.maxAutoAnalysesPerRefresh * 2)
            .filter { $0.relevance >= cfg.autoAnalyzeMinScore }
            .prefix(cfg.maxAutoAnalysesPerRefresh)
        var count = 0
        for a in pending {
            do {
                _ = try await analyze(a, with: analyzer)
                count += 1
            } catch AIError.spendingLimit(let s, let l) {
                Log.warn(String(format: "AI paused: monthly limit reached ($%.2f / $%.2f)", s, l), source: "ai")
                break
            } catch {
                Log.warn("AI analysis failed for \(a.id): \(error)", source: "ai")
            }
        }
        return count
    }

    /// Analyses one article on demand and re-scores it.
    @discardableResult
    public func analyze(_ a: Article, with analyzer: AIAnalyzer? = nil) async throws -> AIAnalysis {
        guard let analyzer = analyzer ?? self.analyzer else { throw AIError.notConfigured }
        let analysis = try await analyzer.analyze(a)
        let cat = analysis.category.flatMap(IntelCategory.init(rawValue:))
        // Keep structural categories (research, discussions) stable; AI refines news categories.
        let finalCat = (a.kind == .research || a.kind == .discussion) ? nil : cat
        let mergedEntities = mergeEntities(a.entities, analysis.entities ?? [])
        store.applyAI(a.id, analysis: analysis, category: finalCat, entities: mergedEntities)
        let watchHits = store.watchlistNames(forArticle: a.id).count
        let (score, breakdown) = scorer.score(title: a.title, text: a.summary + " " + a.content, tags: a.tags, entities: mergedEntities,
                                              category: finalCat ?? a.category, publishedAt: a.publishedAt, discoveredAt: a.discoveredAt,
                                              sourceReliability: store.source(id: a.sourceID)?.reliability ?? 0.6,
                                              watchlistHits: watchHits, ai: analysis,
                                              studyType: a.extra["studyType"].flatMap(StudyType.init(rawValue:)))
        store.updateScore(a.id, relevance: score, breakdown: breakdown)
        return analysis
    }

    func mergeEntities(_ a: [Entity], _ b: [Entity]) -> [Entity] {
        var seen = Set(a.map { $0.name.lowercased() })
        var out = a
        for e in b where seen.insert(e.name.lowercased()).inserted { out.append(e) }
        return Array(out.prefix(30))
    }

    /// Re-scores recent articles (after interests or weights change).
    public func rescoreRecent(days: Int = 30) {
        var q = ArticleQuery()
        q.since = Date().daysAgo(days)
        q.limit = 5000
        let reliability = Dictionary(uniqueKeysWithValues: store.sources().map { ($0.id, $0.reliability) })
        for a in store.articles(q) {
            let (score, breakdown) = scorer.score(title: a.title, text: a.summary + " " + a.content, tags: a.tags, entities: a.entities,
                                                  category: a.category, publishedAt: a.publishedAt, discoveredAt: a.discoveredAt,
                                                  sourceReliability: reliability[a.sourceID] ?? 0.6,
                                                  watchlistHits: store.watchlistNames(forArticle: a.id).count, ai: a.ai,
                                                  studyType: a.extra["studyType"].flatMap(StudyType.init(rawValue:)))
            store.updateScore(a.id, relevance: score, breakdown: breakdown)
        }
    }
}
