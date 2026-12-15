import Foundation

/// Periodic webpage change detection with snapshots, noise filtering and optional AI explanations.
public final class PageMonitor: @unchecked Sendable {
    let store: Store
    let http: HTTPClient
    public var ai: AIClient?
    public var explainWithAI = true
    public var alertThreshold = 0.35
    public var onEvent: (@Sendable (PulseEvent) -> Void)?

    public init(store: Store, http: HTTPClient, ai: AIClient? = nil) {
        self.store = store; self.http = http; self.ai = ai
    }

    public struct CheckResult: Sendable {
        public var pageID: Int64
        public var changed: Bool
        public var firstSnapshot: Bool
        public var error: String?
    }

    public func checkDue(force: Bool = false) async -> [CheckResult] {
        let pages = store.monitoredPages().filter { $0.enabled && (force || $0.isDue) }
        var results: [CheckResult] = []
        // Modest concurrency to stay polite to small organisation websites.
        await withTaskGroup(of: CheckResult.self) { group in
            var index = 0
            while index < min(4, pages.count) {
                let p = pages[index]
                group.addTask { await self.check(p) }
                index += 1
            }
            while let r = await group.next() {
                results.append(r)
                if index < pages.count {
                    let p = pages[index]
                    group.addTask { await self.check(p) }
                    index += 1
                }
            }
        }
        return results
    }

    public func check(_ page: MonitoredPage) async -> CheckResult {
        do {
            let html = try await http.getString(page.url, respectRobots: true)
            let lines = ChangeDetector.normalize(html: html, extraIgnore: page.ignorePatterns)
            guard !lines.isEmpty else { throw FetchError.parse("No readable text on page") }
            let hash = ChangeDetector.stableHash(lines)
            let text = lines.joined(separator: "\n")
            guard let previous = store.latestSnapshot(pageID: page.id) else {
                _ = store.insertSnapshot(pageID: page.id, hash: hash, text: text)
                store.recordPageCheck(page.id, hash: hash, changed: false, error: nil)
                return CheckResult(pageID: page.id, changed: false, firstSnapshot: true, error: nil)
            }
            if previous.hash == hash {
                store.recordPageCheck(page.id, hash: hash, changed: false, error: nil)
                return CheckResult(pageID: page.id, changed: false, firstSnapshot: false, error: nil)
            }
            let assessment = ChangeDetector.assess(old: previous.text.components(separatedBy: "\n"), new: lines)
            let newSnap = store.insertSnapshot(pageID: page.id, hash: hash, text: text)
            guard !(assessment.added.isEmpty && assessment.removed.isEmpty) else {
                store.recordPageCheck(page.id, hash: hash, changed: false, error: nil)
                return CheckResult(pageID: page.id, changed: false, firstSnapshot: false, error: nil)
            }
            let diffText = (assessment.removed.map { "- " + $0 } + assessment.added.map { "+ " + $0 }).joined(separator: "\n")
            let changeID = store.insertChange(pageID: page.id, pageName: page.name, old: previous.id, new: newSnap,
                                              added: assessment.added.count, removed: assessment.removed.count,
                                              significance: assessment.significance, summary: assessment.summary, diffText: diffText)
            store.recordPageCheck(page.id, hash: hash, changed: true, error: nil)
            recordAsArticle(page: page, summary: assessment.summary, significance: assessment.significance, changeID: changeID)

            if explainWithAI, let ai, ai.isAvailable, assessment.significance >= 0.15 {
                if let explanation = try? await AIAnalyzer(client: ai).explainChange(pageName: page.name, url: page.url,
                                                                                    added: assessment.added, removed: assessment.removed) {
                    store.setChangeExplanation(changeID, explanation)
                }
            }
            if assessment.significance >= alertThreshold {
                onEvent?(.pageChanged(pageName: page.name, summary: assessment.summary, significance: assessment.significance, changeID: changeID))
            }
            return CheckResult(pageID: page.id, changed: true, firstSnapshot: false, error: nil)
        } catch {
            let fe = error as? FetchError
            store.recordPageCheck(page.id, hash: nil, changed: false, error: "\(error)", restricted: fe?.isRestriction ?? false)
            return CheckResult(pageID: page.id, changed: false, firstSnapshot: false, error: "\(error)")
        }
    }

    /// Mirrors a detected change into the article stream so it appears in Today and search.
    func recordAsArticle(page: MonitoredPage, summary: String, significance: Double, changeID: Int64) {
        let sourceID = "monitor.pages"
        if store.source(id: sourceID) == nil {
            try? store.upsertSource(Source(id: sourceID, name: "Website Change Monitor", website: "", kind: .webpage, url: "",
                                           category: .organization, reliability: 0.9, refreshMinutes: 720, status: .operational,
                                           notes: "Internal source for detected webpage changes", isBuiltin: true))
        }
        let item = FetchedItem(url: page.url + "#pulse-change-\(changeID)", title: "Page changed: \(page.name)", summary: summary,
                               content: summary, author: page.organization, publishedAt: Date(), kind: .pageChange,
                               categoryHint: page.category, extra: ["changeID": "\(changeID)", "pageURL": page.url])
        let titleKey = "change \(changeID)"
        let tags = ["Page change"] + Taxonomy.tags(for: summary)
        let entities = EntityExtractor.extract(page.name + " " + page.organization + " " + summary)
        let comps = [ScoreComponent(name: "Change significance", value: significance, weight: 1, reason: "share of page changed and policy terms")]
        let new = Store.NewArticle(sourceID: sourceID, sourceName: "Website Change Monitor", item: item,
                                   urlHash: Hashing.sha256(item.url), titleKey: titleKey, category: page.category, tags: tags,
                                   entities: entities, relevance: (40 + significance * 60).rounded(), breakdown: comps, duplicateOf: nil)
        _ = try? store.insertArticle(new)
    }
}

/// Runs saved PubMed searches and reports genuinely new results.
public final class ResearchMonitor: @unchecked Sendable {
    let store: Store
    let client: PubMedClient
    public var onEvent: (@Sendable (PulseEvent) -> Void)?

    public init(store: Store, client: PubMedClient) {
        self.store = store; self.client = client
    }

    public func runSavedSearches(minIntervalHours: Double = 12) async {
        for s in store.savedSearches() {
            if let last = s.lastRun, Date().timeIntervalSince(last) < minIntervalHours * 3600 { continue }
            await run(s)
        }
    }

    @discardableResult
    public func run(_ s: SavedSearch) async -> Int {
        do {
            let isFirstRun = s.lastRun == nil
            let pmids = try await client.search(term: s.query, maxResults: 50, sortByDate: true)
            let fresh = store.recordSearchHits(searchID: s.id, pmids: pmids)
            if !fresh.isEmpty {
                for a in try await client.fetch(pmids: fresh) { store.upsertResearch(a) }
            }
            let reported = isFirstRun ? 0 : fresh.count   // first run establishes the baseline
            store.markSearchRun(s.id, newCount: reported)
            if reported > 0 && s.notify { onEvent?(.newResearch(searchName: s.name, count: reported)) }
            return reported
        } catch {
            Log.warn("Saved search '\(s.name)' failed: \(error)", source: "pubmed")
            return 0
        }
    }
}
