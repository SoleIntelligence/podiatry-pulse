import SwiftUI
import PulseCore

/// Global full-text search across articles, AI summaries, research abstracts and webpage change history.
struct GlobalSearchView: View {
    @EnvironmentObject var model: AppModel
    @State private var text = ""
    @State private var window: DateWindow = .all
    @State private var category: IntelCategory?
    @State private var sourceID: String?
    @State private var articles: [Article] = []
    @State private var research: [ResearchArticle] = []
    @State private var changes: [PageChange] = []
    @State private var opened: Article?
    @FocusState private var focused: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            VStack(alignment: .leading, spacing: 8) {
                TextField("Search headlines, content, summaries, organizations, abstracts, tags, page changes…", text: $text)
                    .textFieldStyle(.roundedBorder).font(.title3).focused($focused).onSubmit(run)
                HStack {
                    Picker("Date", selection: $window) { ForEach(DateWindow.allCases) { Text($0.rawValue).tag($0) } }.frame(width: 170)
                    Picker("Category", selection: $category) {
                        Text("All categories").tag(IntelCategory?.none)
                        ForEach(IntelCategory.allCases) { Text($0.title).tag(IntelCategory?.some($0)) }
                    }
                    .frame(width: 230)
                    Picker("Source", selection: $sourceID) {
                        Text("All sources").tag(String?.none)
                        ForEach(model.sources) { Text($0.name).tag(String?.some($0.id)) }
                    }
                    .frame(width: 260)
                    Spacer()
                    Text("Tips: \"exact phrase\", OR, -exclude").font(.caption).foregroundStyle(.secondary)
                }
                .controlSize(.small)
            }
            .padding(14)
            Divider()
            if text.trimmed.isEmpty {
                EmptyStateView(symbol: "magnifyingglass", title: "Search everything", message: "Full-text search is indexed locally and works offline.")
            } else {
                List {
                    Section("Intelligence (\(articles.count))") {
                        ForEach(articles) { a in
                            ArticleRow(article: a).contentShape(Rectangle()).onTapGesture { opened = a }
                        }
                    }
                    if !research.isEmpty {
                        Section("Research abstracts (\(research.count))") {
                            ForEach(research) { r in
                                HStack {
                                    StudyBadge(type: r.studyType)
                                    Text(r.title).lineLimit(1)
                                    Spacer()
                                    Text(r.journal).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { openExternal(r.pubmedURL) }
                            }
                        }
                    }
                    if !changes.isEmpty {
                        Section("Webpage change history (\(changes.count))") {
                            ForEach(changes) { c in
                                VStack(alignment: .leading) {
                                    Text(c.pageName).font(.callout.weight(.medium))
                                    Text(c.summary).font(.caption).foregroundStyle(.secondary).lineLimit(1)
                                }
                                .contentShape(Rectangle())
                                .onTapGesture { model.selection = .pageChanges }
                            }
                        }
                    }
                }
            }
        }
        .navigationTitle("Search")
        .onAppear { focused = true }
        .onChange(of: model.focusSearch) { if model.focusSearch { focused = true; model.focusSearch = false } }
        .onChange(of: text) { run() }
        .onChange(of: window) { run() }
        .onChange(of: category) { run() }
        .onChange(of: sourceID) { run() }
        .sheet(item: $opened) { a in
            VStack(spacing: 0) {
                ArticleDetailView(article: a)
                Divider()
                HStack { Spacer(); Button("Close") { opened = nil }.keyboardShortcut(.cancelAction) }.padding(10)
            }
            .frame(minWidth: 720, minHeight: 640)
        }
    }

    func run() {
        let t = text.trimmed
        guard t.count >= 2 else { articles = []; research = []; changes = []; return }
        var q = ArticleQuery()
        q.search = t
        q.since = window.since
        q.includeDuplicates = true
        q.sort = .relevance
        q.limit = 200
        if let c = category { q.categories = [c] }
        if let s = sourceID { q.sourceIDs = [s] }
        articles = model.store.articles(q)
        research = (category == nil || category == .research) && sourceID == nil ? model.store.searchLocalResearch(t, limit: 50) : []
        changes = category == nil && sourceID == nil ? model.store.pageChanges(search: t, limit: 50) : []
    }
}

struct SettingsView: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        TabView {
            GeneralSettings().tabItem { Label("General", systemImage: "gearshape") }
            NotificationSettings().tabItem { Label("Notifications", systemImage: "bell") }
            ScoringSettings().tabItem { Label("Scoring", systemImage: "chart.bar") }
            AISettings().tabItem { Label("AI", systemImage: "sparkles") }
            IntegrationSettings().tabItem { Label("Integrations", systemImage: "key") }
        }
        .padding(12)
        .navigationTitle("Settings")
    }
}

struct GeneralSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            Section("Collection") {
                Picker("Refresh all sources at least every", selection: $model.settings.refreshMinutes) {
                    Text("30 minutes").tag(30); Text("1 hour").tag(60); Text("2 hours").tag(120); Text("4 hours").tag(240); Text("12 hours").tag(720)
                }
                Text("Each source also has its own interval. Refreshing runs in the background while the app (or its menu bar item) is open.")
                    .font(.caption).foregroundStyle(.secondary)
                Toggle("Open at login", isOn: Binding(get: { model.launchAtLogin }, set: { model.launchAtLogin = $0 }))
            }
            Section("Weekly digest") {
                Toggle("Generate automatically", isOn: $model.settings.autoDigest)
                Picker("Day", selection: $model.settings.digestWeekday) {
                    ForEach(1...7, id: \.self) { Text(Calendar.current.weekdaySymbols[$0 - 1]).tag($0) }
                }
                Picker("Hour", selection: $model.settings.digestHour) { ForEach(5...20, id: \.self) { Text("\($0):00").tag($0) } }
            }
            Section("Storage") {
                Picker("Keep unsaved items for", selection: $model.settings.retentionDays) {
                    Text("90 days").tag(90); Text("6 months").tag(180); Text("1 year").tag(365); Text("Forever").tag(0)
                }
                LabeledContent("Database", value: Store.defaultURL().path)
                Button("Show in Finder") { NSWorkspace.shared.activateFileViewerSelecting([Store.defaultURL()]) }
            }
        }
        .formStyle(.grouped)
    }
}

struct NotificationSettings: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Form {
            Section("Notify me about") {
                Toggle("High-priority developments", isOn: $model.settings.notifyHighPriority)
                HStack {
                    Text("Relevance threshold")
                    Slider(value: $model.settings.notificationThreshold, in: 40...95, step: 5)
                    Text("\(Int(model.settings.notificationThreshold))").monospacedDigit().frame(width: 28)
                }
                Toggle("Watchlist matches", isOn: $model.settings.notifyWatchlists)
                Toggle("Forum posts that name individuals", isOn: $model.settings.notifyNamesMentioned)
                Toggle("Significant website changes", isOn: $model.settings.notifyPageChanges)
                HStack {
                    Text("Change significance threshold")
                    Slider(value: $model.settings.pageAlertThreshold, in: 0.1...0.9, step: 0.05)
                    Text("\(Int(model.settings.pageAlertThreshold * 100))%").monospacedDigit().frame(width: 40)
                }
                Toggle("New research matching saved searches", isOn: $model.settings.notifyResearch)
                Toggle("Legislative updates", isOn: $model.settings.notifyLegislation)
                Toggle("Weekly digest completion", isOn: $model.settings.notifyDigest)
            }
            Section("Quiet hours") {
                Toggle("Silence notifications overnight", isOn: $model.settings.quietHoursEnabled)
                Picker("From", selection: $model.settings.quietStart) { ForEach(0..<24, id: \.self) { Text("\($0):00").tag($0) } }
                Picker("Until", selection: $model.settings.quietEnd) { ForEach(0..<24, id: \.self) { Text("\($0):00").tag($0) } }
            }
            if !Notifier.shared.available {
                Text("Notifications need the bundled app (run scripts/build_app.sh and open Podiatry Pulse.app).").font(.caption).foregroundStyle(.orange)
            }
            Button("Send Test Notification") {
                var s = model.settings; s.quietHoursEnabled = false
                Notifier.shared.post(title: "Podiatry Pulse", body: "Notifications are working.", settings: s)
            }
        }
        .formStyle(.grouped)
    }
}

struct ScoringSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var interests = ""
    var body: some View {
        Form {
            Section("Your interests (boost relevance)") {
                TextField("Comma-separated", text: $interests, axis: .vertical).lineLimit(2...4)
                Button("Apply & Re-score") {
                    model.settings.interests = interests.split(separator: ",").map { $0.trimmed }.filter { !$0.isEmpty }
                }
            }
            Section("Relevance weights") {
                weight("Professional significance", $model.settings.weights.significance)
                weight("Recency", $model.settings.weights.recency)
                weight("Source reliability", $model.settings.weights.reliability)
                weight("Your interests", $model.settings.weights.interests)
                weight("Clinical impact", $model.settings.weights.clinical)
                weight("Regulatory impact", $model.settings.weights.regulatory)
                Text("Every item shows its score breakdown in the reader. Changing weights re-scores the last 30 days.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
        .onAppear { interests = model.settings.interests.joined(separator: ", ") }
    }

    func weight(_ label: String, _ value: Binding<Double>) -> some View {
        HStack {
            Text(label).frame(width: 180, alignment: .leading)
            Slider(value: value, in: 0...0.5, step: 0.05)
            Text(String(format: "%.2f", value.wrappedValue)).monospacedDigit().frame(width: 36)
        }
    }
}

struct AISettings: View {
    @EnvironmentObject var model: AppModel
    @State private var key = ""
    @State private var testResult: String?
    @State private var testing = false

    var keyName: String { model.settings.ai.provider == .anthropic ? "ai.anthropic.key" : "ai.openai.key" }

    var body: some View {
        Form {
            Section {
                Toggle("Enable AI analysis", isOn: $model.settings.ai.enabled)
                Picker("Provider", selection: $model.settings.ai.provider) { ForEach(AIProviderKind.allCases) { Text($0.title).tag($0) } }
                if model.settings.ai.provider == .anthropic {
                    Picker("Model", selection: Binding(get: { model.settings.ai.model }, set: { id in
                        model.settings.ai.model = id
                        if let opt = AIModelOption.anthropic.first(where: { $0.id == id }) {
                            model.settings.ai.inputPricePerM = opt.inputPerM
                            model.settings.ai.outputPricePerM = opt.outputPerM
                        }
                    })) {
                        ForEach(AIModelOption.anthropic) { Text($0.label).tag($0.id) }
                    }
                } else {
                    TextField("Base URL", text: $model.settings.ai.baseURL)
                    TextField("Model", text: $model.settings.ai.model)
                }
                SecureField("API key (stored in Keychain)", text: $key)
                HStack {
                    Button("Save Key") { Keychain.shared.set(keyName, key.trimmed); key = ""; testResult = "Key saved." }.disabled(key.trimmed.isEmpty)
                    Button(testing ? "Testing…" : "Test Connection") {
                        testing = true
                        Task {
                            do { testResult = "Connected: \(try await model.aiClient.testConnection())" }
                            catch { testResult = "\(error)" }
                            testing = false
                            model.reload()
                        }
                    }
                    .disabled(testing || !model.settings.ai.enabled)
                    if Keychain.shared.secret(keyName) != nil { Label("Key on file", systemImage: "checkmark.circle").foregroundStyle(.green).font(.caption) }
                }
                if let r = testResult { Text(r).font(.caption).foregroundStyle(.secondary) }
            } footer: {
                Text("AI summaries always link to their original sources and are labelled as interpretation. Prompts forbid inventing facts, quotes or citations. Results are cached so each item is analysed once.")
            }
            Section("Cost controls") {
                HStack {
                    Text("Monthly spending limit")
                    TextField("", value: $model.settings.ai.monthlyLimitUSD, format: .currency(code: "USD")).frame(width: 90)
                }
                HStack {
                    Text("Price per 1M tokens — input")
                    TextField("", value: $model.settings.ai.inputPricePerM, format: .number).frame(width: 70)
                    Text("output")
                    TextField("", value: $model.settings.ai.outputPricePerM, format: .number).frame(width: 70)
                }
                Stepper("Auto-analyse up to \(model.settings.ai.maxAutoAnalysesPerRefresh) items per refresh", value: $model.settings.ai.maxAutoAnalysesPerRefresh, in: 0...100, step: 5)
                HStack {
                    Text("Only items scoring at least")
                    Slider(value: $model.settings.ai.autoAnalyzeMinScore, in: 0...90, step: 5)
                    Text("\(Int(model.settings.ai.autoAnalyzeMinScore))").monospacedDigit().frame(width: 28)
                }
                Toggle("Explain significant webpage changes", isOn: $model.settings.ai.explainPageChanges)
            }
            Section("Usage this month") {
                let u = model.usage
                LabeledContent("Estimated cost", value: String(format: "$%.3f of $%.2f", u.monthCost, model.settings.ai.monthlyLimitUSD))
                ProgressView(value: min(1, u.monthCost / max(0.01, model.settings.ai.monthlyLimitUSD)))
                LabeledContent("API calls", value: "\(u.monthCalls - u.monthCachedHits) (+\(u.monthCachedHits) served from cache)")
                LabeledContent("Tokens", value: "\(u.monthInputTokens.formatted()) in · \(u.monthOutputTokens.formatted()) out")
                LabeledContent("All time", value: String(format: "$%.2f", u.allTimeCost))
            }
        }
        .formStyle(.grouped)
        .onAppear { model.reload() }
    }
}

struct IntegrationSettings: View {
    @EnvironmentObject var model: AppModel
    @State private var values: [String: String] = [:]
    @State private var saved = ""

    struct Field: Identifiable { let key: String, label: String, secure: Bool, help: String; var id: String { key } }

    let fields: [Field] = [
        Field(key: "email.username", label: "Gmail address", secure: false, help: "Used to import newsletter emails over IMAP."),
        Field(key: "email.password", label: "Gmail app password", secure: true, help: "Create one at myaccount.google.com › Security › App passwords (requires 2-Step Verification). Not your normal password."),
        Field(key: "congress.apiKey", label: "Congress.gov API key", secure: true, help: "Free at api.data.gov/signup. Without it the DEMO_KEY is used (low rate limit)."),
        Field(key: "legiscan.apiKey", label: "LegiScan API key", secure: true, help: "Free at legiscan.com/legiscan for state legislation tracking."),
        Field(key: "ncbi.apiKey", label: "NCBI (PubMed) API key", secure: true, help: "Optional; raises PubMed's rate limit. ncbi.nlm.nih.gov/account."),
        Field(key: "openfda.apiKey", label: "openFDA API key", secure: true, help: "Optional; raises openFDA's rate limit. open.fda.gov/apis/authentication."),
    ]

    let redditFields: [Field] = [
        Field(key: RedditSecrets.clientID, label: "Reddit app client ID", secure: false, help: "Route 1: the string under your app's name at reddit.com/prefs/apps (type: script)."),
        Field(key: RedditSecrets.clientSecret, label: "Reddit app secret", secure: true, help: "Shown as \"secret\" on the same app page."),
        Field(key: RedditSecrets.username, label: "Reddit username", secure: false, help: "The account that created the app. No u/ prefix."),
        Field(key: RedditSecrets.password, label: "Reddit password", secure: true, help: "Stored only in your Mac's Keychain and sent only to reddit.com. Accounts with two-factor login can't use this route; use the feed token instead."),
        Field(key: RedditSecrets.feedToken, label: "Reddit feed token", secure: true, help: "Route 2: from reddit.com/prefs/feeds, copy the value after feed= in any private RSS link."),
        Field(key: RedditSecrets.feedUser, label: "Reddit feed username", secure: false, help: "The value after user= in that same link."),
    ]
    @State private var showRedditHelp = false

    var body: some View {
        Form {
            Section {
                HStack {
                    Text("Route in use: ").foregroundStyle(.secondary) + Text(redditRouteName).fontWeight(.semibold)
                    Spacer()
                    Button { showRedditHelp.toggle() } label: { Label("How to get Reddit access", systemImage: "questionmark.circle") }
                        .buttonStyle(.link)
                        .popover(isPresented: $showRedditHelp, arrowEdge: .trailing) { RedditHelpPopover() }
                }
                ForEach(redditFields) { f in
                    VStack(alignment: .leading, spacing: 2) {
                        fieldRow(f)
                        Text(f.help).font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
                    }
                }
            } header: {
                Label("Reddit", systemImage: "bubble.left.and.bubble.right")
            } footer: {
                Text("The Reddit sources stay Restricted until a real fetch succeeds. After saving, open Sources and press Test on a Reddit source.")
            }
            ForEach(fields) { f in
                Section {
                    fieldRow(f)
                } footer: { Text(f.help) }
            }
            HStack {
                Button("Save to Keychain") {
                    for (k, v) in values where !v.trimmed.isEmpty { Keychain.shared.set(k, v.trimmed) }
                    values = [:]
                    saved = "Saved. Enable the matching source in Sources and press Test."
                }
                Text(saved).font(.caption).foregroundStyle(.secondary)
            }
            Text("Email import moves each processed newsletter to Gmail Trash (recoverable for 30 days). Turn this off per source with trashAfterImport = 0.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }

    var redditRouteName: String {
        switch RedditAdapter.route(secrets: Keychain.shared) {
        case .oauth: return "Reddit API app"
        case .feedToken: return "Personal feed token"
        case .anonymous: return "None yet (Reddit blocks anonymous readers)"
        }
    }

    func fieldRow(_ f: Field) -> some View {
        HStack {
            if f.secure { SecureField(f.label, text: binding(f.key)) } else { TextField(f.label, text: binding(f.key)) }
            if Keychain.shared.secret(f.key) != nil {
                Image(systemName: "checkmark.circle.fill").foregroundStyle(.green).help("Saved in Keychain")
                Button { Keychain.shared.set(f.key, nil); values[f.key] = nil; saved = "Removed \(f.label)." } label: {
                    Image(systemName: "trash")
                }
                .buttonStyle(.borderless).help("Remove from Keychain")
            }
        }
    }

    func binding(_ key: String) -> Binding<String> {
        Binding(get: { values[key] ?? "" }, set: { values[key] = $0 })
    }
}

/// Explains the two ways to give Podiatry Pulse access to Reddit.
struct RedditHelpPopover: View {
    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Reddit access").font(.headline)
            Text("Reddit now refuses anonymous feed readers. Pick one route. Everything you enter is kept in your Mac's Keychain and sent only to reddit.com.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            route(1, "Reddit API app (best)", [
                "Sign in at reddit.com and open reddit.com/prefs/apps.",
                "Choose \"create another app\", pick the type \"script\", any name, redirect uri http://localhost:8080.",
                "Copy the client ID (under the app name) and the secret.",
                "Enter both plus your Reddit username and password. Reddit may need to approve new API apps first; if it says so, use route 2 meanwhile.",
            ], link: "https://www.reddit.com/prefs/apps")
            route(2, "Personal feed token (quick)", [
                "Sign in at reddit.com and open reddit.com/prefs/feeds.",
                "Copy any private RSS link. It ends in ?feed=…&user=….",
                "Paste the feed value as the token and the user value as the username.",
            ], link: "https://www.reddit.com/prefs/feeds")
            Text("Then open Sources and press Test on a Reddit source. It turns Operational only after posts actually come back.")
                .font(.caption).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
        }
        .padding(18)
        .frame(width: 400)
    }

    func route(_ n: Int, _ title: String, _ steps: [String], link: String) -> some View {
        VStack(alignment: .leading, spacing: 5) {
            HStack {
                Text("\(n)").font(.caption.weight(.bold)).foregroundStyle(.white).frame(width: 18, height: 18)
                    .background(Circle().fill(Color.accentColor))
                Text(title).font(.subheadline.weight(.semibold))
                Spacer()
                if let u = URL(string: link) { Link("Open", destination: u).font(.caption) }
            }
            ForEach(Array(steps.enumerated()), id: \.offset) { i, s in
                HStack(alignment: .top, spacing: 6) {
                    Text("\(i + 1).").font(.caption.monospacedDigit()).foregroundStyle(.secondary).frame(width: 16, alignment: .trailing)
                    Text(s).font(.caption).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(10)
        .background(.quaternary.opacity(0.4), in: RoundedRectangle(cornerRadius: 8))
    }
}
