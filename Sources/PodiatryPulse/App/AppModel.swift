import Foundation
import SwiftUI
import ServiceManagement
import PulseCore

enum SidebarItem: Hashable {
    case today, all, category(IntelCategory), research, pageChanges, watchlists, watchlist(Int64), saved, digest, sources, settings, search
}

/// Central app state. All UI reads from here; background work runs in PulseCore and reports back.
@MainActor
final class AppModel: ObservableObject {
    let store: Store
    let http = HTTPClient()
    let engine: IngestionEngine
    let pageMonitor: PageMonitor
    let researchMonitor: ResearchMonitor
    let aiClient: AIClient
    let imageFetcher: ImageFetcher

    @Published var selection: SidebarItem? = .today
    @Published var settings: AppSettings { didSet { if settings != oldValue { persistSettings(oldValue: oldValue) } } }
    @Published var counts = Store.Counts()
    @Published var watchlists: [Watchlist] = []
    @Published var sources: [Source] = []
    @Published var isRefreshing = false
    @Published var progress = ""
    @Published var lastRefresh: Date?
    @Published var lastReport: RefreshReport?
    @Published var usage = AIUsageSummary(monthCost: 0, monthCalls: 0, monthCachedHits: 0, monthInputTokens: 0, monthOutputTokens: 0, allTimeCost: 0)
    @Published var searchText = ""
    @Published var dataVersion = 0          // bumps whenever stored data changes, so views reload
    @Published var errorMessage: String?
    @Published var focusSearch = false

    private var timer: Timer?

    init() {
        var initError: String?
        do {
            store = try Store(path: Store.defaultURL().path)
        } catch {
            // Fall back to a temporary database so the app still opens and can show the error.
            let tmp = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-fallback.sqlite").path
            store = try! Store(path: tmp)
            initError = "Could not open the database: \(error). Using a temporary database."
        }
        let loaded = JSON.decode(AppSettings.self, store.setting("app.settings")) ?? AppSettings()
        settings = loaded
        aiClient = AIClient(config: loaded.ai, http: http, store: store, secrets: Keychain.shared)
        engine = IngestionEngine(store: store, http: http, secrets: Keychain.shared, ai: aiClient,
                                 scorer: RelevanceScorer(weights: loaded.weights, interestKeywords: loaded.interests))
        pageMonitor = PageMonitor(store: store, http: http, ai: aiClient)
        imageFetcher = ImageFetcher(store: store, http: http)
        researchMonitor = ResearchMonitor(store: store, client: PubMedClient(http: http, apiKey: Keychain.shared.secret("ncbi.apiKey")))

        let s = store
        Log.sink = { level, source, message in s.log(level: level, source: source, message: message) }
        store.seedSourcesIfNeeded(DefaultSources.all)
        store.upgradeBuiltinSources(DefaultSources.all, version: DefaultSources.upgrades.version, ids: DefaultSources.upgrades.ids)
        store.seedWatchlistsIfNeeded(DefaultSources.watchlists)
        store.seedPagesIfNeeded(DefaultSources.pages)
        if store.savedSearches().isEmpty && store.setting("seeded.searches") == nil {
            store.addSavedSearch(name: "Early weightbearing after foot & ankle surgery", query: "(early weightbearing OR early weight-bearing) AND (foot OR ankle)", notify: true)
            store.addSavedSearch(name: "AI in podiatry", query: "(artificial intelligence OR machine learning OR deep learning) AND (podiatr* OR diabetic foot OR foot ulcer)", notify: true)
            store.setSetting("seeded.searches", "1")
        }
        lastRefresh = store.setting("lastRefresh").flatMap { Formatters.iso.date(from: $0) }

        errorMessage = initError
        wireEvents()
        reload()
        pageMonitor.explainWithAI = loaded.ai.explainPageChanges
        pageMonitor.alertThreshold = loaded.pageAlertThreshold
        // Snapshot runs only read the database: no notifications, no background refresh.
        if !Snapshot.requested {
            Notifier.shared.requestAuthorization()
            startScheduler()
        }
    }

    // MARK: Data

    func reload() {
        counts = store.counts()
        watchlists = store.watchlists()
        sources = store.sources()
        usage = store.usageSummary()
        dataVersion += 1
    }

    private func persistSettings(oldValue: AppSettings) {
        store.setSetting("app.settings", JSON.encode(settings))
        aiClient.config = settings.ai
        pageMonitor.explainWithAI = settings.ai.explainPageChanges
        pageMonitor.alertThreshold = settings.pageAlertThreshold
        if settings.weights != oldValue.weights || settings.interests != oldValue.interests {
            engine.scorer = RelevanceScorer(weights: settings.weights, interestKeywords: settings.interests)
            let engine = self.engine
            Task.detached { engine.rescoreRecent(); await MainActor.run { self.reload() } }
        }
        if settings.refreshMinutes != oldValue.refreshMinutes { startScheduler() }
    }

    // MARK: Refresh & scheduling

    func startScheduler() {
        timer?.invalidate()
        // Tick every 5 minutes; each source/page also has its own interval.
        timer = Timer.scheduledTimer(withTimeInterval: 300, repeats: true) { [weak self] _ in
            Task { @MainActor in await self?.tick() }
        }
        Task { @MainActor in
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            await self.tick()
            await self.fetchImages()
        }
    }

    func tick() async {
        guard !isRefreshing else { return }
        let globalDue = lastRefresh.map { Date().timeIntervalSince($0) >= Double(settings.refreshMinutes) * 60 } ?? true
        let anyDue = store.sources().contains { $0.isDue } || store.monitoredPages().contains { $0.isDue }
        if globalDue || anyDue { await refresh(force: false) }
        await maybeGenerateScheduledDigest()
    }

    func refresh(force: Bool, only: [String]? = nil) async {
        guard !isRefreshing else { return }
        isRefreshing = true
        progress = "Starting…"
        let engine = self.engine
        let monitor = self.pageMonitor
        let research = self.researchMonitor
        engine.onProgress = { msg in Task { @MainActor in self.progress = msg } }
        let report = await Task.detached { () -> RefreshReport in
            var r = await engine.refresh(force: force, only: only)
            if only == nil {
                let changes = await monitor.checkDue(force: force)
                r.pageChanges = changes.filter(\.changed).count
                await research.runSavedSearches(minIntervalHours: force ? 0 : 12)
            }
            return r
        }.value
        lastReport = report
        lastRefresh = Date()
        if settings.retentionDays > 0 { _ = store.pruneOldArticles(olderThanDays: settings.retentionDays) }
        store.pruneLogs()
        progress = "\(report.inserted) new · \(report.failures) source issue(s)"
        isRefreshing = false
        reload()
        await fetchImages()
    }

    private var fetchingImages = false

    /// Finds pictures for new items in the background, then refreshes the views that show them.
    func fetchImages(rounds: Int = 3) async {
        guard !fetchingImages else { return }
        fetchingImages = true
        defer { fetchingImages = false }
        let fetcher = imageFetcher
        for _ in 0..<rounds {
            let found = await Task.detached(priority: .utility) { await fetcher.processPending(limit: 80) }.value
            dataVersion += 1
            if found == 0 && store.articlesNeedingImages(limit: 1).isEmpty { break }
        }
    }

    func testSource(_ s: Source) async -> (Bool, String) {
        let engine = self.engine
        let r = await Task.detached { await engine.test(source: s) }.value
        reload()
        return (r.ok, r.message)
    }

    // MARK: Events → notifications

    private func wireEvents() {
        let handler: @Sendable (PulseEvent) -> Void = { event in
            Task { @MainActor [weak self] in self?.handle(event) }
        }
        engine.onEvent = handler
        pageMonitor.onEvent = handler
        researchMonitor.onEvent = handler
    }

    private var notifiedThisRun = Set<Int64>()

    private func handle(_ event: PulseEvent) {
        let s = settings
        switch event {
        case .highPriority(let a):
            guard s.notifyHighPriority, a.relevance >= s.notificationThreshold, notifiedThisRun.insert(a.id).inserted else { return }
            Notifier.shared.post(title: "\(a.category.title) · \(Int(a.relevance))", body: a.title, settings: s, userInfo: ["article": "\(a.id)"])
        case .watchlistMatch(let name, let a):
            guard s.notifyWatchlists, notifiedThisRun.insert(a.id).inserted else { return }
            Notifier.shared.post(title: "Watchlist: \(name)", body: a.title, settings: s, userInfo: ["article": "\(a.id)"])
        case .namesMentioned(let names, let a):
            guard s.notifyNamesMentioned else { return }
            Notifier.shared.post(title: "Names mentioned in a discussion", body: "\(names.prefix(3).joined(separator: ", ")) — \(a.title)",
                                 settings: s, userInfo: ["article": "\(a.id)"])
        case .legislative(let a):
            guard s.notifyLegislation, a.relevance >= s.notificationThreshold - 15, notifiedThisRun.insert(a.id).inserted else { return }
            Notifier.shared.post(title: "Legislative update", body: a.title, settings: s, userInfo: ["article": "\(a.id)"])
        case .pageChanged(let page, let summary, _, _):
            guard s.notifyPageChanges else { return }
            Notifier.shared.post(title: "Page changed: \(page)", body: summary, settings: s)
        case .newResearch(let name, let count):
            guard s.notifyResearch else { return }
            Notifier.shared.post(title: "New research: \(name)", body: "\(count) new PubMed result(s)", settings: s)
        case .digestReady(let week):
            guard s.notifyDigest else { return }
            Notifier.shared.post(title: "Weekly digest ready", body: "Week ending \(Formatters.shortDate.string(from: week))", settings: s)
        }
    }

    // MARK: Article actions

    func toggleSaved(_ a: Article) { store.setSaved(a.id, !a.isSaved); reload() }
    func setRead(_ a: Article, _ read: Bool = true) {
        guard a.isRead != read else { return }
        store.setRead(a.id, read)
        refreshUnread()
    }
    func markAllRead(matching q: ArticleQuery) { store.markAllRead(matching: q); reload() }

    /// Updates the sidebar badges without making the open list reload.
    func refreshUnread() {
        counts = store.counts()
        watchlists = store.watchlists()
    }

    func analyze(_ a: Article) async {
        let engine = self.engine
        do {
            _ = try await Task.detached { try await engine.analyze(a) }.value
        } catch {
            errorMessage = "\(error)"
        }
        reload()
    }

    // MARK: Digest

    @Published var isBuildingDigest = false

    func generateDigest() async -> Digest? {
        isBuildingDigest = true
        defer { isBuildingDigest = false }
        let builder = DigestBuilder(store: store, ai: aiClient)
        let result = await Task.detached { await builder.build() }.value
        let id = store.saveDigest(weekStart: result.weekStart, weekEnd: result.weekEnd, markdown: result.markdown, usedAI: result.usedAI)
        store.setSetting("digest.lastGenerated", Formatters.iso.string(from: Date()))
        handle(.digestReady(weekOf: result.weekEnd))
        reload()
        return store.digests().first { $0.id == id }
    }

    private func maybeGenerateScheduledDigest() async {
        guard settings.autoDigest else { return }
        let cal = Calendar.current
        let now = Date()
        guard cal.component(.weekday, from: now) == settings.digestWeekday, cal.component(.hour, from: now) >= settings.digestHour else { return }
        if let last = store.setting("digest.lastGenerated").flatMap({ Formatters.iso.date(from: $0) }),
           now.timeIntervalSince(last) < 6 * 86_400 { return }
        _ = await generateDigest()
    }

    // MARK: Launch at login

    var launchAtLogin: Bool {
        get { SMAppService.mainApp.status == .enabled }
        set {
            do {
                if newValue { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            } catch { errorMessage = "Launch at login: \(error.localizedDescription)" }
            objectWillChange.send()
        }
    }
}
