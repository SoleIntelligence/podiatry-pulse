import SwiftUI
import Charts
import PulseCore

/// The daily briefing, as a visual overview: lead stories, stat tiles, a state activity map,
/// a two-week activity chart, dated events, forum pulse and emerging topics.
struct TodayView: View {
    @EnvironmentObject var model: AppModel
    @State private var data = TodayData()
    @State private var reading: Article?
    @State private var selectedState: String?

    struct TodayData {
        var lead: Article?
        var secondary: [Article] = []
        var breaking: [Article] = []
        var policy: [Article] = []
        var research: [Article] = []
        var discussions: [Article] = []
        var upcoming: [Article] = []
        var watched: [WatchedItem] = []
        var changes: [PageChange] = []
        var volume: [VolumePoint] = []
        var trends: [TrendDetector.Trend] = []
        var states: [String: [Article]] = [:]
        var tiles: [StatTileData] = []
        var newToday = 0
    }

    var body: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 26) {
                    header
                    heroBand
                    statTiles
                    HStack(alignment: .top, spacing: 20) {
                        mapPanel.frame(maxWidth: .infinity)
                        stateStories.frame(width: 330)
                    }
                    HStack(alignment: .top, spacing: 20) {
                        activityChart.frame(maxWidth: .infinity)
                        trendCloud.frame(width: 400)
                    }
                    deadlineStrip
                    LazyVGrid(columns: [GridItem(.adaptive(minimum: 360), spacing: 20, alignment: .top)], alignment: .leading, spacing: 20) {
                        forumPulse
                        storyPanel("Policy developments", "legislation, CMS, regulation", symbol: "building.columns", data.policy)
                        storyPanel("New research", "PubMed, last 7 days", symbol: "books.vertical", data.research)
                        storyPanel("Breaking professional news", "published in the last 48 hours", symbol: "bolt", data.breaking)
                        watchedPanel
                        changesPanel
                    }
                }
                .padding(28)
                .frame(maxWidth: 1320, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)

            if let a = reading {
                Color.black.opacity(0.28).ignoresSafeArea().onTapGesture { close() }
                ReaderPanel(article: a, onChange: { load(); reading = model.store.article(id: a.id) ?? a }, onClose: close)
                    .frame(maxWidth: 900)
                    .padding(.vertical, 18)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                    .zIndex(1)
            }
        }
        .navigationTitle("Today")
        .onAppear(perform: load)
        .onChange(of: model.dataVersion) { load() }
    }

    func open(_ a: Article) {
        model.setRead(a)
        var opened = a
        opened.isRead = true
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { reading = opened }
    }

    func close() { withAnimation(.easeOut(duration: 0.2)) { reading = nil } }

    // MARK: Data

    func load() {
        let store = model.store
        var d = TodayData()
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        func dayIndex(_ date: Date) -> Int? {
            let n = cal.dateComponents([.day], from: cal.startOfDay(for: date), to: today).day ?? 99
            return n >= 0 && n < 14 ? 13 - n : nil
        }

        var q = ArticleQuery()
        q.since = Date().daysAgo(3)
        q.limit = 400
        let recent = store.articles(q).filter { !$0.isLateDiscovery }
        let candidates = recent.filter { $0.kind != .discussion && $0.kind != .pageChange }
        // Lead slots go to genuinely recent stories: published in the last 7 days (or undated) and not an old page re-dated.
        let fresh = candidates.filter { a in !a.headlineLooksOld && (a.publishedAt.map { $0 > Date().daysAgo(7) } ?? true) }
        let leadPool = fresh.count >= 4 ? fresh : fresh + candidates.filter { c in !fresh.contains { $0.id == c.id } && !c.headlineLooksOld }
            + candidates.filter { $0.headlineLooksOld }
        // Prefer a story with a real photo for the lead.
        d.lead = leadPool.prefix(6).first { $0.imagePath != nil } ?? leadPool.first
        d.secondary = Array(leadPool.filter { $0.id != d.lead?.id }.prefix(3))
        let topIDs = Set(([d.lead].compactMap { $0 } + d.secondary).map(\.id))
        d.breaking = Array(recent.filter { $0.isBreaking && !topIDs.contains($0.id) && $0.kind != .research && $0.kind != .discussion }.prefix(5))
        d.policy = Array(recent.filter { $0.category == .legislation && !topIDs.contains($0.id) }.prefix(5))
        var rq = ArticleQuery(); rq.kinds = [.research]; rq.since = Date().daysAgo(7); rq.limit = 5
        d.research = store.articles(rq)
        var dq = ArticleQuery(); dq.kinds = [.discussion]; dq.since = Date().daysAgo(4); dq.limit = 40; dq.sort = .discovered
        d.discussions = store.articles(dq)
        var uq = ArticleQuery(); uq.since = Date().daysAgo(120); uq.limit = 2000; uq.sort = .discovered
        d.upcoming = Array(store.articles(uq).filter { ($0.eventDate ?? .distantPast) > Date().daysAgo(1) }
            .sorted { $0.eventDate! < $1.eventDate! }.prefix(12))

        var watchDays = [Int](repeating: 0, count: 14)
        var watchTotal = 0
        for w in model.watchlists {
            watchTotal += w.unreadCount
            var wq = ArticleQuery(); wq.watchlistID = w.id; wq.since = Date().daysAgo(14); wq.limit = 500; wq.sort = .discovered
            let hits = store.articles(wq)
            for a in hits { if let i = dayIndex(a.discoveredAt) { watchDays[i] += 1 } }
            for a in hits where !a.isRead && d.watched.count < 6 { d.watched.append(WatchedItem(name: w.name, article: a)) }
        }

        let allChanges = store.pageChanges(limit: 300)
        d.changes = Array(allChanges.prefix(5))
        var changeDays = [Int](repeating: 0, count: 14)
        for c in allChanges { if let i = dayIndex(c.detectedAt) { changeDays[i] += 1 } }

        // Every day of the window gets a value for every category seen, so the stacked areas start at the left edge.
        let raw = store.dailyVolume(days: 14)
        let seenCats = Set(raw.map(\.category))
        var byKey: [String: Int] = [:]
        for r in raw { byKey["\(cal.startOfDay(for: r.day).timeIntervalSince1970)-\(r.category.rawValue)"] = r.count }
        for i in 0..<14 {
            let day = cal.date(byAdding: .day, value: i - 13, to: today)!
            for c in IntelCategory.allCases where seenCats.contains(c) {
                d.volume.append(VolumePoint(day: day, category: c, count: byKey["\(day.timeIntervalSince1970)-\(c.rawValue)"] ?? 0))
            }
        }
        d.trends = Array(TrendDetector.trends(current: store.tagCounts(since: Date().daysAgo(7)),
                                              baseline: store.tagCounts(since: Date().daysAgo(28), until: Date().daysAgo(7))).prefix(14))

        // Two weeks of everything, binned by the day it was found.
        var wk = ArticleQuery(); wk.since = Date().daysAgo(14); wk.limit = 6000; wk.sort = .discovered
        let twoWeeks = store.articles(wk)
        var newDays = [Int](repeating: 0, count: 14), highDays = newDays, nameDays = newDays
        for a in twoWeeks {
            guard let i = dayIndex(a.discoveredAt) else { continue }
            newDays[i] += 1
            if a.relevance >= 70 { highDays[i] += 1 }
            if a.tags.contains("Names mentioned") { nameDays[i] += 1 }
        }
        d.newToday = twoWeeks.filter { $0.discoveredAt > Date().daysAgo(1) }.count
        let highToday = twoWeeks.filter { $0.discoveredAt > Date().daysAgo(1) && $0.relevance >= 70 }.count
        let namesRecent = d.discussions.filter { $0.tags.contains("Names mentioned") }.count
        d.tiles = [
            StatTileData(title: "New today", value: d.newToday, note: "found in the last 24 hours", symbol: "sparkles.rectangle.stack", tint: Palette.color(.organization), series: newDays),
            StatTileData(title: "High relevance", value: highToday, note: "scored 70 or more today", symbol: "target", tint: Palette.color(.research), series: highDays),
            StatTileData(title: "Watchlist hits", value: watchTotal, note: "unread matches", symbol: "binoculars.fill", tint: Palette.color(.politics), series: watchDays),
            StatTileData(title: "Page changes", value: changeDays.suffix(7).reduce(0, +), note: "on watched sites this week", symbol: "doc.text.magnifyingglass", tint: Palette.color(.conference), series: changeDays),
            StatTileData(title: "Names on forums", value: namesRecent, note: "posts naming people, 4 days", symbol: "person.crop.circle.badge.exclamationmark", tint: .orange, series: nameDays),
        ]

        // State activity: legislative and regulatory stories in the last 90 days that name a state.
        var sq = ArticleQuery(); sq.since = Date().daysAgo(90); sq.limit = 4000
        var states: [String: [Article]] = [:]
        for a in store.articles(sq) {
            for s in USStates.mentioned(in: a) { states[s, default: []].append(a) }
        }
        d.states = states.mapValues { Array($0.sorted { $0.relevance > $1.relevance }) }
        data = d
    }

    // MARK: Header

    var header: some View {
        HStack(alignment: .lastTextBaseline) {
            VStack(alignment: .leading, spacing: 4) {
                Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day().year())
                    .font(.caption.weight(.semibold)).textCase(.uppercase).kerning(0.8).foregroundStyle(.secondary)
                Text("Daily Intelligence Briefing").font(.system(size: 34, weight: .bold, design: .serif))
                Text(briefingLine).font(.callout).foregroundStyle(.secondary)
            }
            Spacer()
        }
    }

    var briefingLine: String {
        var parts = ["\(data.newToday) new items in the last 24 hours"]
        if !data.breaking.isEmpty { parts.append("\(data.breaking.count) published in the last 48 hours") }
        if !data.watched.isEmpty { parts.append("\(data.watched.count) unread watchlist matches") }
        if let next = data.upcoming.first(where: { ($0.eventDate ?? .distantPast) > Date() }), let ev = next.eventDate {
            parts.append("next date: \(Formatters.shortDate.string(from: ev))")
        }
        return parts.joined(separator: " · ")
    }

    // MARK: Hero band

    @ViewBuilder var heroBand: some View {
        if let lead = data.lead {
            HStack(alignment: .top, spacing: 18) {
                Button { open(lead) } label: { LeadStoryCard(article: lead, height: 400, label: "Lead story") }
                    .buttonStyle(.plain)
                    .frame(maxWidth: .infinity)
                VStack(spacing: 12) {
                    ForEach(data.secondary) { a in
                        Button { open(a) } label: { SecondaryStory(article: a) }.buttonStyle(.plain)
                    }
                    Spacer(minLength: 0)
                }
                .frame(width: 380, height: 400)
            }
        } else {
            EmptyStateView(symbol: "newspaper", title: "No stories yet", message: "Refresh to pull today's sources. The first run takes a minute or two.")
                .frame(height: 240)
                .background(RoundedRectangle(cornerRadius: 18).fill(.regularMaterial))
        }
    }

    // MARK: Stat tiles

    var statTiles: some View {
        LazyVGrid(columns: [GridItem(.adaptive(minimum: 210), spacing: 14)], spacing: 14) {
            ForEach(data.tiles) { StatTile(data: $0) }
        }
    }

    // MARK: State map

    var mapPanel: some View {
        Surface {
            VStack(alignment: .leading, spacing: 12) {
                PanelTitle(title: "State activity", detail: "stories naming a state in legislative or board news, last 90 days · hover for details", symbol: "map")
                StateMap(counts: data.states.mapValues(\.count), selected: $selectedState)
                    .frame(height: 380)
                MapLegend(maxCount: data.states.values.map(\.count).max() ?? 0)
            }
        }
    }

    var stateStories: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                let name = selectedState ?? topState
                PanelTitle(title: name.map { USStates.name(for: $0) } ?? "Pick a state",
                           detail: name.map { "\(data.states[$0]?.count ?? 0) stories" } ?? "click a tile on the map", symbol: "mappin.and.ellipse")
                if let s = name, let list = data.states[s], !list.isEmpty {
                    ScrollView {
                        VStack(alignment: .leading, spacing: 10) {
                            ForEach(list.prefix(12)) { a in
                                Button { open(a) } label: { MiniStory(article: a) }.buttonStyle(.plain)
                            }
                        }
                    }
                    .frame(height: 380)
                } else {
                    Text("No state-level stories on file yet. States light up as legislative and board news comes in.")
                        .font(.callout).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, minHeight: 380, alignment: .topLeading)
                }
            }
        }
    }

    var topState: String? { data.states.max { $0.value.count < $1.value.count }?.key }

    // MARK: Activity chart

    var activityChart: some View {
        Surface {
            VStack(alignment: .leading, spacing: 12) {
                PanelTitle(title: "Two weeks of intelligence", detail: "items found per day, by category", symbol: "chart.xyaxis.line")
                if data.volume.isEmpty {
                    Text("No activity yet.").font(.callout).foregroundStyle(.secondary).frame(height: 240)
                } else {
                    let cats = IntelCategory.allCases.filter { c in data.volume.contains { $0.category == c } }
                    Chart(data.volume) { p in
                        AreaMark(x: .value("Day", p.day, unit: .day), y: .value("Items", p.count), stacking: .standard)
                            .foregroundStyle(by: .value("Category", p.category.shortTitle))
                            .interpolationMethod(.monotone)
                    }
                    .chartForegroundStyleScale(domain: cats.map(\.shortTitle), range: cats.map { Palette.color($0) })
                    .chartXScale(domain: Calendar.current.date(byAdding: .day, value: -13, to: Calendar.current.startOfDay(for: Date()))! ... Calendar.current.startOfDay(for: Date()))
                    .chartXAxis { AxisMarks(values: .stride(by: .day, count: 2)) { _ in
                        AxisGridLine().foregroundStyle(Palette.hairline)
                        AxisValueLabel(format: .dateTime.month(.abbreviated).day())
                    } }
                    .chartYAxis { AxisMarks(position: .leading) { _ in
                        AxisGridLine().foregroundStyle(Palette.hairline)
                        AxisValueLabel()
                    } }
                    .chartLegend(position: .bottom, alignment: .leading, spacing: 10)
                    .frame(height: 260)
                }
            }
        }
    }

    // MARK: Trend cloud

    var trendCloud: some View {
        Surface {
            VStack(alignment: .leading, spacing: 12) {
                PanelTitle(title: "Emerging topics", detail: "size = mentions this week, color = rise vs the prior 3 weeks", symbol: "flame")
                if data.trends.isEmpty {
                    Text("Not enough history yet to detect trends. This fills in after a few weeks of collection.")
                        .font(.callout).foregroundStyle(.secondary).frame(maxWidth: .infinity, minHeight: 260, alignment: .topLeading)
                } else {
                    let maxCurrent = Double(data.trends.map(\.current).max() ?? 1)
                    FlowLayout(spacing: 8) {
                        ForEach(data.trends) { t in
                            TrendBubble(trend: t, scale: sqrt(Double(t.current) / maxCurrent), heat: t.baselineWeekly < 0.5 ? 0.3 : min(1, max(0, (t.lift - 1) / 4)))
                        }
                    }
                    .frame(minHeight: 260, alignment: .top)
                }
            }
        }
    }

    // MARK: Deadlines

    var deadlineStrip: some View {
        VStack(alignment: .leading, spacing: 10) {
            PanelTitle(title: "Coming up", detail: "conference dates and comment deadlines", symbol: "calendar")
            if data.upcoming.isEmpty {
                Text("No dated events or comment deadlines on file.").font(.callout).foregroundStyle(.secondary)
            } else {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 12) {
                        ForEach(data.upcoming) { a in
                            Button { open(a) } label: { DateCard(article: a) }.buttonStyle(.plain)
                        }
                    }
                    .padding(.vertical, 4)
                }
            }
        }
    }

    // MARK: Panels

    var forumPulse: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                let named = data.discussions.filter { $0.tags.contains("Names mentioned") }.count
                PanelTitle(title: "Forum pulse", detail: "\(data.discussions.count) posts in 4 days" + (named > 0 ? " · \(named) name people" : ""),
                           symbol: "bubble.left.and.bubble.right")
                if data.discussions.isEmpty {
                    Text("No forum posts yet. Reddit needs credentials in Settings › Integrations.").font(.callout).foregroundStyle(.secondary)
                }
                ForEach(data.discussions.prefix(6)) { a in
                    Button { open(a) } label: { ForumRow(article: a) }.buttonStyle(.plain)
                }
            }
        }
    }

    func storyPanel(_ title: String, _ detail: String, symbol: String, _ items: [Article]) -> some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                PanelTitle(title: title, detail: detail, symbol: symbol)
                if items.isEmpty { Text("Nothing new.").font(.callout).foregroundStyle(.tertiary) }
                ForEach(items) { a in
                    Button { open(a) } label: { MiniStory(article: a) }.buttonStyle(.plain)
                }
            }
        }
    }

    var watchedPanel: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                PanelTitle(title: "Watched topics", detail: "unread matches", symbol: "binoculars")
                if data.watched.isEmpty { Text("No unread watchlist matches.").font(.callout).foregroundStyle(.tertiary) }
                ForEach(data.watched) { w in
                    Button { open(w.article) } label: { MiniStory(article: w.article, prefix: w.name) }.buttonStyle(.plain)
                }
            }
        }
    }

    var changesPanel: some View {
        Surface {
            VStack(alignment: .leading, spacing: 10) {
                PanelTitle(title: "Changed webpages", detail: "organization sites", symbol: "doc.on.doc")
                if data.changes.isEmpty { Text("No changes detected yet. The first checks create baselines.").font(.callout).foregroundStyle(.tertiary) }
                ForEach(data.changes) { c in
                    Button { model.selection = .pageChanges } label: { ChangeRow(change: c) }.buttonStyle(.plain)
                }
            }
        }
    }
}

// MARK: - Building blocks

/// A rounded material surface used by every Today panel.
struct Surface<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        content
            .padding(18)
            .frame(maxWidth: .infinity, alignment: .topLeading)
            .background(RoundedRectangle(cornerRadius: 18, style: .continuous).fill(Palette.card))
            .overlay(RoundedRectangle(cornerRadius: 18, style: .continuous).strokeBorder(Palette.hairline))
    }
}

struct PanelTitle: View {
    let title: String
    var detail: String? = nil
    var symbol: String
    var body: some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
            Text(title).font(.system(size: 17, weight: .semibold, design: .serif))
            if let d = detail { Text(d).font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            Spacer(minLength: 0)
        }
        .accessibilityAddTraits(.isHeader)
    }
}

struct SecondaryStory: View {
    let article: Article
    @State private var hover = false
    var body: some View {
        HStack(spacing: 12) {
            ArticleImage(article: article, compact: true)
                .frame(width: 118, height: 100)
                .clipShape(RoundedRectangle(cornerRadius: 10, style: .continuous))
            VStack(alignment: .leading, spacing: 5) {
                HStack(spacing: 6) {
                    CategoryChip(category: article.category)
                    FreshnessBadge(article: article)
                    Spacer(minLength: 0)
                    RelevanceRing(score: article.relevance, size: 24)
                }
                Text(article.title).font(.system(size: 14.5, weight: .semibold, design: .serif)).lineLimit(3)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    FaviconView(host: article.publisherHost, name: article.extra["publisher"] ?? article.sourceName, size: 14)
                    Text(article.extra["publisher"] ?? article.sourceName).lineLimit(1)
                    Text("·")
                    CompactDate(article: article)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(10)
        .frame(maxWidth: .infinity, minHeight: 120, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(hover ? 0.14 : 0.04), radius: hover ? 12 : 4, y: hover ? 6 : 2)
        .offset(y: hover ? -2 : 0)
        .opacity(article.isRead ? 0.75 : 1)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .contentShape(Rectangle())
    }
}

/// One-line story with a small thumbnail, for panels.
struct MiniStory: View {
    let article: Article
    var prefix: String? = nil
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ArticleImage(article: article, compact: true)
                .frame(width: 54, height: 42)
                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
            VStack(alignment: .leading, spacing: 3) {
                if let p = prefix { Text(p).font(.caption2.weight(.bold)).foregroundStyle(Palette.color(.politics)) }
                Text(article.title).font(.system(size: 13, weight: article.isRead ? .regular : .semibold)).lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 5) {
                    Text(article.extra["publisher"] ?? article.sourceName).lineLimit(1)
                    Text("·")
                    CompactDate(article: article)
                    FreshnessBadge(article: article)
                    Spacer(minLength: 0)
                    RelevanceRing(score: article.relevance, size: 20)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(article.isRead ? 0.72 : 1)
        .contentShape(Rectangle())
    }
}

struct ForumRow: View {
    let article: Article
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            ZStack {
                Circle().fill(Palette.color(.discussion).opacity(0.15))
                Image(systemName: "bubble.left.fill").font(.system(size: 13)).foregroundStyle(Palette.color(.discussion))
            }
            .frame(width: 32, height: 32)
            VStack(alignment: .leading, spacing: 3) {
                Text(article.title).font(.system(size: 13, weight: article.isRead ? .regular : .semibold)).lineLimit(2)
                    .multilineTextAlignment(.leading)
                HStack(spacing: 8) {
                    Text(article.extra["publisher"] ?? article.sourceName).fontWeight(.medium)
                    if let s = article.extra["score"] { Label(s, systemImage: "arrow.up").labelStyle(ChipLabelStyle()) }
                    if let c = article.extra["comments"] { Label(c, systemImage: "bubble.left").labelStyle(ChipLabelStyle()) }
                    CompactDate(article: article)
                    if article.tags.contains("Names mentioned") {
                        Label("Names people", systemImage: "exclamationmark.triangle.fill")
                            .labelStyle(ChipLabelStyle()).foregroundStyle(.orange)
                            .help("Named: " + article.entities.filter { $0.type == "person" }.map(\.name).joined(separator: ", "))
                    }
                    Spacer(minLength: 0)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .opacity(article.isRead ? 0.72 : 1)
        .contentShape(Rectangle())
    }
}

struct ChangeRow: View {
    let change: PageChange
    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            FaviconView(host: URL(string: change.pageURL)?.host?.replacingOccurrences(of: "www.", with: ""), name: change.pageName, size: 28)
            VStack(alignment: .leading, spacing: 3) {
                HStack {
                    if !change.isRead { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                    Text(change.pageName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                    Spacer()
                    SignificanceBadge(value: change.significance)
                }
                Text(change.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 8) {
                    Text("+\(change.added)").foregroundStyle(Palette.color(.employment))
                    Text("−\(change.removed)").foregroundStyle(Palette.color(.legislation))
                    Text(change.detectedAt.relativeDescription).foregroundStyle(.tertiary).help(Formatters.dateTime.string(from: change.detectedAt))
                }
                .font(.caption2.monospacedDigit())
            }
        }
        .contentShape(Rectangle())
    }
}

struct DateCard: View {
    let article: Article
    @State private var hover = false
    var isDeadline: Bool { article.kind == .regulation || article.category == .legislation }
    var body: some View {
        let ev = article.eventDate ?? Date()
        let days = Calendar.current.dateComponents([.day], from: Calendar.current.startOfDay(for: Date()), to: Calendar.current.startOfDay(for: ev)).day ?? 0
        let tint = isDeadline ? Palette.color(.legislation) : Palette.color(.conference)
        VStack(alignment: .leading, spacing: 8) {
            HStack(alignment: .top) {
                VStack(alignment: .leading, spacing: -2) {
                    Text(ev, format: .dateTime.month(.abbreviated)).font(.system(size: 11, weight: .bold)).textCase(.uppercase).foregroundStyle(tint)
                    Text(ev, format: .dateTime.day()).font(.system(size: 30, weight: .bold, design: .serif))
                }
                Spacer()
                Text(days <= 0 ? "Today" : days == 1 ? "Tomorrow" : "in \(days) days")
                    .font(.caption2.weight(.semibold)).padding(.horizontal, 7).padding(.vertical, 3)
                    .background(Capsule().fill(tint.opacity(0.14))).foregroundStyle(tint)
            }
            Label(isDeadline ? "Deadline" : "Event", systemImage: isDeadline ? "hourglass" : "calendar")
                .font(.caption2.weight(.bold)).textCase(.uppercase).foregroundStyle(.secondary)
            Text(article.title).font(.system(size: 12.5, weight: .semibold)).lineLimit(3).multilineTextAlignment(.leading)
            Spacer(minLength: 0)
            Text(article.extra["publisher"] ?? article.sourceName).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(12)
        .frame(width: 200, height: 176, alignment: .topLeading)
        .background(RoundedRectangle(cornerRadius: 14, style: .continuous).fill(Palette.card))
        .overlay(alignment: .top) { Rectangle().fill(tint).frame(height: 3).clipShape(RoundedRectangle(cornerRadius: 2)).padding(.horizontal, 14) }
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(hover ? 0.14 : 0.03), radius: hover ? 10 : 3, y: hover ? 5 : 1)
        .offset(y: hover ? -2 : 0)
        .animation(.easeOut(duration: 0.15), value: hover)
        .onHover { hover = $0 }
        .contentShape(Rectangle())
    }
}

// MARK: - Stat tiles

struct StatTileData: Identifiable {
    var title: String
    var value: Int
    var note: String
    var symbol: String
    var tint: Color
    var series: [Int]
    var id: String { title }
}

struct StatTile: View {
    let data: StatTileData
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            HStack(spacing: 6) {
                Image(systemName: data.symbol).symbolRenderingMode(.hierarchical).foregroundStyle(data.tint)
                Text(data.title).font(.system(size: 11, weight: .semibold)).textCase(.uppercase).kerning(0.5).foregroundStyle(.secondary)
            }
            HStack(alignment: .bottom) {
                Text("\(data.value)").font(.system(size: 34, weight: .bold, design: .rounded)).monospacedDigit()
                Spacer(minLength: 8)
                Sparkline(values: data.series, tint: data.tint).frame(width: 96, height: 34)
            }
            Text(data.note).font(.caption).foregroundStyle(.secondary).lineLimit(1)
        }
        .padding(14)
        .background(RoundedRectangle(cornerRadius: 16, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).strokeBorder(Palette.hairline))
        .accessibilityElement(children: .combine)
        .accessibilityLabel("\(data.title): \(data.value), \(data.note)")
    }
}

/// 14-day trend line with a soft fill and a dot on today.
struct Sparkline: View {
    let values: [Int]
    let tint: Color
    var body: some View {
        GeometryReader { g in
            let maxV = max(1, values.max() ?? 1)
            let step = values.count > 1 ? g.size.width / CGFloat(values.count - 1) : 0
            let pts = values.enumerated().map { i, v in
                CGPoint(x: CGFloat(i) * step, y: g.size.height - 3 - (g.size.height - 6) * CGFloat(v) / CGFloat(maxV))
            }
            ZStack {
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: CGPoint(x: first.x, y: g.size.height))
                    pts.forEach { p.addLine(to: $0) }
                    p.addLine(to: CGPoint(x: pts.last!.x, y: g.size.height))
                    p.closeSubpath()
                }
                .fill(LinearGradient(colors: [tint.opacity(0.28), tint.opacity(0.02)], startPoint: .top, endPoint: .bottom))
                Path { p in
                    guard let first = pts.first else { return }
                    p.move(to: first)
                    pts.dropFirst().forEach { p.addLine(to: $0) }
                }
                .stroke(tint, style: StrokeStyle(lineWidth: 1.8, lineCap: .round, lineJoin: .round))
                if let last = pts.last {
                    Circle().fill(tint).frame(width: 5, height: 5).position(last)
                }
            }
        }
        .help("Last 14 days: " + values.map(String.init).joined(separator: ", "))
    }
}

// MARK: - Trend bubbles

struct TrendBubble: View {
    let trend: TrendDetector.Trend
    let scale: Double
    let heat: Double
    var body: some View {
        let d = 62 + 58 * scale
        let tint = Palette.color(.legislation)
        ZStack {
            Circle().fill(tint.opacity(0.14 + 0.55 * heat))
            Circle().strokeBorder(tint.opacity(0.5), lineWidth: 1)
            VStack(spacing: 1) {
                Text(trend.term).font(.system(size: 11 + 3 * scale, weight: .semibold))
                    .multilineTextAlignment(.center).lineLimit(2).minimumScaleFactor(0.6)
                Text(trend.baselineWeekly < 0.5 ? "new" : String(format: "%.1f×", trend.lift)).font(.system(size: 10, weight: .bold).monospacedDigit())
                    .foregroundStyle(heat > 0.55 ? Color.white.opacity(0.9) : .secondary)
            }
            .foregroundStyle(heat > 0.55 ? .white : .primary)
            .padding(8)
        }
        .frame(width: d, height: d)
        .help(trend.baselineWeekly < 0.5 ? "\(trend.term): \(trend.current) mentions this week, none in the prior 3 weeks" : "\(trend.term): \(trend.current) mentions this week, \(String(format: "%.1f", trend.lift))× the prior 3-week average")
    }
}

// MARK: - State tile map

/// Choropleth of the US: each state shaded by story count. Hover shows the name and count; click selects.
struct StateMap: View {
    static let border = Color(light: NSColor.white, dark: NSColor(hex: 0x141417))
    let counts: [String: Int]
    @Binding var selected: String?
    @State private var hovered: String?
    @State private var hoverPoint: CGPoint = .zero

    /// State outlines as Paths in map units (975 x 610), built once.
    @MainActor static let paths: [(shape: StateShape, path: Path)] = StateShapes.all.map { s in
        var p = Path()
        for ring in s.rings {
            guard let first = ring.first else { continue }
            p.move(to: CGPoint(x: first.x, y: first.y))
            for pt in ring.dropFirst() { p.addLine(to: CGPoint(x: pt.x, y: pt.y)) }
            p.closeSubpath()
        }
        return (s, p)
    }

    func transform(_ size: CGSize) -> CGAffineTransform {
        let scale = min(size.width / StateShapes.width, size.height / StateShapes.height)
        let dx = (size.width - StateShapes.width * scale) / 2
        let dy = (size.height - StateShapes.height * scale) / 2
        return CGAffineTransform(translationX: dx, y: dy).scaledBy(x: scale, y: scale)
    }

    func state(at point: CGPoint, size: CGSize) -> String? {
        let p = point.applying(transform(size).inverted())
        // Smallest match wins so DC is reachable inside Maryland's outline area.
        return Self.paths.filter { $0.path.contains(p, eoFill: true) }
            .min { $0.path.boundingRect.width * $0.path.boundingRect.height < $1.path.boundingRect.width * $1.path.boundingRect.height }?.shape.abbr
    }

    var body: some View {
        GeometryReader { g in
            let t = transform(g.size)
            let maxCount = max(1, counts.values.max() ?? 1)
            let scale = t.a
            ZStack(alignment: .topLeading) {
                Canvas { ctx, _ in
                    for (shape, path) in Self.paths {
                        let n = counts[shape.abbr] ?? 0
                        let p = path.applying(t)
                        ctx.fill(p, with: .color(MapLegend.fill(MapLegend.level(n, max: maxCount))), style: FillStyle(eoFill: true))
                        ctx.stroke(p, with: .color(Self.border), lineWidth: 1)
                    }
                    for key in [hovered, selected].compactMap({ $0 }) {
                        if let hit = Self.paths.first(where: { $0.shape.abbr == key }) {
                            ctx.stroke(hit.path.applying(t), with: .color(Palette.ink), lineWidth: key == selected ? 2 : 1.4)
                        }
                    }
                }
                // Labels only where there is activity, or for the selected state.
                ForEach(Self.paths.filter { (counts[$0.shape.abbr] ?? 0) > 0 || $0.shape.abbr == selected }, id: \.shape.abbr) { item in
                    let s = item.shape
                    let n = counts[s.abbr] ?? 0
                    let lp = CGPoint(x: s.labelPoint.x, y: s.labelPoint.y).applying(t)
                    let level = MapLegend.level(n, max: maxCount)
                    let small = s.largestRingBounds.width * scale < 26
                    VStack(spacing: -1) {
                        Text(s.abbr).font(.system(size: 10, weight: .bold, design: .rounded))
                        if n > 0 { Text("\(n)").font(.system(size: 9, weight: .semibold).monospacedDigit()) }
                    }
                    .foregroundStyle(small ? Palette.ink : (level >= 3 ? Color.white : Palette.ink))
                    .padding(.horizontal, small ? 3 : 0)
                    .background { if small { Capsule().fill(Palette.card.opacity(0.9)) } }
                    .position(small ? CGPoint(x: lp.x + 22, y: lp.y) : lp)
                    .allowsHitTesting(false)
                }
                if let h = hovered {
                    let n = counts[h] ?? 0
                    VStack(alignment: .leading, spacing: 1) {
                        Text(USStates.name(for: h)).font(.system(size: 12, weight: .semibold))
                        Text(n == 0 ? "No stories" : "\(n) stor\(n == 1 ? "y" : "ies") · click to list").font(.caption2).foregroundStyle(.secondary)
                    }
                    .padding(.horizontal, 9).padding(.vertical, 6)
                    .background(RoundedRectangle(cornerRadius: 8, style: .continuous).fill(.regularMaterial))
                    .overlay(RoundedRectangle(cornerRadius: 8, style: .continuous).strokeBorder(Palette.hairline))
                    .fixedSize()
                    .position(x: min(max(hoverPoint.x, 70), g.size.width - 70), y: max(hoverPoint.y - 30, 18))
                    .allowsHitTesting(false)
                }
            }
            .contentShape(Rectangle())
            .onContinuousHover { phase in
                switch phase {
                case .active(let p): hoverPoint = p; hovered = state(at: p, size: g.size)
                case .ended: hovered = nil
                }
            }
            .onTapGesture { p in
                if let s = state(at: p, size: g.size) { selected = selected == s ? nil : s }
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Map of state activity")
        .accessibilityValue(counts.filter { $0.value > 0 }.sorted { $0.value > $1.value }
            .map { "\(USStates.name(for: $0.key)) \($0.value)" }.joined(separator: ", "))
    }
}

struct MapLegend: View {
    let maxCount: Int
    static func level(_ n: Int, max: Int) -> Int {
        guard n > 0 else { return 0 }
        return min(4, 1 + Int((Double(n) / Double(Swift.max(1, max))) * 3.999))
    }
    static func fill(_ level: Int) -> Color {
        let base = Palette.color(.legislation)
        switch level {
        case 0: return Color.secondary.opacity(0.14)
        case 1: return base.opacity(0.22)
        case 2: return base.opacity(0.45)
        case 3: return base.opacity(0.72)
        default: return Palette.strong(.legislation)
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            Text("Fewer").font(.caption2).foregroundStyle(.secondary)
            ForEach(0..<5) { l in RoundedRectangle(cornerRadius: 3).fill(Self.fill(l)).frame(width: 22, height: 10) }
            Text("More").font(.caption2).foregroundStyle(.secondary)
            Spacer()
            if maxCount > 0 { Text("darkest = \(maxCount) stories").font(.caption2).foregroundStyle(.tertiary) }
        }
    }
}

enum USStates {
    static let names: [String: String] = [
        "AL": "Alabama", "AK": "Alaska", "AZ": "Arizona", "AR": "Arkansas", "CA": "California", "CO": "Colorado", "CT": "Connecticut",
        "DE": "Delaware", "FL": "Florida", "GA": "Georgia", "HI": "Hawaii", "ID": "Idaho", "IL": "Illinois", "IN": "Indiana", "IA": "Iowa",
        "KS": "Kansas", "KY": "Kentucky", "LA": "Louisiana", "ME": "Maine", "MD": "Maryland", "MA": "Massachusetts", "MI": "Michigan",
        "MN": "Minnesota", "MS": "Mississippi", "MO": "Missouri", "MT": "Montana", "NE": "Nebraska", "NV": "Nevada", "NH": "New Hampshire",
        "NJ": "New Jersey", "NM": "New Mexico", "NY": "New York", "NC": "North Carolina", "ND": "North Dakota", "OH": "Ohio", "OK": "Oklahoma",
        "OR": "Oregon", "PA": "Pennsylvania", "RI": "Rhode Island", "SC": "South Carolina", "SD": "South Dakota", "TN": "Tennessee",
        "TX": "Texas", "UT": "Utah", "VT": "Vermont", "VA": "Virginia", "WA": "Washington", "WV": "West Virginia", "WI": "Wisconsin", "WY": "Wyoming",
    ]
    static let abbrByName: [String: String] = Dictionary(uniqueKeysWithValues: names.map { ($1, $0) })
    static func name(for abbr: String) -> String { names[abbr] ?? abbr }

    /// Precompiled whole-word patterns for each state name.
    static let patterns: [(abbr: String, re: NSRegularExpression)] = names.compactMap { abbr, name in
        (try? NSRegularExpression(pattern: "\\b\(NSRegularExpression.escapedPattern(for: name))\\b")).map { (abbr, $0) }
    }

    /// States an article is about: tagged "place" entities, plus state names in the headline or summary of
    /// legislative or political stories. "Washington" in a headline usually means D.C., so it counts only as an entity.
    static func mentioned(in a: Article) -> Set<String> {
        var out = Set(a.entities.filter { $0.type == "place" }.compactMap { abbrByName[$0.name] })
        guard a.category == .legislation || a.category == .politics else { return out }
        let text = a.title + " " + a.summary.prefix(400)
        let title = text.replacingOccurrences(of: "West Virginia", with: "WV-STATE")
        if text.contains("West Virginia") { out.insert("WV") }
        let ns = title as NSString
        for (abbr, re) in patterns where abbr != "WA" && abbr != "WV" {
            if re.firstMatch(in: title, range: NSRange(location: 0, length: ns.length)) != nil { out.insert(abbr) }
        }
        return out
    }
}

// MARK: - Shared small types

struct VolumePoint: Identifiable {
    var day: Date
    var category: IntelCategory
    var count: Int
    var id: String { "\(day.timeIntervalSince1970)-\(category.rawValue)" }
}

struct MixPoint: Identifiable {
    var cat: IntelCategory
    var n: Int
    var id: String { cat.rawValue }
}

struct WatchedItem: Identifiable {
    var name: String
    var article: Article
    var id: String { "\(name)-\(article.id)" }
}

struct SignificanceBadge: View {
    let value: Double
    var body: some View {
        let label = value >= 0.6 ? "Substantive" : value >= 0.3 ? "Moderate" : "Minor"
        let color: Color = value >= 0.6 ? .red : value >= 0.3 ? .orange : .secondary
        Text(label).font(.caption2.weight(.semibold)).foregroundStyle(color)
            .help(String(format: "Significance %.0f%%", value * 100))
    }
}
