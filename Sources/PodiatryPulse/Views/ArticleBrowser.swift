import SwiftUI
import PulseCore

enum FeedLayout: String { case grid, compact }

enum DateWindow: String, CaseIterable, Identifiable {
    case day = "24 hours", week = "7 days", month = "30 days", quarter = "90 days", all = "All time"
    var id: String { rawValue }
    var since: Date? {
        switch self {
        case .day: return Date().daysAgo(1)
        case .week: return Date().daysAgo(7)
        case .month: return Date().daysAgo(30)
        case .quarter: return Date().daysAgo(90)
        case .all: return nil
        }
    }
}

/// List + reader split used by every article section.
struct ArticleBrowser: View {
    @EnvironmentObject var model: AppModel
    let title: String
    let baseQuery: ArticleQuery
    var showCategoryFilter = false

    @State private var articles: [Article] = []
    @State private var total = 0            // stories matching the filters, including any not loaded yet
    @State private var unread = 0           // unread among those
    @State private var olderUnread = 0      // unread stories hidden only by the date range
    @State private var limit = 300
    @State private var selectedID: Int64?
    @State private var filterText = ""
    @State private var sort: ArticleQuery.Sort = .relevance
    @State private var unreadOnly = false
    @State private var window: DateWindow = .month
    @State private var sourceFilter: String?
    @State private var tagFilter: String?

    var query: ArticleQuery {
        var q = baseQuery
        q.search = filterText
        if !baseQuery.savedOnly { q.sort = sort }
        q.unreadOnly = unreadOnly
        q.since = baseQuery.savedOnly ? nil : window.since
        if let s = sourceFilter { q.sourceIDs = [s] }
        if let t = tagFilter { q.tag = t }
        q.limit = limit
        return q
    }

    @AppStorage("feedLayout") private var layout: FeedLayout = .grid
    @State private var reading: Article?

    var body: some View {
        Group {
            switch layout {
            case .grid: magazine
            case .compact: compactSplit
            }
        }
        .navigationTitle(title)
        .toolbar {
            ToolbarItem(placement: .navigation) {
                Picker("Layout", selection: $layout) {
                    Label("Grid", systemImage: "square.grid.2x2").tag(FeedLayout.grid)
                    Label("Compact", systemImage: "list.bullet.below.rectangle").tag(FeedLayout.compact)
                }
                .pickerStyle(.segmented)
                .help("Switch between the magazine grid and a compact list")
            }
        }
        .onAppear(perform: load)
        .onChange(of: model.dataVersion) { load() }
        .onChange(of: filterText) { load() }
        .onChange(of: sort) { load() }
        .onChange(of: unreadOnly) { load() }
        .onChange(of: window) { load() }
        .onChange(of: sourceFilter) { load() }
        .onChange(of: tagFilter) { load() }
        .onChange(of: selectedID) {
            if let a = selected, !a.isRead {
                model.setRead(a)
                if let i = articles.firstIndex(where: { $0.id == a.id }) { articles[i].isRead = true }
                refreshUnread()
            }
        }
    }

    // MARK: Magazine grid

    var magazine: some View {
        ZStack {
            ScrollView {
                VStack(alignment: .leading, spacing: 22) {
                    header
                    if articles.isEmpty {
                        EmptyStateView(symbol: "newspaper", title: "Nothing here yet",
                                       message: filterText.isEmpty ? "Refresh sources or widen the date range." : "No matches for “\(filterText)”.")
                            .frame(height: 320)
                    } else {
                        if let lead = articles.first {
                            Button { open(lead) } label: { LeadStoryCard(article: lead, height: 400) }
                                .buttonStyle(.plain)
                                .contextMenu { rowMenu(lead) }
                        }
                        LazyVGrid(columns: [GridItem(.adaptive(minimum: 290, maximum: 420), spacing: 20, alignment: .top)],
                                  alignment: .leading, spacing: 20) {
                            ForEach(articles.dropFirst()) { a in
                                Button { open(a) } label: { StoryCard(article: a) }
                                    .buttonStyle(.plain)
                                    .contextMenu { rowMenu(a) }
                            }
                        }
                        showMore.frame(maxWidth: .infinity)
                    }
                }
                .padding(.horizontal, 28).padding(.vertical, 22)
                .frame(maxWidth: 1480)
                .frame(maxWidth: .infinity)
            }
            .background(Palette.paper)

            if let a = reading {
                Color.black.opacity(0.28).ignoresSafeArea()
                    .onTapGesture { close() }
                    .transition(.opacity)
                ReaderPanel(article: a, onChange: { load(); reading = articles.first { $0.id == a.id } ?? a }, onClose: close)
                    .frame(maxWidth: 900)
                    .padding(.vertical, 18)
                    .transition(.scale(scale: 0.94).combined(with: .opacity))
                    .zIndex(1)
            }
        }
    }

    func open(_ a: Article) {
        model.setRead(a)
        if let i = articles.firstIndex(where: { $0.id == a.id }) { articles[i].isRead = true }
        refreshUnread()
        var opened = a; opened.isRead = true
        withAnimation(.spring(response: 0.34, dampingFraction: 0.86)) { reading = opened }
    }

    func close() {
        withAnimation(.easeOut(duration: 0.2)) { reading = nil }
    }

    // MARK: Compact list + reader

    var compactSplit: some View {
        HSplitView {
            VStack(spacing: 0) {
                header.padding(.horizontal, 12).padding(.top, 10).padding(.bottom, 6)
                Divider()
                if articles.isEmpty {
                    EmptyStateView(symbol: "tray", title: "Nothing here yet",
                                   message: filterText.isEmpty ? "Refresh sources or widen the date range." : "No matches for “\(filterText)”.")
                } else {
                    List(selection: $selectedID) {
                        ForEach(articles) { a in
                            ArticleRow(article: a).tag(a.id)
                                .contextMenu { rowMenu(a) }
                        }
                        showMore
                    }
                    .listStyle(.inset)
                    .onKeyPress("s") { if let a = selected { model.toggleSaved(a); load() }; return .handled }
                    .onKeyPress("u") { if let a = selected { model.setRead(a, !a.isRead); load() }; return .handled }
                    .onKeyPress("o") { if let a = selected { openExternal(a.url) }; return .handled }
                }
            }
            .frame(minWidth: 400, idealWidth: 480, maxWidth: 660)

            Group {
                if let a = selected {
                    ArticleDetailView(article: a, onChange: load)
                } else {
                    EmptyStateView(symbol: "doc.text.image", title: "Select a story", message: "Use ↑ ↓ to move, S to save, U to toggle read, O to open the original.")
                }
            }
            .frame(minWidth: 440, maxWidth: .infinity, maxHeight: .infinity)
        }
    }

    var selected: Article? { articles.first { $0.id == selectedID } }

    func load() {
        let q = query
        articles = model.store.articles(q)
        total = articles.count < q.limit ? articles.count : model.store.articleCount(q)
        refreshUnread()
    }

    func refreshUnread() {
        var q = query
        q.unreadOnly = true
        unread = model.store.articleCount(q)
        q.since = nil
        olderUnread = model.store.articleCount(q) - unread
    }

    @ViewBuilder var showMore: some View {
        if articles.count < total {
            Button("Show More (\((total - articles.count).formatted()) left)") { limit += 300; load() }
        }
    }

    func markAllRead(includingOlder: Bool) {
        var q = query
        if includingOlder { q.since = nil }
        model.markAllRead(matching: q)
        load()
    }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: layout == .grid ? 28 : 17, weight: .bold, design: layout == .grid ? .serif : .default))
                Text("\(total.formatted()) stories · \(unread.formatted()) unread").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Mark All Read") { markAllRead(includingOlder: false) }
                    .controlSize(.small).disabled(unread == 0)
            }
            if olderUnread > 0 {
                HStack(spacing: 6) {
                    Text("\(olderUnread.formatted()) more unread from before the last \(window.rawValue)").foregroundStyle(.secondary)
                    Button("Show") { window = .all }
                    Button("Mark Everything Read") { markAllRead(includingOlder: true) }
                }
                .font(.caption).controlSize(.small)
            }
            HStack(spacing: 8) {
                TextField("Filter", text: $filterText).textFieldStyle(.roundedBorder).frame(minWidth: 120)
                if !baseQuery.savedOnly {
                    Picker("", selection: $window) { ForEach(DateWindow.allCases) { Text($0.rawValue).tag($0) } }
                        .labelsHidden().frame(width: 100)
                    Picker("", selection: $sort) {
                        Text("Relevance").tag(ArticleQuery.Sort.relevance)
                        Text("Published").tag(ArticleQuery.Sort.published)
                        Text("Discovered").tag(ArticleQuery.Sort.discovered)
                    }
                    .labelsHidden().frame(width: 105)
                }
                Menu {
                    Button("All sources") { sourceFilter = nil }
                    Divider()
                    ForEach(model.sources) { s in Button(s.name) { sourceFilter = s.id } }
                } label: { Image(systemName: sourceFilter == nil ? "line.3.horizontal.decrease.circle" : "line.3.horizontal.decrease.circle.fill") }
                .menuStyle(.borderlessButton).frame(width: 28).help("Filter by source")
                Menu {
                    Button("All topics") { tagFilter = nil }
                    Divider()
                    ForEach(Taxonomy.topics.map(\.tag) + ["Names mentioned", "Newsletter", "Page change"], id: \.self) { t in Button(t) { tagFilter = t } }
                } label: { Image(systemName: tagFilter == nil ? "tag" : "tag.fill") }
                .menuStyle(.borderlessButton).frame(width: 28).help("Filter by topic")
                Toggle("Unread", isOn: $unreadOnly).toggleStyle(.checkbox).controlSize(.small)
            }
            if sourceFilter != nil || tagFilter != nil {
                HStack(spacing: 6) {
                    if let s = sourceFilter, let src = model.sources.first(where: { $0.id == s }) {
                        Button { sourceFilter = nil } label: { Label(src.name, systemImage: "xmark.circle.fill") }.buttonStyle(.borderless).font(.caption)
                    }
                    if let t = tagFilter {
                        Button { tagFilter = nil } label: { Label(t, systemImage: "xmark.circle.fill") }.buttonStyle(.borderless).font(.caption)
                    }
                }
            }
        }
    }

    @ViewBuilder func rowMenu(_ a: Article) -> some View {
        Button(a.isSaved ? "Remove from Saved" : "Save") { model.toggleSaved(a); load() }
        Button(a.isRead ? "Mark Unread" : "Mark Read") { model.setRead(a, !a.isRead); load() }
        Button("Open Original") { openExternal(a.url) }
        Button("Copy Link") { FileExport.copy(a.url) }
        if model.aiClient.isAvailable {
            Button("Analyze with AI") { Task { await model.analyze(a); load() } }
        }
    }
}
