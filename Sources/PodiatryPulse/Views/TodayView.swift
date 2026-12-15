import SwiftUI
import Charts
import PulseCore

/// The daily briefing.
struct TodayView: View {
    @EnvironmentObject var model: AppModel
    @State private var data = TodayData()
    @State private var opened: Article?

    struct TodayData {
        var top: [Article] = []
        var breaking: [Article] = []
        var policy: [Article] = []
        var research: [Article] = []
        var discussions: [Article] = []
        var upcoming: [Article] = []
        var watched: [WatchedItem] = []
        var changes: [PageChange] = []
        var volume: [VolumePoint] = []
        var trends: [TrendDetector.Trend] = []
        var newToday = 0
    }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 22) {
                header
                statStrip
                chartsRow
                if !data.top.isEmpty { topDevelopments }
                LazyVGrid(columns: [GridItem(.flexible(), spacing: 28), GridItem(.flexible(), spacing: 28)], alignment: .leading, spacing: 22) {
                    panel("Breaking professional news", "published in the last 48 hours", data.breaking)
                    panel("Policy developments", "legislation, CMS, regulation", data.policy)
                    panel("New research", "PubMed, last 7 days", data.research)
                    panel("Trending discussions", "Reddit, SDN", data.discussions)
                    upcomingPanel
                    watchedPanel
                    changesPanel
                    trendsPanel
                }
            }
            .padding(28)
            .frame(maxWidth: 1280, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .navigationTitle("Today")
        .onAppear(perform: load)
        .onChange(of: model.dataVersion) { load() }
        .sheet(item: $opened) { a in
            VStack(spacing: 0) {
                ArticleDetailView(article: a, onChange: load)
                Divider()
                HStack { Spacer(); Button("Close") { opened = nil }.keyboardShortcut(.cancelAction) }.padding(10)
            }
            .frame(minWidth: 720, minHeight: 640)
        }
    }

    func load() {
        let store = model.store
        var d = TodayData()
        var q = ArticleQuery()
        q.since = Date().daysAgo(3)
        q.limit = 400
        let recent = store.articles(q).filter { !$0.isLateDiscovery }
        d.top = Array(recent.filter { $0.kind != .discussion && $0.kind != .pageChange }.prefix(5))
        let topIDs = Set(d.top.map(\.id))
        d.breaking = Array(recent.filter { $0.isBreaking && !topIDs.contains($0.id) && $0.kind != .research && $0.kind != .discussion }.prefix(6))
        d.policy = Array(recent.filter { $0.category == .legislation && !topIDs.contains($0.id) }.prefix(6))
        var rq = ArticleQuery(); rq.kinds = [.research]; rq.since = Date().daysAgo(7); rq.limit = 6
        d.research = store.articles(rq)
        var dq = ArticleQuery(); dq.kinds = [.discussion]; dq.since = Date().daysAgo(4); dq.limit = 6
        d.discussions = store.articles(dq)
        var uq = ArticleQuery(); uq.since = Date().daysAgo(90); uq.limit = 1000; uq.sort = .discovered
        d.upcoming = Array(store.articles(uq).filter { ($0.eventDate ?? .distantPast) > Date() }
            .sorted { $0.eventDate! < $1.eventDate! }.prefix(6))
        for w in model.watchlists where w.unreadCount > 0 {
            var wq = ArticleQuery(); wq.watchlistID = w.id; wq.unreadOnly = true; wq.limit = 2; wq.sort = .discovered
            for a in store.articles(wq) { d.watched.append(WatchedItem(name: w.name, article: a)) }
        }
        d.watched = Array(d.watched.prefix(6))
        d.changes = Array(store.pageChanges(limit: 6))
        d.volume = store.dailyVolume(days: 14).map { VolumePoint(day: $0.day, category: $0.category, count: $0.count) }
        d.trends = Array(TrendDetector.trends(current: store.tagCounts(since: Date().daysAgo(7)),
                                              baseline: store.tagCounts(since: Date().daysAgo(28), until: Date().daysAgo(7))).prefix(6))
        var nq = ArticleQuery(); nq.limit = 5000; nq.sort = .discovered
        nq.since = nil
        d.newToday = store.articles(nq).filter { $0.discoveredAt > Date().daysAgo(1) }.count
        data = d
    }

    // MARK: Header & stats

    var header: some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(Date(), format: .dateTime.weekday(.wide).month(.wide).day().year())
                .font(.caption.weight(.semibold)).textCase(.uppercase).kerning(0.8).foregroundStyle(.secondary)
            Text("Daily Intelligence Briefing").font(.system(size: 26, weight: .semibold, design: .serif))
            Text(briefingLine).font(.callout).foregroundStyle(.secondary)
        }
    }

    var briefingLine: String {
        var parts = ["\(data.newToday) new items in the last 24 hours"]
        if !data.breaking.isEmpty { parts.append("\(data.breaking.count) breaking") }
        if !data.changes.filter({ !$0.isRead }).isEmpty { parts.append("\(data.changes.filter { !$0.isRead }.count) unread page change(s)") }
        if let t = data.trends.first { parts.append("trending: \(t.term)") }
        return parts.joined(separator: " · ")
    }

    var statStrip: some View {
        HStack(spacing: 0) {
            stat("\(data.newToday)", "New today", "tray.and.arrow.down")
            Divider().frame(height: 34)
            stat("\(model.counts.unreadTotal)", "Unread", "circle.inset.filled")
            Divider().frame(height: 34)
            stat("\(model.watchlists.reduce(0) { $0 + $1.unreadCount })", "Watchlist hits", "binoculars")
            Divider().frame(height: 34)
            stat("\(model.counts.unreadChanges)", "Page changes", "doc.badge.clock")
            Divider().frame(height: 34)
            let ops = model.sources.filter { $0.enabled && $0.status == .operational }.count
            stat("\(ops)/\(model.sources.filter(\.enabled).count)", "Sources live", "antenna.radiowaves.left.and.right")
        }
        .padding(.vertical, 10)
        .background(.quaternary.opacity(0.35), in: RoundedRectangle(cornerRadius: 6))
    }

    func stat(_ value: String, _ label: String, _ symbol: String) -> some View {
        HStack(spacing: 10) {
            Image(systemName: symbol).foregroundStyle(.secondary).frame(width: 18)
            VStack(alignment: .leading, spacing: 0) {
                Text(value).font(.system(size: 20, weight: .semibold).monospacedDigit())
                Text(label).font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity)
        .accessibilityElement(children: .combine)
    }

    // MARK: Charts

    var chartsRow: some View {
        HStack(alignment: .top, spacing: 28) {
            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Intelligence volume", detail: "last 14 days, by category")
                Chart(data.volume) { v in
                    BarMark(x: .value("Day", v.day, unit: .day), y: .value("Items", v.count))
                        .foregroundStyle(by: .value("Category", v.category.shortTitle))
                }
                .chartForegroundStyleScale(domain: IntelCategory.allCases.map(\.shortTitle), range: IntelCategory.allCases.map(\.color))
                .chartLegend(position: .bottom, spacing: 6)
                .chartXAxis { AxisMarks(values: .stride(by: .day, count: 2)) { _ in AxisValueLabel(format: .dateTime.month(.abbreviated).day()) } }
                .frame(height: 170)
                .accessibilityLabel("Bar chart of items collected per day for the last 14 days")
            }
            .frame(maxWidth: .infinity)

            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "This week's mix")
                let mix = Dictionary(grouping: data.volume.filter { $0.day > Date().daysAgo(7) }, by: \.category)
                    .map { MixPoint(cat: $0.key, n: $0.value.reduce(0) { $0 + $1.count }) }
                    .filter { $0.n > 0 }.sorted { $0.n > $1.n }
                if mix.isEmpty {
                    Text("No data yet").font(.caption).foregroundStyle(.secondary).frame(height: 170)
                } else {
                    HStack(spacing: 12) {
                        Chart(mix) { m in
                            SectorMark(angle: .value("Items", m.n), innerRadius: .ratio(0.62), angularInset: 1)
                                .foregroundStyle(m.cat.color)
                        }
                        .frame(width: 130, height: 130)
                        VStack(alignment: .leading, spacing: 3) {
                            ForEach(mix.prefix(7)) { m in
                                HStack(spacing: 6) {
                                    Circle().fill(m.cat.color).frame(width: 7, height: 7)
                                    Text(m.cat.shortTitle).font(.caption)
                                    Spacer()
                                    Text("\(m.n)").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                                }
                            }
                        }
                        .frame(width: 120)
                    }
                    .frame(height: 170)
                }
            }
            .frame(width: 300)

            VStack(alignment: .leading, spacing: 6) {
                SectionHeader(title: "Source health")
                LazyVGrid(columns: Array(repeating: GridItem(.fixed(14), spacing: 4), count: 9), spacing: 4) {
                    ForEach(model.sources.filter(\.enabled)) { s in
                        RoundedRectangle(cornerRadius: 2).fill(s.status.color).frame(width: 14, height: 14)
                            .help("\(s.name): \(s.status.title)\(s.lastError.map { " — \($0)" } ?? "")")
                    }
                }
                Button("Manage sources…") { model.selection = .sources }.buttonStyle(.link).font(.caption)
            }
            .frame(width: 170)
        }
    }

    // MARK: Panels

    var topDevelopments: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Top developments", detail: "highest relevance, last 72 hours")
            ForEach(Array(data.top.enumerated()), id: \.element.id) { i, a in
                Button { opened = a; model.setRead(a) } label: {
                    HStack(alignment: .top, spacing: 14) {
                        Text("\(i + 1)").font(.system(size: 22, weight: .light, design: .serif)).foregroundStyle(.tertiary).frame(width: 22)
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 8) {
                                CategoryLabel(category: a.category)
                                Text(a.extra["publisher"] ?? a.sourceName).font(.caption).foregroundStyle(.secondary)
                                DateLine(article: a)
                                Spacer()
                                RelevanceMeter(score: a.relevance)
                            }
                            Text(a.title).font(.system(size: 15, weight: .semibold)).multilineTextAlignment(.leading)
                            Text(a.displaySummary.collapsedWhitespace).font(.callout).foregroundStyle(.secondary).lineLimit(2)
                                .multilineTextAlignment(.leading)
                        }
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
                if i < data.top.count - 1 { Divider().padding(.leading, 36) }
            }
        }
    }

    func panel(_ title: String, _ detail: String, _ items: [Article]) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: title, detail: detail)
            if items.isEmpty {
                Text("Nothing new.").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6)
            }
            ForEach(items) { a in compactRow(a) }
        }
    }

    func compactRow(_ a: Article, prefix: String? = nil) -> some View {
        Button { opened = a; model.setRead(a) } label: {
            VStack(alignment: .leading, spacing: 2) {
                HStack(spacing: 6) {
                    if !a.isRead { Circle().fill(Color.accentColor).frame(width: 5, height: 5) }
                    if let p = prefix { Text(p).font(.caption2.weight(.semibold)).foregroundStyle(Color.accentColor) }
                    Text(a.title).font(.system(size: 13, weight: .medium)).lineLimit(2).multilineTextAlignment(.leading)
                }
                HStack(spacing: 6) {
                    Text(a.extra["publisher"] ?? a.sourceName).lineLimit(1)
                    DateLine(article: a)
                    if a.tags.contains("Names mentioned") { Text("· names individuals").foregroundStyle(.orange) }
                    Spacer()
                    RelevanceMeter(score: a.relevance, showNumber: false)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
            .padding(.vertical, 3)
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
    }

    var upcomingPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Upcoming deadlines & conferences")
            if data.upcoming.isEmpty { Text("No dated events or comment deadlines on file.").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6) }
            ForEach(data.upcoming) { a in
                HStack(alignment: .top, spacing: 10) {
                    VStack(spacing: 0) {
                        Text(a.eventDate!, format: .dateTime.month(.abbreviated)).font(.caption2.weight(.semibold)).textCase(.uppercase).foregroundStyle(.red)
                        Text(a.eventDate!, format: .dateTime.day()).font(.system(size: 17, weight: .semibold))
                    }
                    .frame(width: 34)
                    compactRow(a)
                }
            }
        }
    }

    var watchedPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Updates to watched topics")
            if data.watched.isEmpty { Text("No unread watchlist matches.").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6) }
            ForEach(data.watched) { w in compactRow(w.article, prefix: w.name) }
        }
    }

    var changesPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Recently changed webpages")
            if data.changes.isEmpty { Text("No changes detected yet — first checks create baselines.").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6) }
            ForEach(data.changes) { c in
                Button { model.selection = .pageChanges } label: {
                    VStack(alignment: .leading, spacing: 2) {
                        HStack {
                            if !c.isRead { Circle().fill(Color.accentColor).frame(width: 5, height: 5) }
                            Text(c.pageName).font(.system(size: 13, weight: .medium))
                            Spacer()
                            SignificanceBadge(value: c.significance)
                        }
                        Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                        Text(c.detectedAt.relativeDescription).font(.caption2).foregroundStyle(.tertiary)
                    }
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
        }
    }

    var trendsPanel: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Emerging topics", detail: "this week vs. prior 3 weeks")
            if data.trends.isEmpty { Text("Not enough history yet to detect trends.").font(.caption).foregroundStyle(.tertiary).padding(.vertical, 6) }
            ForEach(data.trends) { t in
                HStack {
                    Text(t.term).font(.system(size: 13, weight: .medium))
                    Spacer()
                    Text("\(t.current) this week").font(.caption).foregroundStyle(.secondary)
                    Text(String(format: "%.1f×", t.lift)).font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(.orange).frame(width: 44, alignment: .trailing)
                }
            }
        }
    }
}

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
