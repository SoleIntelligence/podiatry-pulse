import SwiftUI
import PulseCore

struct RootView: View {
    @EnvironmentObject var model: AppModel
    // Snapshots hide the sidebar: offscreen capture cannot draw its glass material.
    @State private var columns: NavigationSplitViewVisibility = Snapshot.requested ? .detailOnly : .automatic

    var body: some View {
        NavigationSplitView(columnVisibility: $columns) {
            SidebarView()
                .navigationSplitViewColumnWidth(min: 200, ideal: 230, max: 300)
        } detail: {
            detail
                .toolbar { toolbarContent }
        }
        .alert("Podiatry Pulse", isPresented: Binding(get: { model.errorMessage != nil }, set: { if !$0 { model.errorMessage = nil } })) {
            Button("OK") { model.errorMessage = nil }
        } message: {
            Text(model.errorMessage ?? "")
        }
        .sheet(isPresented: Binding(get: { !model.settings.hasCompletedFirstRun }, set: { _ in })) {
            WelcomeSheet()
        }
    }

    @ViewBuilder var detail: some View {
        switch model.selection ?? .today {
        case .today: TodayView()
        case .all: ArticleBrowser(title: "All Intelligence", baseQuery: ArticleQuery())
        case .category(let c):
            if c == .organization { OrganizationsView() }
            else { ArticleBrowser(title: c.title, baseQuery: { var q = ArticleQuery(); q.categories = [c]; return q }()).id(c) }  // fresh list per section
        case .research: ResearchView()
        case .pageChanges: PageChangesView()
        case .watchlists: WatchlistsView(selectedID: nil)
        case .watchlist(let id): WatchlistsView(selectedID: id).id(id)
        case .saved: ArticleBrowser(title: "Saved Articles", baseQuery: { var q = ArticleQuery(); q.savedOnly = true; q.sort = .discovered; return q }())
        case .digest: DigestView()
        case .sources: SourcesView()
        case .settings: SettingsView()
        case .search: GlobalSearchView()
        }
    }

    @ToolbarContentBuilder var toolbarContent: some ToolbarContent {
        ToolbarItem(placement: .status) {
            HStack(spacing: 6) {
                if model.isRefreshing { ProgressView().controlSize(.small) }
                Text(model.isRefreshing ? model.progress : (model.lastRefresh.map { "Updated \($0.relativeDescription)" } ?? "Not yet refreshed"))
                    .font(.caption).foregroundStyle(.secondary)
                    .lineLimit(1)
            }
        }
        ToolbarItem(placement: .primaryAction) {
            Button { Task { await model.refresh(force: true) } } label: { Label("Refresh", systemImage: "arrow.clockwise") }
                .disabled(model.isRefreshing)
                .help("Refresh all sources (⌘R)")
        }
    }
}

struct SidebarView: View {
    @EnvironmentObject var model: AppModel

    var body: some View {
        List(selection: $model.selection) {
            Section {
                row(.today, "Today", "sun.horizon", badge: nil)
                row(.all, "All Intelligence", "tray.full", badge: model.counts.unreadTotal)
                row(.search, "Search", "magnifyingglass", badge: nil)
            }
            Section("Intelligence") {
                ForEach([IntelCategory.politics, .legislation, .discussion, .organization, .conference, .employment, .industry], id: \.self) { c in
                    row(.category(c), c.title, c.symbol, badge: model.counts.unreadByCategory[c], tint: c.color)
                }
                row(.research, "Research", "books.vertical", badge: model.counts.unreadByCategory[.research], tint: IntelCategory.research.color)
                row(.pageChanges, "Page Changes", "doc.badge.clock", badge: model.counts.unreadChanges)
            }
            Section("Library") {
                row(.watchlists, "Watchlists", "binoculars", badge: model.watchlists.reduce(0) { $0 + $1.unreadCount })
                ForEach(model.watchlists.filter { $0.unreadCount > 0 }.prefix(6)) { w in
                    row(.watchlist(w.id), w.name, "smallcircle.filled.circle", badge: w.unreadCount, indent: true)
                }
                row(.saved, "Saved Articles", "bookmark", badge: model.counts.saved > 0 ? model.counts.saved : nil, badgeIsCount: false)
                row(.digest, "Weekly Digest", "doc.richtext", badge: nil)
            }
            Section("Manage") {
                row(.sources, "Sources", "antenna.radiowaves.left.and.right", badge: model.sources.filter { $0.enabled && ($0.status == .failing || $0.status == .restricted) }.count, warn: true)
                row(.settings, "Settings", "gearshape", badge: nil)
            }
        }
        .listStyle(.sidebar)
        .safeAreaInset(edge: .bottom) { footer }
    }

    func row(_ item: SidebarItem, _ title: String, _ symbol: String, badge: Int?, tint: Color? = nil,
             indent: Bool = false, warn: Bool = false, badgeIsCount: Bool = true) -> some View {
        Label {
            Text(title).lineLimit(1)
        } icon: {
            Image(systemName: symbol).foregroundStyle(tint ?? .secondary)
        }
        .padding(.leading, indent ? 12 : 0)
        .font(indent ? .callout : .body)
        .badge(badge.flatMap { $0 > 0 ? Text("\($0)").foregroundColor(warn ? .red : nil) : nil })
        .tag(item)
    }

    var footer: some View {
        VStack(alignment: .leading, spacing: 4) {
            Divider()
            HStack(spacing: 6) {
                let ops = model.sources.filter { $0.enabled && $0.status == .operational }.count
                let enabled = model.sources.filter(\.enabled).count
                Circle().fill(ops == enabled && enabled > 0 ? Color.green : Color.orange).frame(width: 6, height: 6)
                Text("\(ops)/\(enabled) sources operational").font(.caption2).foregroundStyle(.secondary)
            }
            if model.settings.ai.enabled {
                Text(String(format: "AI this month: $%.2f of $%.0f", model.usage.monthCost, model.settings.ai.monthlyLimitUSD))
                    .font(.caption2).foregroundStyle(.secondary)
            }
        }
        .padding(.horizontal, 12).padding(.bottom, 8)
    }
}

struct WelcomeSheet: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text("Welcome to Podiatry Pulse").font(.system(size: 22, weight: .semibold, design: .serif))
            Text("Your daily intelligence briefing for podiatric medicine and surgery.").foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 8) {
                bullet("antenna.radiowaves.left.and.right", "\(model.sources.count) sources are preconfigured. Each one is tested on first refresh and only marked operational once it actually works.")
                bullet("binoculars", "\(model.watchlists.count) watchlists are ready to edit, from scope of practice to Indiana employment.")
                bullet("doc.badge.clock", "Organization and board webpages are snapshotted so you can see exactly what changed.")
                bullet("sparkles", "AI summaries are optional. Add an Anthropic or OpenAI-compatible key in Settings › AI and set a monthly spending limit.")
                bullet("envelope", "Newsletter emails (PM News) can be imported from Gmail with an app password in Settings › Integrations.")
            }
            HStack {
                Spacer()
                Button("Get Started") {
                    model.settings.hasCompletedFirstRun = true
                    Task { await model.refresh(force: true) }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .padding(28)
        .frame(width: 560)
    }
    func bullet(_ symbol: String, _ text: String) -> some View {
        HStack(alignment: .top, spacing: 10) {
            Image(systemName: symbol).frame(width: 20).foregroundStyle(Color.accentColor)
            Text(text).fixedSize(horizontal: false, vertical: true)
        }
    }
}
