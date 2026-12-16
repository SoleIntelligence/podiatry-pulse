import SwiftUI
import PulseCore

struct SourcesView: View {
    /// The site a source represents, for its favicon: the website field, else the feed URL (skipping aggregators).
    static func host(for s: Source) -> String? {
        for raw in [s.website, s.url] {
            let str = raw.contains("://") ? raw : "https://" + raw
            if let h = URL(string: str)?.host, !h.isEmpty, !h.contains("news.google.") {
                return h.hasPrefix("www.") ? String(h.dropFirst(4)) : h
            }
        }
        return nil
    }

    @EnvironmentObject var model: AppModel
    @State private var selection: Set<String> = []
    @State private var editing: Source?
    @State private var testing: Set<String> = []
    @State private var testMessage: [String: String] = [:]
    @State private var showLog = false
    @State private var sortOrder = [KeyPathComparator(\Source.name)]

    var sorted: [Source] { model.sources.sorted(using: sortOrder) }
    var selected: Source? { selection.count == 1 ? model.sources.first { $0.id == selection.first } : nil }

    var body: some View {
        VStack(spacing: 0) {
            summaryBar
            Divider()
            VSplitView {
                Table(sorted, selection: $selection, sortOrder: $sortOrder) {
                    TableColumn("") { s in StatusDot(status: s.enabled ? s.status : .disabled) }.width(18)
                    TableColumn("Source", value: \.name) { s in
                        HStack(spacing: 8) {
                        FaviconView(host: Self.host(for: s), name: s.name, size: 18)
                        VStack(alignment: .leading, spacing: 1) {
                            Text(s.name)
                            if !s.website.isEmpty { Text(s.website).font(.caption2).foregroundStyle(.secondary) }
                        }
                        }
                    }
                    .width(min: 180, ideal: 240)
                    TableColumn("Method") { s in Text(s.kind.title).font(.caption) }.width(min: 90, ideal: 130)
                    TableColumn("Status") { s in
                        let color = s.enabled ? s.status.color : Color.secondary
                        Text(s.enabled ? s.status.title : "Disabled").font(.caption2.weight(.bold))
                            .padding(.horizontal, 7).padding(.vertical, 2)
                            .background(Capsule().fill(color.opacity(0.15)))
                            .foregroundStyle(color)
                    }
                    .width(min: 86, ideal: 96)
                    TableColumn("Last success") { s in Text(s.lastSuccess.map { $0.relativeDescription } ?? "—").font(.caption) }.width(90)
                    TableColumn("Last attempt") { s in Text(s.lastAttempt.map { $0.relativeDescription } ?? "—").font(.caption) }.width(90)
                    TableColumn("Items", value: \.articleCount) { s in Text("\(s.articleCount)").font(.caption.monospacedDigit()) }.width(50)
                    TableColumn("Every") { s in Text(interval(s.refreshMinutes)).font(.caption) }.width(55)
                    TableColumn("On") { s in
                        Toggle("", isOn: Binding(get: { s.enabled }, set: { model.store.setSourceEnabled(s.id, $0); model.reload() }))
                            .labelsHidden().toggleStyle(.checkbox)
                    }
                    .width(30)
                    TableColumn("Error") { s in
                        Text(s.lastError ?? "").font(.caption).foregroundStyle(.red).lineLimit(1).help(s.lastError ?? "")
                    }
                }
                .contextMenu(forSelectionType: String.self) { ids in
                    Button("Test Now") { for id in ids { if let s = model.sources.first(where: { $0.id == id }) { test(s) } } }
                    Button("Refresh Now") { Task { await model.refresh(force: true, only: Array(ids)) } }
                    if ids.count == 1, let s = model.sources.first(where: { $0.id == ids.first }) {
                        Button("Edit…") { editing = s }
                        if s.website.hasPrefix("http") { Button("Open Website") { openExternal(s.website) } }
                    }
                    Divider()
                    Button("Delete", role: .destructive) { for id in ids { model.store.deleteSource(id) }; model.reload() }
                } primaryAction: { ids in
                    if let id = ids.first, let s = model.sources.first(where: { $0.id == id }) { editing = s }
                }
                .frame(minHeight: 260)

                inspector.frame(minHeight: 160, idealHeight: 220)
            }
        }
        .navigationTitle("Sources")
        .sheet(item: $editing) { s in SourceEditor(source: s) }
        .sheet(isPresented: $showLog) { LogView() }
    }

    var summaryBar: some View {
        let enabled = model.sources.filter(\.enabled)
        return HStack(spacing: 16) {
            ForEach([SourceStatus.operational, .degraded, .failing, .restricted, .untested], id: \.self) { st in
                HStack(spacing: 5) {
                    StatusDot(status: st)
                    Text("\(enabled.filter { $0.status == st }.count) \(st.title.lowercased())").font(.caption)
                }
            }
            Spacer()
            Button("Test All") { for s in enabled { test(s) } }.controlSize(.small)
            Button("Activity Log") { showLog = true }.controlSize(.small)
            Menu("Add Source") {
                ForEach(SourceKind.allCases.filter { $0 != .webpage }) { k in
                    Button(k.title) { editing = Source(id: "user.\(UUID().uuidString.prefix(8))", name: "", website: "", kind: k, url: "", category: .general) }
                }
                Divider()
                Button("Web page (change monitor)…") { model.selection = .pageChanges }
            }
            .fixedSize()
            .controlSize(.small)
        }
        .padding(10)
    }

    @ViewBuilder var inspector: some View {
        if let s = selected {
            ScrollView {
                VStack(alignment: .leading, spacing: 8) {
                    HStack {
                        StatusDot(status: s.status)
                        Text(s.name).font(.headline)
                        Spacer()
                        Button(testing.contains(s.id) ? "Testing…" : "Test Connection") { test(s) }.disabled(testing.contains(s.id))
                        Button("Edit…") { editing = s }
                    }
                    .controlSize(.small)
                    Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 4) {
                        GridRow { Text("Endpoint").foregroundStyle(.secondary); Text(s.url).textSelection(.enabled).lineLimit(2) }
                        if !s.config.isEmpty {
                            GridRow { Text("Configuration").foregroundStyle(.secondary)
                                Text(s.config.sorted { $0.key < $1.key }.map { "\($0.key): \($0.value)" }.joined(separator: "\n")).textSelection(.enabled) }
                        }
                        GridRow { Text("Reliability prior").foregroundStyle(.secondary); Text("\(Int(s.reliability * 100))%") }
                        GridRow { Text("Status").foregroundStyle(.secondary)
                            Text(s.status == .untested ? "Not yet verified — never marked operational until a real fetch succeeds." : s.status.title) }
                        if let e = s.lastError { GridRow { Text("Last error").foregroundStyle(.secondary); Text(e).foregroundStyle(.red).textSelection(.enabled) } }
                        if let m = testMessage[s.id] { GridRow { Text("Test result").foregroundStyle(.secondary); Text(m) } }
                        if !s.notes.isEmpty { GridRow { Text("Notes").foregroundStyle(.secondary); Text(s.notes).fixedSize(horizontal: false, vertical: true) } }
                    }
                    .font(.callout)
                }
                .padding(12)
            }
        } else {
            EmptyStateView(symbol: "antenna.radiowaves.left.and.right", title: "Select a source",
                           message: "Each source runs independently; one failing integration never interrupts the others.")
        }
    }

    func interval(_ m: Int) -> String { m >= 1440 ? "\(m / 1440)d" : m >= 60 ? "\(m / 60)h" : "\(m)m" }

    func test(_ s: Source) {
        testing.insert(s.id)
        Task {
            let (_, msg) = await model.testSource(s)
            testMessage[s.id] = msg
            testing.remove(s.id)
        }
    }
}

struct SourceEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var source: Source
    @State private var configText = ""
    @State private var testResult: String?
    @State private var testing = false

    var body: some View {
        Form {
            Section {
                TextField("Name", text: $source.name)
                Picker("Collection method", selection: $source.kind) {
                    ForEach(SourceKind.allCases.filter { $0 != .webpage }) { Text($0.title).tag($0) }
                }
                TextField(urlLabel, text: $source.url)
                TextField("Website", text: $source.website)
                Picker("Category", selection: $source.category) { ForEach(IntelCategory.allCases) { Text($0.title).tag($0) } }
                Picker("Refresh every", selection: $source.refreshMinutes) {
                    Text("30 minutes").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120); Text("3 hours").tag(180)
                    Text("6 hours").tag(360); Text("12 hours").tag(720); Text("Daily").tag(1440)
                }
                HStack {
                    Text("Reliability prior")
                    Slider(value: $source.reliability, in: 0.1...1, step: 0.05)
                    Text("\(Int(source.reliability * 100))%").monospacedDigit().frame(width: 40)
                }
                Toggle("Enabled", isOn: $source.enabled)
            }
            Section("Options (key = value, one per line)") {
                TextField("", text: $configText, axis: .vertical).lineLimit(3...8).font(.system(.body, design: .monospaced))
                Text(configHelp).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            }
            Section("Notes") { TextField("", text: $source.notes, axis: .vertical).lineLimit(2...4) }
            if let r = testResult { Section("Test") { Text(r).font(.callout) } }
        }
        .formStyle(.grouped)
        .frame(width: 600, height: 640)
        .onAppear { configText = source.config.sorted { $0.key < $1.key }.map { "\($0.key) = \($0.value)" }.joined(separator: "\n") }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem {
                Button(testing ? "Testing…" : "Save & Test") { save(); testing = true
                    Task { let (_, m) = await model.testSource(source); testResult = m; testing = false } }
                .disabled(testing || !valid)
            }
            ToolbarItem(placement: .confirmationAction) { Button("Save") { save(); dismiss() }.disabled(!valid) }
        }
    }

    var valid: Bool { !source.name.trimmed.isEmpty && !source.url.trimmed.isEmpty }

    var urlLabel: String {
        switch source.kind {
        case .pubmed: return "Label (query goes in options as term = …)"
        case .email: return "Label (e.g. imap://imap.gmail.com)"
        default: return "Feed / endpoint URL"
        }
    }

    var configHelp: String {
        switch source.kind {
        case .rss: return "Optional: requireAny = word1, word2 (keep only items containing any) · itemKind = discussion | news"
        case .pubmed: return "term = PubMed query (required) · days = look-back window · max = result cap"
        case .federalRegister: return "term = search terms · agency = agency slug (e.g. centers-for-medicare-medicaid-services)"
        case .congress: return "keywords = comma list matched against bill titles. Add a Congress.gov key in Settings › Integrations."
        case .openFDA: return "endpoint = device/recall | device/510k · search = openFDA search expression"
        case .legiscan: return "query = LegiScan search (e.g. podiatr*) · state = ALL or a 2-letter code. Needs a LegiScan key."
        case .linkList: return "pathContains = /news/, /press/ (keep links whose path contains any) · minTextLength = 24 · allowExternal = 1. robots.txt is always honoured."
        case .email: return "senders = a@x.com, b@y.com · host = imap.gmail.com · trashAfterImport = 1 (move to Trash after import) or 0 · days = 21"
        case .reddit: return "subreddit = podiatry · query = search terms (blank = newest posts) · limit = 50. Add Reddit access in Settings › Integrations."
        case .webpage: return ""
        }
    }

    func save() {
        var cfg: [String: String] = [:]
        for line in configText.components(separatedBy: "\n") {
            let parts = line.split(separator: "=", maxSplits: 1).map { String($0).trimmed }
            if parts.count == 2, !parts[0].isEmpty { cfg[parts[0]] = parts[1] }
        }
        source.config = cfg
        try? model.store.upsertSource(source)
        model.reload()
    }
}

struct LogView: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    var body: some View {
        VStack(spacing: 0) {
            HStack { Text("Activity Log").font(.headline); Spacer(); Button("Done") { dismiss() }.keyboardShortcut(.cancelAction) }.padding(10)
            Divider()
            Table(model.store.recentLogs(limit: 400)) {
                TableColumn("Time") { e in Text(Formatters.dateTime.string(from: e.at)).font(.caption) }.width(130)
                TableColumn("Level") { e in Text(e.level).font(.caption).foregroundStyle(e.level == "error" ? .red : e.level == "warn" ? .orange : .secondary) }.width(45)
                TableColumn("Source") { e in Text(e.source).font(.caption) }.width(140)
                TableColumn("Message") { e in Text(e.message).font(.caption).help(e.message) }
            }
        }
        .frame(width: 900, height: 520)
    }
}
