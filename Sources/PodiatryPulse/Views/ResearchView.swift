import SwiftUI
import PulseCore

struct ResearchView: View {
    @EnvironmentObject var model: AppModel

    enum Mode: Hashable { case search, saved(Int64), collection(Int64), feed }

    @State private var mode: Mode = .search
    @State private var query = ""
    @State private var filters = PubMedClient.Filters()
    @State private var fromYearText = ""
    @State private var toYearText = ""
    @State private var results: [ResearchArticle] = []
    @State private var selectedPMID: String?
    @State private var unreadPMIDs: Set<String> = []
    @State private var searching = false
    @State private var status = ""
    @State private var lookup = ""
    @State private var savedSearches: [SavedSearch] = []
    @State private var collections: [ResearchCollection] = []
    @State private var newCollectionName = ""
    @State private var showNewCollection = false
    @State private var studyFilter: StudyType?

    var client: PubMedClient { PubMedClient(http: model.http, apiKey: Keychain.shared.secret("ncbi.apiKey")) }
    var visible: [ResearchArticle] { studyFilter.map { f in results.filter { $0.studyType == f } } ?? results }

    var body: some View {
        HSplitView {
            libraryColumn.frame(minWidth: 200, idealWidth: 220, maxWidth: 280)
            VStack(spacing: 0) {
                searchBar
                Divider()
                resultsList
            }
            .frame(minWidth: 380, idealWidth: 460, maxWidth: 620)
            Group {
                if let pmid = selectedPMID, let a = results.first(where: { $0.pmid == pmid }) {
                    ResearchDetailView(article: a, collections: collections) { reloadLibrary() }
                } else {
                    EmptyStateView(symbol: "books.vertical", title: "Research Explorer",
                                   message: "Search PubMed, look up a PMID or DOI, filter by journal, design and date, and build collections. Study design labels come from PubMed metadata and abstracts, not full-text appraisal.")
                }
            }
            .frame(minWidth: 420, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Research")
        .onAppear { refreshUnread(); reloadLibrary(); if results.isEmpty { loadFeed() } }
        .onChange(of: model.dataVersion) { refreshUnread(); if mode == .feed { loadFeed() } }
        .onChange(of: selectedPMID) {
            guard let pmid = selectedPMID, unreadPMIDs.contains(pmid) else { return }
            model.store.setResearchRead(pmid: pmid)
            model.refreshUnread(); refreshUnread()
        }
        .sheet(isPresented: $showNewCollection) {
            VStack(alignment: .leading, spacing: 12) {
                Text("New collection").font(.headline)
                TextField("Name", text: $newCollectionName).textFieldStyle(.roundedBorder)
                HStack { Spacer()
                    Button("Cancel") { showNewCollection = false }
                    Button("Create") { model.store.addCollection(newCollectionName); newCollectionName = ""; showNewCollection = false; reloadLibrary() }
                        .keyboardShortcut(.defaultAction).disabled(newCollectionName.trimmed.isEmpty)
                }
            }
            .padding(20).frame(width: 340)
        }
    }

    // MARK: Library

    var libraryColumn: some View {
        List {
            Section("Explore") {
                libRow("New in your feeds", "sparkle", active: mode == .feed, badge: unreadPMIDs.count) { loadFeed() }
                libRow("PubMed search", "magnifyingglass", active: mode == .search) { mode = .search }
            }
            Section("Saved searches") {
                ForEach(savedSearches) { s in
                    libRow(s.name, "bookmark", active: mode == .saved(s.id), badge: s.lastNewCount) { runSaved(s) }
                        .contextMenu {
                            Button("Run Now") { runSaved(s) }
                            Button("Delete", role: .destructive) { model.store.deleteSavedSearch(s.id); reloadLibrary() }
                        }
                }
                if savedSearches.isEmpty { Text("Save a search to be notified of new results.").font(.caption).foregroundStyle(.secondary) }
            }
            Section {
                ForEach(collections) { c in
                    libRow(c.name, "folder", active: mode == .collection(c.id), badge: c.itemCount, badgeMuted: true) {
                        mode = .collection(c.id); results = model.store.collectionItems(c.id); status = "\(results.count) in collection"
                    }
                    .contextMenu { Button("Delete Collection", role: .destructive) { model.store.deleteCollection(c.id); reloadLibrary() } }
                }
            } header: {
                HStack { Text("Collections"); Spacer(); Button { showNewCollection = true } label: { Image(systemName: "plus") }.buttonStyle(.borderless) }
            }
        }
        .listStyle(.sidebar)
    }

    func libRow(_ title: String, _ symbol: String, active: Bool, badge: Int = 0, badgeMuted: Bool = false, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            HStack {
                Label(title, systemImage: symbol).lineLimit(1)
                Spacer()
                if badge > 0 { Text("\(badge)").font(.caption.monospacedDigit()).foregroundStyle(badgeMuted ? Color.secondary : Color.accentColor) }
            }
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .padding(.vertical, 2)
        .background(active ? Color.accentColor.opacity(0.12) : .clear, in: RoundedRectangle(cornerRadius: 4))
    }

    // MARK: Search

    var searchBar: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack {
                TextField("Search PubMed (e.g. lapidus arthrodesis recurrence)", text: $query).textFieldStyle(.roundedBorder).onSubmit(search)
                Button(searching ? "Searching…" : "Search", action: search).disabled(searching || (query.trimmed.isEmpty && filters.journal.isEmpty))
            }
            HStack(spacing: 8) {
                TextField("Journal", text: $filters.journal).textFieldStyle(.roundedBorder).frame(width: 150)
                TextField("From", text: $fromYearText).textFieldStyle(.roundedBorder).frame(width: 56)
                TextField("To", text: $toYearText).textFieldStyle(.roundedBorder).frame(width: 56)
                Menu(filters.studyTypes.isEmpty ? "Any design" : "\(filters.studyTypes.count) design(s)") {
                    ForEach(StudyType.allCases.filter { $0 != .unknown && $0 != .other }) { t in
                        Button { if filters.studyTypes.contains(t) { filters.studyTypes.remove(t) } else { filters.studyTypes.insert(t) } } label: {
                            Label(t.title, systemImage: filters.studyTypes.contains(t) ? "checkmark" : "")
                        }
                    }
                    Divider()
                    Button("Clear") { filters.studyTypes = [] }
                }
                .fixedSize()
                Toggle("Has abstract", isOn: $filters.abstractOnly).toggleStyle(.checkbox)
            }
            .controlSize(.small)
            HStack(spacing: 8) {
                TextField("PMID or DOI lookup", text: $lookup).textFieldStyle(.roundedBorder).frame(width: 220).onSubmit(doLookup)
                Button("Look Up", action: doLookup).disabled(lookup.trimmed.isEmpty)
                Spacer()
                Button("Save Search") {
                    let q = PubMedClient.buildQuery(query, filters: currentFilters)
                    model.store.addSavedSearch(name: query.trimmed.isEmpty ? q.truncated(50) : query.trimmed.truncated(50), query: q, notify: true)
                    reloadLibrary()
                }
                .disabled(query.trimmed.isEmpty)
                Menu("Export") {
                    ForEach(CitationFormat.allCases) { f in
                        Button("\(f.rawValue)…") { exportCitations(visible, f) }
                        Button("Copy as \(f.rawValue)") { FileExport.copy(CitationExporter.export(visible, format: f)) }
                    }
                }
                .fixedSize().disabled(visible.isEmpty)
            }
            .controlSize(.small)
        }
        .padding(10)
    }

    var currentFilters: PubMedClient.Filters {
        var f = filters
        f.fromYear = Int(fromYearText)
        f.toYear = Int(toYearText)
        return f
    }

    var resultsList: some View {
        VStack(spacing: 0) {
            HStack {
                Text(status).font(.caption).foregroundStyle(.secondary)
                Spacer()
                Button("Mark All Read") {
                    var q = ArticleQuery(); q.categories = [.research]
                    model.markAllRead(matching: q); refreshUnread()
                }
                .controlSize(.small).disabled(model.counts.unreadByCategory[.research, default: 0] == 0)
                .help("Clear every unread research story, including older ones")
                Picker("", selection: $studyFilter) {
                    Text("All designs").tag(StudyType?.none)
                    ForEach(StudyType.allCases) { Text($0.title).tag(StudyType?.some($0)) }
                }
                .labelsHidden().frame(width: 140).controlSize(.small)
            }
            .padding(.horizontal, 10).padding(.vertical, 4)
            if visible.isEmpty {
                EmptyStateView(symbol: "text.magnifyingglass", title: searching ? "Searching…" : "No results", message: "Try a broader query or remove filters.")
            } else {
                List(selection: $selectedPMID) {
                    ForEach(visible) { a in
                        HStack(alignment: .top, spacing: 10) {
                        RoundedRectangle(cornerRadius: 2).fill(StudyBadge.color(a.studyType)).frame(width: 4)
                            .help("Evidence tier: \(StudyBadge.tier(a.studyType))")
                        VStack(alignment: .leading, spacing: 3) {
                            HStack(spacing: 6) {
                                if unreadPMIDs.contains(a.pmid) {
                                    Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityLabel("Unread")
                                }
                                StudyBadge(type: a.studyType)
                                Text(a.journal).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                Spacer()
                                Text(a.pubYear.map(String.init) ?? "").font(.caption.monospacedDigit()).foregroundStyle(.secondary)
                            }
                            Text(a.title).font(.system(size: 13, weight: .medium)).lineLimit(3)
                            Text(a.firstAuthorEtAl).font(.caption).foregroundStyle(.secondary)
                        }
                        }
                        .padding(.vertical, 3)
                        .tag(a.pmid)
                    }
                }
            }
        }
    }

    // MARK: Actions

    func reloadLibrary() {
        savedSearches = model.store.savedSearches()
        collections = model.store.collections()
    }

    func loadFeed() {
        mode = .feed
        var q = ArticleQuery()
        q.kinds = [.research]
        q.since = Date().daysAgo(30)
        q.limit = 200
        q.sort = .published
        let recent = model.store.articles(q).compactMap { $0.extra["pmid"] }
        // Older unread items stay listed, so everything the sidebar badge counts can be opened here.
        // The open article also stays put when the feed reloads.
        let older = unreadPMIDs.union([selectedPMID].compactMap { $0 }).subtracting(recent).sorted(by: >)
        results = model.store.research(pmids: recent + older)
        status = "\(results.count) recent or unread article(s) from your PubMed sources"
    }

    func refreshUnread() { unreadPMIDs = model.store.unreadResearchPMIDs() }

    func search() {
        let term = PubMedClient.buildQuery(query, filters: currentFilters)
        guard !term.isEmpty else { return }
        mode = .search
        searching = true
        status = "Searching PubMed…"
        let c = client, store = model.store
        Task {
            do {
                let ids = try await c.search(term: term, maxResults: 100, sortByDate: false)
                let found = try await c.fetch(pmids: ids)
                for a in found { store.upsertResearch(a) }
                results = found
                status = "\(found.count) result(s) · \(term.truncated(80))"
            } catch {
                // Offline fallback: search the local research index.
                results = store.searchLocalResearch(query)
                status = "PubMed unavailable (\(error)). Showing \(results.count) local match(es)."
            }
            searching = false
        }
    }

    func runSaved(_ s: SavedSearch) {
        mode = .saved(s.id)
        searching = true
        status = "Running “\(s.name)”…"
        let c = client, store = model.store, monitor = model.researchMonitor
        Task {
            _ = await monitor.run(s)
            do {
                let ids = try await c.search(term: s.query, maxResults: 100, sortByDate: true)
                results = store.research(pmids: ids)
                if results.count < ids.count {
                    let found = try await c.fetch(pmids: ids)
                    for a in found { store.upsertResearch(a) }
                    results = found
                }
                status = "\(results.count) result(s) · newest first"
            } catch { status = "\(error)" }
            searching = false
            reloadLibrary()
        }
    }

    func doLookup() {
        let id = lookup
        searching = true
        status = "Looking up \(id)…"
        let c = client, store = model.store
        Task {
            do {
                let found = try await c.lookup(identifier: id)
                for a in found { store.upsertResearch(a) }
                results = found
                selectedPMID = found.first?.pmid
                status = found.isEmpty ? "No PubMed record found for \(id)" : "Found \(found.count) record(s)"
            } catch { status = "\(error)" }
            searching = false
        }
    }

    func exportCitations(_ items: [ResearchArticle], _ f: CitationFormat) {
        _ = FileExport.save(data: Data(CitationExporter.export(items, format: f).utf8), suggestedName: "citations.\(f.fileExtension)", allowedExtension: f.fileExtension)
    }
}

struct StudyBadge: View {
    let type: StudyType
    /// One color per evidence tier, so a list reads at a glance: strong, moderate, limited, unrated.
    static func color(_ t: StudyType) -> Color {
        t.evidenceRank >= 7 ? Palette.color(.employment) : t.evidenceRank >= 4 ? Palette.color(.organization)
            : t.evidenceRank >= 1 ? Palette.color(.conference) : Palette.color(.general)
    }
    static func tier(_ t: StudyType) -> String {
        t.evidenceRank >= 7 ? "strong (synthesis, guideline or randomized)" : t.evidenceRank >= 4 ? "moderate (observational)"
            : t.evidenceRank >= 1 ? "limited (cross-sectional, case-based, narrative or opinion)" : "not classified"
    }
    var body: some View {
        let color = Self.color(type)
        Text(type.title).font(.caption2.weight(.bold)).foregroundStyle(color)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(Capsule().fill(color.opacity(0.13)))
            .help("Design inferred from PubMed publication types and abstract wording")
    }
}

struct ResearchDetailView: View {
    @EnvironmentObject var model: AppModel
    let article: ResearchArticle
    let collections: [ResearchCollection]
    var onChange: () -> Void

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 14) {
                HStack { StudyBadge(type: article.studyType); Text(article.journal).font(.caption).foregroundStyle(.secondary); Spacer() }
                Text(article.title).font(.system(size: 20, weight: .semibold, design: .serif)).fixedSize(horizontal: false, vertical: true)
                Text(article.authors.prefix(12).joined(separator: ", ") + (article.authors.count > 12 ? ", et al." : ""))
                    .font(.callout).foregroundStyle(.secondary)
                HStack(spacing: 14) {
                    Text(article.pubDate.isEmpty ? "Date n/a" : article.pubDate)
                    Text("PMID \(article.pmid)").textSelection(.enabled)
                    if let d = article.doi { Text("DOI \(d)").textSelection(.enabled) }
                }
                .font(.caption).foregroundStyle(.secondary)
                HStack(spacing: 8) {
                    Button("PubMed") { openExternal(article.pubmedURL) }
                    if let u = article.doiURL { Button("Full text (DOI)") { openExternal(u) } }
                    Menu("Add to Collection") {
                        ForEach(collections) { c in Button(c.name) { model.store.addToCollection(c.id, pmid: article.pmid); onChange() } }
                        if collections.isEmpty { Text("Create a collection first") }
                    }
                    .fixedSize()
                    Menu("Cite") {
                        ForEach(CitationFormat.allCases) { f in Button("Copy \(f.rawValue)") { FileExport.copy(CitationExporter.cite(article, format: f)) } }
                    }
                    .fixedSize()
                    Spacer()
                }
                .controlSize(.small)
                Label("Abstract-level information only. This is not a full-text critical appraisal; verify methods and results in the full article.",
                      systemImage: "info.circle")
                    .font(.caption).foregroundStyle(.secondary)
                SectionHeader(title: "Abstract")
                Text(article.abstract.isEmpty ? "No abstract available in PubMed." : article.abstract)
                    .font(.system(size: 14)).lineSpacing(3).textSelection(.enabled).fixedSize(horizontal: false, vertical: true)
                if !article.publicationTypes.isEmpty {
                    SectionHeader(title: "Publication types")
                    FlowLayout { ForEach(article.publicationTypes, id: \.self) { TagText(text: $0) } }
                }
                if !article.mesh.isEmpty {
                    SectionHeader(title: "MeSH terms")
                    FlowLayout { ForEach(article.mesh, id: \.self) { TagText(text: $0) } }
                }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
        }
    }
}
