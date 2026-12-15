import SwiftUI
import PulseCore

struct WatchlistsView: View {
    @EnvironmentObject var model: AppModel
    @State var selectedID: Int64?
    @State private var editing: Watchlist?

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Watchlists").font(.headline)
                    Spacer()
                    Button { editing = Watchlist(name: "", keywords: []) } label: { Image(systemName: "plus") }.help("New watchlist")
                }
                .padding(10)
                Divider()
                List(selection: $selectedID) {
                    ForEach(model.watchlists) { w in
                        HStack {
                            Image(systemName: w.notify ? "bell.fill" : "bell.slash").font(.caption).foregroundStyle(w.notify ? Color.accentColor : .secondary)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(w.name).lineLimit(1)
                                Text(summary(w)).font(.caption2).foregroundStyle(.secondary).lineLimit(1)
                            }
                            Spacer()
                            if w.unreadCount > 0 { Text("\(w.unreadCount)").font(.caption.monospacedDigit().weight(.semibold)).foregroundStyle(Color.accentColor) }
                            else { Text("\(w.matchCount)").font(.caption.monospacedDigit()).foregroundStyle(.tertiary) }
                        }
                        .tag(w.id)
                        .contextMenu {
                            Button("Edit…") { editing = w }
                            Button("Delete", role: .destructive) { model.store.deleteWatchlist(w.id); model.reload() }
                        }
                    }
                }
            }
            .frame(minWidth: 240, idealWidth: 270, maxWidth: 360)

            Group {
                if let id = selectedID, let w = model.watchlists.first(where: { $0.id == id }) {
                    VStack(spacing: 0) {
                        HStack {
                            VStack(alignment: .leading, spacing: 2) {
                                Text(w.name).font(.headline)
                                Text(summary(w)).font(.caption).foregroundStyle(.secondary)
                            }
                            Spacer()
                            Button("Edit…") { editing = w }.controlSize(.small)
                        }
                        .padding(10)
                        Divider()
                        ArticleBrowser(title: w.name, baseQuery: { var q = ArticleQuery(); q.watchlistID = w.id; q.sort = .discovered; return q }())
                            .id(w.id)
                    }
                } else {
                    EmptyStateView(symbol: "binoculars", title: "Select a watchlist",
                                   message: "Watchlists match new items by keywords, organizations, sources and categories. Use + inside a keyword to require several words (e.g. indiana+podiatr).")
                }
            }
            .frame(minWidth: 600, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Watchlists")
        .sheet(item: $editing) { w in WatchlistEditor(watchlist: w) }
    }

    func summary(_ w: Watchlist) -> String {
        var parts: [String] = []
        if !w.keywords.isEmpty { parts.append(w.keywords.prefix(4).joined(separator: ", ")) }
        if !w.organizations.isEmpty { parts.append("orgs: " + w.organizations.joined(separator: ", ")) }
        if !w.excluded.isEmpty { parts.append("excl: " + w.excluded.joined(separator: ", ")) }
        return parts.joined(separator: " · ")
    }
}

struct WatchlistEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var watchlist: Watchlist
    @State private var keywords = ""
    @State private var excluded = ""
    @State private var orgs = ""

    var body: some View {
        Form {
            TextField("Name", text: $watchlist.name)
            Section("Matching") {
                TextField("Keywords (comma-separated; use + to require several)", text: $keywords, axis: .vertical).lineLimit(2...4)
                TextField("Excluded keywords", text: $excluded)
                TextField("Organizations (e.g. APMA, ABFAS)", text: $orgs)
            }
            Section("Limit to categories (none = all)") {
                FlowLayout {
                    ForEach(IntelCategory.allCases) { c in
                        Toggle(c.shortTitle, isOn: Binding(
                            get: { watchlist.categories.contains(c.rawValue) },
                            set: { on in
                                if on { watchlist.categories.append(c.rawValue) } else { watchlist.categories.removeAll { $0 == c.rawValue } }
                            }))
                        .toggleStyle(.checkbox)
                    }
                }
            }
            Section("Limit to sources (none = all)") {
                ScrollView {
                    VStack(alignment: .leading) {
                        ForEach(model.sources) { s in
                            Toggle(s.name, isOn: Binding(
                                get: { watchlist.sourceIDs.contains(s.id) },
                                set: { on in
                                    if on { watchlist.sourceIDs.append(s.id) } else { watchlist.sourceIDs.removeAll { $0 == s.id } }
                                }))
                            .toggleStyle(.checkbox)
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                }
                .frame(height: 120)
            }
            Section("Notifications") {
                Toggle("Notify on new matches", isOn: $watchlist.notify)
                HStack {
                    Text("Minimum relevance")
                    Slider(value: $watchlist.minScore, in: 0...90, step: 5)
                    Text("\(Int(watchlist.minScore))").monospacedDigit().frame(width: 28)
                }
            }
        }
        .formStyle(.grouped)
        .frame(width: 560, height: 620)
        .onAppear {
            keywords = watchlist.keywords.joined(separator: ", ")
            excluded = watchlist.excluded.joined(separator: ", ")
            orgs = watchlist.organizations.joined(separator: ", ")
        }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    func split(_ s: String) -> [String] { s.split(separator: ",").map { $0.trimmed }.filter { !$0.isEmpty } }
                    watchlist.keywords = split(keywords)
                    watchlist.excluded = split(excluded)
                    watchlist.organizations = split(orgs)
                    let id = model.store.saveWatchlist(watchlist)
                    var saved = watchlist; saved.id = id
                    let engine = model.engine
                    Task.detached { engine.rematch(watchlist: saved); await MainActor.run { model.reload() } }
                    dismiss()
                }
                .disabled(watchlist.name.trimmed.isEmpty || (keywords.trimmed.isEmpty && orgs.trimmed.isEmpty))
            }
        }
    }
}
