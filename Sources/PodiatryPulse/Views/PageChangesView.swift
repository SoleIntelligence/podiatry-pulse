import SwiftUI
import PulseCore

/// Organizations = org news plus the monitored organization webpages.
struct OrganizationsView: View {
    @State private var tab = 0
    var body: some View {
        VStack(spacing: 0) {
            Picker("", selection: $tab) {
                Text("News & announcements").tag(0)
                Text("Monitored webpages").tag(1)
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 360).padding(8)
            Divider()
            if tab == 0 {
                ArticleBrowser(title: "Organizations", baseQuery: { var q = ArticleQuery(); q.categories = [.organization]; return q }())
            } else {
                PageChangesView()
            }
        }
        .navigationTitle("Organizations")
    }
}

struct PageChangesView: View {
    @EnvironmentObject var model: AppModel
    @State private var pages: [MonitoredPage] = []
    @State private var changes: [PageChange] = []
    @State private var selectedPage: Int64?
    @State private var selectedChange: Int64?
    @State private var search = ""
    @State private var editing: MonitoredPage?
    @State private var checking = false

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Monitored pages").font(.headline)
                    Spacer()
                    Button { editing = MonitoredPage(name: "", url: "https://", organization: "") } label: { Image(systemName: "plus") }
                        .help("Monitor a new webpage")
                    Button {
                        checking = true
                        Task {
                            _ = await model.pageMonitor.checkDue(force: true)
                            checking = false; model.reload(); load()
                        }
                    } label: { if checking { ProgressView().controlSize(.small) } else { Image(systemName: "arrow.clockwise") } }
                    .help("Check all pages now").disabled(checking)
                }
                .padding(10)
                Divider()
                List(selection: $selectedPage) {
                    Text("All changes").tag(Int64(-1))
                    ForEach(pages) { p in
                        HStack(spacing: 8) {
                            StatusDot(status: p.status)
                            VStack(alignment: .leading, spacing: 1) {
                                Text(p.name).lineLimit(1)
                                Text(p.lastChecked.map { "checked \($0.relativeDescription)" } ?? "not checked yet")
                                    .font(.caption2).foregroundStyle(.secondary)
                            }
                            Spacer()
                            if p.changeCount > 0 { Text("\(p.changeCount)").font(.caption.monospacedDigit()).foregroundStyle(.secondary) }
                        }
                        .tag(p.id)
                        .contextMenu {
                            Button("Check Now") { Task { _ = await model.pageMonitor.check(p); model.reload(); load() } }
                            Button("Edit…") { editing = p }
                            Button("Open Page") { openExternal(p.url) }
                            Divider()
                            Button("Stop Monitoring", role: .destructive) { model.store.deleteMonitoredPage(p.id); load() }
                        }
                        .help(p.lastError ?? p.url)
                    }
                }
            }
            .frame(minWidth: 230, idealWidth: 260, maxWidth: 340)

            VStack(spacing: 0) {
                HStack {
                    TextField("Search change history", text: $search).textFieldStyle(.roundedBorder)
                }
                .padding(10)
                Divider()
                if changes.isEmpty {
                    EmptyStateView(symbol: "doc.badge.clock", title: "No changes recorded",
                                   message: "The first check of each page stores a baseline snapshot. Changes appear here after later checks.")
                } else {
                    List(selection: $selectedChange) {
                        ForEach(changes) { c in
                            VStack(alignment: .leading, spacing: 2) {
                                HStack {
                                    if !c.isRead { Circle().fill(Color.accentColor).frame(width: 6, height: 6) }
                                    Text(c.pageName).font(.system(size: 13, weight: .semibold)).lineLimit(1)
                                    Spacer()
                                    SignificanceBadge(value: c.significance)
                                }
                                Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(2)
                                HStack {
                                    Text("+\(c.added)").foregroundStyle(.green)
                                    Text("−\(c.removed)").foregroundStyle(.red)
                                    Text(Formatters.dateTime.string(from: c.detectedAt)).foregroundStyle(.tertiary)
                                    if c.aiExplanation != nil { Image(systemName: "sparkles").foregroundStyle(.purple) }
                                }
                                .font(.caption2.monospacedDigit())
                            }
                            .tag(c.id)
                        }
                    }
                }
            }
            .frame(minWidth: 300, idealWidth: 340, maxWidth: 460)

            Group {
                if let c = changes.first(where: { $0.id == selectedChange }) {
                    ChangeDiffView(change: c)
                } else {
                    EmptyStateView(symbol: "rectangle.split.2x1", title: "Select a change", message: "See a side-by-side comparison with additions and removals highlighted.")
                }
            }
            .frame(minWidth: 480, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Page Changes")
        .onAppear(perform: load)
        .onChange(of: selectedPage) { loadChanges() }
        .onChange(of: search) { loadChanges() }
        .onChange(of: model.dataVersion) { load() }
        .onChange(of: selectedChange) {
            if let id = selectedChange { model.store.setChangeRead(id); model.counts = model.store.counts() }
        }
        .sheet(item: $editing) { p in PageEditor(page: p) { load() } }
    }

    func load() {
        pages = model.store.monitoredPages()
        loadChanges()
    }

    func loadChanges() {
        let pid = (selectedPage ?? -1) == -1 ? nil : selectedPage
        changes = model.store.pageChanges(pageID: pid, search: search)
    }
}

struct ChangeDiffView: View {
    @EnvironmentObject var model: AppModel
    let change: PageChange
    @State private var rows: [TextDiff.Row] = []
    @State private var showAll = false
    @State private var explaining = false
    @State private var explanation: String?

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 6) {
                HStack {
                    Text(change.pageName).font(.system(size: 18, weight: .semibold))
                    Spacer()
                    Button("Open Page") { openExternal(change.pageURL) }.controlSize(.small)
                }
                Text(change.pageURL).font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                HStack(spacing: 12) {
                    Text("Detected \(Formatters.dateTime.string(from: change.detectedAt))")
                    Text("+\(change.added) added").foregroundStyle(.green)
                    Text("−\(change.removed) removed").foregroundStyle(.red)
                    SignificanceBadge(value: change.significance)
                    Spacer()
                    Toggle("Show unchanged lines", isOn: $showAll).toggleStyle(.checkbox).controlSize(.small)
                }
                .font(.caption)
                if let text = explanation ?? change.aiExplanation {
                    VStack(alignment: .leading, spacing: 4) {
                        Label("AI explanation (interpretation of the diff below)", systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(.purple)
                        Text(text).font(.callout).textSelection(.enabled)
                    }
                    .padding(10)
                    .background(Color.purple.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
                } else if model.aiClient.isAvailable {
                    Button(explaining ? "Explaining…" : "Explain with AI") { explain() }.disabled(explaining).controlSize(.small)
                }
            }
            .padding(16)
            Divider()
            HStack(spacing: 0) {
                Text("Before").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
                Text("After").frame(maxWidth: .infinity, alignment: .leading).padding(.leading, 12)
            }
            .font(.caption.weight(.semibold)).foregroundStyle(.secondary).padding(.vertical, 4)
            Divider()
            ScrollView {
                LazyVStack(spacing: 0) {
                    ForEach(rows) { r in DiffRowView(row: r) }
                }
            }
        }
        .task(id: "\(change.id)-\(showAll)") { compute() }
    }

    func compute() {
        guard let old = model.store.snapshot(id: change.oldSnapshotID), let new = model.store.snapshot(id: change.newSnapshotID) else { rows = []; return }
        rows = TextDiff.sideBySide(TextDiff.lineDiff(old.text, new.text), context: showAll ? -1 : 2)
    }

    func explain() {
        guard let old = model.store.snapshot(id: change.oldSnapshotID), let new = model.store.snapshot(id: change.newSnapshotID) else { return }
        explaining = true
        let a = ChangeDetector.assess(old: old.text.components(separatedBy: "\n"), new: new.text.components(separatedBy: "\n"))
        let analyzer = AIAnalyzer(client: model.aiClient)
        let name = change.pageName, url = change.pageURL, id = change.id
        Task {
            do {
                let text = try await analyzer.explainChange(pageName: name, url: url, added: a.added, removed: a.removed)
                model.store.setChangeExplanation(id, text)
                explanation = text
            } catch { model.errorMessage = "\(error)" }
            explaining = false
        }
    }
}

struct DiffRowView: View {
    let row: TextDiff.Row
    var body: some View {
        HStack(alignment: .top, spacing: 0) {
            cell(row.left, other: row.right, side: .left)
            Divider()
            cell(row.right, other: row.left, side: .right)
        }
        .font(.system(size: 12, design: .monospaced))
    }

    enum Side { case left, right }

    @ViewBuilder func cell(_ text: String?, other: String?, side: Side) -> some View {
        let bg: Color = {
            switch row.kind {
            case .same: return .clear
            case .removed: return side == .left ? Color.red.opacity(0.12) : .clear
            case .added: return side == .right ? Color.green.opacity(0.12) : .clear
            case .changed: return side == .left ? Color.red.opacity(0.08) : Color.green.opacity(0.08)
            }
        }()
        Group {
            if let t = text {
                if row.kind == .changed, let o = other {
                    highlighted(t, against: o, side: side)
                } else {
                    Text(t).foregroundStyle(row.kind == .same ? Color.secondary : Color.primary)
                }
            } else {
                Text(" ")
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 10).padding(.vertical, 3)
        .background(bg)
        .textSelection(.enabled)
    }

    /// Word-level highlighting inside a changed line.
    func highlighted(_ text: String, against other: String, side: Side) -> Text {
        let ops = side == .left ? TextDiff.wordDiff(text, other) : TextDiff.wordDiff(other, text)
        var result = Text("")
        for op in ops {
            switch op {
            case .same(let w): result = result + Text(w + " ")
            case .removed(let w) where side == .left:
                result = result + Text(w + " ").foregroundColor(.red).bold().strikethrough()
            case .added(let w) where side == .right:
                result = result + Text(w + " ").foregroundColor(.green).bold()
            default: break
            }
        }
        return result
    }
}

struct PageEditor: View {
    @EnvironmentObject var model: AppModel
    @Environment(\.dismiss) var dismiss
    @State var page: MonitoredPage
    var onSave: () -> Void
    @State private var ignoreText = ""

    var body: some View {
        Form {
            TextField("Name", text: $page.name)
            TextField("URL", text: $page.url)
            TextField("Organization", text: $page.organization)
            Picker("Category", selection: $page.category) { ForEach(IntelCategory.allCases) { Text($0.title).tag($0) } }
            Picker("Check every", selection: $page.intervalMinutes) {
                Text("6 hours").tag(360); Text("12 hours").tag(720); Text("Daily").tag(1440); Text("Weekly").tag(10080)
            }
            Toggle("Enabled", isOn: $page.enabled)
            TextField("Ignore lines matching (regex, one per line)", text: $ignoreText, axis: .vertical).lineLimit(3...6)
            Text("The monitor already ignores navigation, footers, cookie banners, ads, timestamps and copyright lines. robots.txt is respected.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .frame(width: 520)
        .onAppear { ignoreText = page.ignorePatterns.joined(separator: "\n") }
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") {
                    page.ignorePatterns = ignoreText.components(separatedBy: "\n").map(\.trimmed).filter { !$0.isEmpty }
                    let id = model.store.saveMonitoredPage(page)
                    var saved = page; saved.id = id
                    Task { _ = await model.pageMonitor.check(saved); onSave() }
                    onSave(); dismiss()
                }
                .disabled(page.name.trimmed.isEmpty || URL(string: page.url)?.host == nil)
            }
        }
    }
}
