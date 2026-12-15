import SwiftUI
import PulseCore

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
        return q
    }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                header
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
                    }
                    .listStyle(.inset)
                    .onKeyPress("s") { if let a = selected { model.toggleSaved(a); load() }; return .handled }
                    .onKeyPress("u") { if let a = selected { model.setRead(a, !a.isRead); load() }; return .handled }
                    .onKeyPress("o") { if let a = selected { openExternal(a.url) }; return .handled }
                }
            }
            .frame(minWidth: 380, idealWidth: 460, maxWidth: 640)

            Group {
                if let a = selected {
                    ArticleDetailView(article: a, onChange: load)
                } else {
                    EmptyStateView(symbol: "doc.text", title: "Select an item", message: "Use ↑ ↓ to move, S to save, U to toggle read, O to open the original.")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle(title)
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
            }
        }
    }

    var selected: Article? { articles.first { $0.id == selectedID } }

    func load() { articles = model.store.articles(query) }

    var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                Text(title).font(.system(size: 17, weight: .semibold))
                Text("\(articles.count)").font(.callout.monospacedDigit()).foregroundStyle(.secondary)
                Spacer()
                Button("Mark All Read") { model.markAllRead(articles); load() }
                    .controlSize(.small).disabled(articles.allSatisfy(\.isRead))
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
        .padding(12)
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

struct ArticleRow: View {
    let article: Article
    var body: some View {
        HStack(alignment: .top, spacing: 8) {
            Circle()
                .fill(article.isRead ? Color.clear : Color.accentColor)
                .frame(width: 7, height: 7)
                .padding(.top, 6)
                .accessibilityLabel(article.isRead ? "Read" : "Unread")
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    CategoryLabel(category: article.category)
                    if article.isBreaking { Text("NEW").font(.caption2.weight(.bold)).foregroundStyle(.red) }
                    if article.tags.contains("Names mentioned") {
                        Image(systemName: "person.crop.circle.badge.exclamationmark").font(.caption).foregroundStyle(.orange).help("Names individuals")
                    }
                    if article.ai != nil { Image(systemName: "sparkles").font(.caption2).foregroundStyle(.purple).help("AI analysed") }
                    Spacer()
                    RelevanceMeter(score: article.relevance)
                }
                Text(article.title)
                    .font(.system(size: 13, weight: article.isRead ? .regular : .semibold))
                    .lineLimit(2)
                    .foregroundStyle(article.isRead ? .secondary : .primary)
                Text(article.displaySummary.collapsedWhitespace)
                    .font(.caption).foregroundStyle(.secondary).lineLimit(2)
                HStack(spacing: 6) {
                    Text(article.extra["publisher"] ?? article.sourceName).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                    DateLine(article: article)
                    if article.duplicateCount > 0 {
                        Text("+\(article.duplicateCount) more").font(.caption2).foregroundStyle(.tertiary).help("Also covered by other sources")
                    }
                    Spacer()
                    if article.isSaved { Image(systemName: "bookmark.fill").font(.caption).foregroundStyle(Color.accentColor) }
                }
            }
        }
        .padding(.vertical, 4)
        .accessibilityElement(children: .combine)
    }
}
