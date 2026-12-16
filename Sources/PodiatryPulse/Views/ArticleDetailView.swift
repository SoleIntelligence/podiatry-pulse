import SwiftUI
import PulseCore

/// The reader as a floating panel over the magazine grid (Esc closes, S saves, U toggles read, ⌘O opens the original).
struct ReaderPanel: View {
    @EnvironmentObject var model: AppModel
    let article: Article
    var onChange: () -> Void
    var onClose: () -> Void

    var body: some View {
        ArticleDetailView(article: article, onChange: onChange)
            .overlay(alignment: .topTrailing) {
                Button(action: onClose) {
                    Image(systemName: "xmark").font(.system(size: 12, weight: .bold))
                        .frame(width: 28, height: 28)
                        .background(Circle().fill(.ultraThinMaterial))
                }
                .buttonStyle(.plain)
                .keyboardShortcut(.cancelAction)
                .help("Close (Esc)")
                .padding(14)
            }
            .background(Palette.paper)
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Palette.hairline))
            .shadow(color: .black.opacity(0.3), radius: 30, y: 12)
            .background {
                // Hidden buttons carry the single-key shortcuts while the panel is open.
                Group {
                    Button("") { model.toggleSaved(article); onChange() }.keyboardShortcut("s", modifiers: [])
                    Button("") { model.setRead(article, !article.isRead); onChange() }.keyboardShortcut("u", modifiers: [])
                }
                .opacity(0).allowsHitTesting(false)
            }
    }
}

struct ArticleDetailView: View {
    @EnvironmentObject var model: AppModel
    let article: Article
    var onChange: () -> Void = {}

    @State private var related: [Article] = []
    @State private var duplicates: [Article] = []
    @State private var watchNames: [String] = []
    @State private var analyzing = false

    var publisher: String { article.extra["publisher"] ?? article.sourceName }

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 0) {
                hero
                VStack(alignment: .leading, spacing: 22) {
                    factStrip
                    actionBar
                    if let ai = article.ai { aiBlock(ai) }
                    else if model.aiClient.isAvailable { aiPrompt }
                    sourceBlock
                    if !article.entities.isEmpty || !article.tags.isEmpty { metaBlock }
                    scoreBlock
                    if !duplicates.isEmpty { coverageBlock }
                    if !related.isEmpty { relatedBlock }
                }
                .padding(.horizontal, 32).padding(.vertical, 24)
                .frame(maxWidth: 820, alignment: .leading)
                .frame(maxWidth: .infinity)
            }
        }
        .background(Palette.paper)
        .task(id: article.id) { loadExtras() }
        .textSelection(.enabled)
    }

    func loadExtras() {
        related = model.store.related(to: article)
        duplicates = model.store.duplicates(of: article.id)
        watchNames = model.store.watchlistNames(forArticle: article.id)
    }

    // MARK: Hero

    var hero: some View {
        ZStack(alignment: .bottomLeading) {
            ArticleImage(article: article)
            LinearGradient(stops: [.init(color: .black.opacity(0.15), location: 0), .init(color: .clear, location: 0.25),
                                   .init(color: .black.opacity(0.55), location: 0.6), .init(color: .black.opacity(0.9), location: 1)],
                           startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 12) {
                HStack(spacing: 8) {
                    CategoryChip(category: article.category, onImage: true, short: false)
                    FreshnessBadge(article: article, onImage: true)
                    if article.isBreaking {
                        Text("Published < 48h").font(.system(size: 10, weight: .bold)).textCase(.uppercase).foregroundStyle(.white.opacity(0.85))
                    }
                    Spacer()
                    RelevanceRing(score: article.relevance, size: 38, onImage: true)
                }
                Text(article.title)
                    .font(.system(size: 30, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                    .shadow(color: .black.opacity(0.4), radius: 8, y: 2)
                    .fixedSize(horizontal: false, vertical: true)
                HStack(spacing: 8) {
                    FaviconView(host: article.publisherHost, name: publisher, size: 20)
                    Text(article.extra["publisher"].map { "\($0) via \(article.sourceName)" } ?? article.sourceName)
                        .font(.system(size: 13, weight: .semibold))
                    if let author = article.author, !author.isEmpty {
                        Text("· \(author)").font(.system(size: 13)).lineLimit(1)
                    }
                }
                .foregroundStyle(.white.opacity(0.92))
            }
            .padding(.horizontal, 32).padding(.bottom, 26).padding(.top, 60)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .frame(height: 320)
        .clipped()
    }

    // MARK: Facts

    var factStrip: some View {
        FlowLayout(spacing: 8) {
            fact("calendar", "Published", article.publishedAt.map { Formatters.dateTime.string(from: $0) } ?? "Not provided by source",
                 tint: article.publishedAt == nil ? .secondary : .primary)
            fact("magnifyingglass", "Found", Formatters.dateTime.string(from: article.discoveredAt),
                 tint: article.isLateDiscovery ? .orange : .primary)
            if let ev = article.eventDate {
                fact(article.kind == .regulation ? "hourglass" : "calendar.badge.clock",
                     article.kind == .regulation ? "Deadline" : "Event", Formatters.shortDate.string(from: ev), tint: .orange)
            }
            if !watchNames.isEmpty { fact("binoculars", "Watchlists", watchNames.joined(separator: ", "), tint: .primary) }
            if let c = article.extra["comments"] { fact("bubble.left", "Comments", c, tint: .primary) }
        }
    }

    func fact(_ symbol: String, _ label: String, _ value: String, tint: Color) -> some View {
        HStack(spacing: 7) {
            Image(systemName: symbol).symbolRenderingMode(.hierarchical).foregroundStyle(.secondary)
            VStack(alignment: .leading, spacing: 0) {
                Text(label).font(.system(size: 9.5, weight: .semibold)).textCase(.uppercase).kerning(0.5).foregroundStyle(.secondary)
                Text(value).font(.system(size: 12.5, weight: .medium)).foregroundStyle(tint)
            }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
        .background(RoundedRectangle(cornerRadius: 9, style: .continuous).fill(Palette.card))
        .overlay(RoundedRectangle(cornerRadius: 9, style: .continuous).strokeBorder(Palette.hairline))
    }

    var actionBar: some View {
        HStack(spacing: 8) {
            Button { model.toggleSaved(article); onChange() } label: {
                Label(article.isSaved ? "Saved" : "Save", systemImage: article.isSaved ? "bookmark.fill" : "bookmark")
            }
            Button { model.setRead(article, !article.isRead); onChange() } label: {
                Label(article.isRead ? "Mark Unread" : "Mark Read", systemImage: article.isRead ? "envelope.badge" : "envelope.open")
            }
            if article.url.hasPrefix("http") {
                Button { openExternal(article.url.components(separatedBy: "#pulse-change-").first ?? article.url) } label: {
                    Label("Open Original", systemImage: "arrow.up.right.square")
                }
                .keyboardShortcut("o", modifiers: .command)
                Button { FileExport.copy(article.url) } label: { Label("Copy Link", systemImage: "link") }
            }
            if article.kind == .pageChange {
                Button { model.selection = .pageChanges } label: { Label("View Diff", systemImage: "doc.on.doc") }
            }
            if article.kind == .research {
                Button { model.selection = .research } label: { Label("Research Explorer", systemImage: "books.vertical") }
            }
            Spacer()
        }
        .controlSize(.regular)
        .buttonStyle(.bordered)
    }

    // MARK: AI

    var aiPrompt: some View {
        HStack {
            Image(systemName: "sparkles").foregroundStyle(.purple)
            Text("No AI analysis yet.").foregroundStyle(.secondary)
            Button(analyzing ? "Analyzing…" : "Analyze") {
                analyzing = true
                Task { await model.analyze(article); analyzing = false; onChange() }
            }
            .disabled(analyzing)
            Spacer()
        }
        .font(.callout)
        .padding(12)
        .background(Color.purple.opacity(0.07), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
    }

    func aiBlock(_ ai: AIAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 12) {
            HStack {
                Label("AI analysis", systemImage: "sparkles").font(.caption.weight(.bold)).foregroundStyle(.purple)
                Text("interpretation of the source below · \(ai.model ?? "model")\(ai.generatedAt.map { " · \($0.relativeDescription)" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let e = ai.evidenceType { TagText(text: e.replacingOccurrences(of: "_", with: " "), color: e == "marketing" ? .orange : .purple) }
            }
            Text(ai.summary).font(.system(size: 15, design: .serif)).lineSpacing(3)
            if let why = ai.whyItMatters, !why.isEmpty {
                VStack(alignment: .leading, spacing: 4) {
                    Text("Why it matters to podiatrists").font(.caption.weight(.bold)).textCase(.uppercase).foregroundStyle(.secondary)
                    Text(why).font(.callout)
                }
            }
            HStack(alignment: .top, spacing: 14) {
                if let facts = ai.facts, !facts.isEmpty {
                    bulletList("Reported facts", facts, symbol: "checkmark.seal.fill", tint: .green)
                }
                if let c = ai.commentary, !c.isEmpty {
                    bulletList("Commentary / claims", c, symbol: "quote.bubble.fill", tint: .orange)
                }
            }
        }
        .padding(16)
        .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Color.purple.opacity(0.18)))
    }

    func bulletList(_ title: String, _ items: [String], symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Label(title, systemImage: symbol).symbolRenderingMode(.hierarchical).font(.caption.weight(.bold)).foregroundStyle(tint)
            ForEach(items, id: \.self) { item in
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    Circle().fill(tint.opacity(0.7)).frame(width: 5, height: 5)
                    Text(item).font(.callout).fixedSize(horizontal: false, vertical: true)
                }
            }
        }
        .padding(12)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(tint.opacity(0.07), in: RoundedRectangle(cornerRadius: 10, style: .continuous))
    }

    // MARK: Body text

    var sourceBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "From the source", detail: article.extra["email"] != nil ? "email newsletter — original moved out of your inbox" : nil)
            let text = article.content.trimmed.isEmpty ? article.summary : article.content
            if text.trimmed.isEmpty {
                Text("The source provided only a headline. Open the original to read it.").foregroundStyle(.secondary)
            } else {
                let body = text.count > 12_000 ? String(text.prefix(12_000)) + "…" : text
                Text(body)
                    .font(.system(size: 15.5, design: .serif))
                    .lineSpacing(6)
                    .foregroundStyle(Palette.ink.opacity(0.92))
                    .frame(maxWidth: 680, alignment: .leading)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    // MARK: Entities

    var metaBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "People, organizations & topics")
            if !article.entities.isEmpty {
                FlowLayout(spacing: 8) {
                    ForEach(article.entities, id: \.self) { EntityChip(entity: $0) }
                }
            }
            if !article.tags.isEmpty {
                FlowLayout(spacing: 6) {
                    ForEach(article.tags, id: \.self) { t in
                        Text("#" + t).font(.caption.weight(.medium)).foregroundStyle(.secondary)
                            .padding(.horizontal, 8).padding(.vertical, 3)
                            .background(Capsule().fill(Color.secondary.opacity(0.1)))
                    }
                }
            }
        }
    }

    // MARK: Score

    var scoreBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Why this score", detail: "\(Int(article.relevance)) / 100")
            ScoreBreakdownBar(components: article.scoreBreakdown)
            VStack(alignment: .leading, spacing: 5) {
                ForEach(Array(article.scoreBreakdown.enumerated()), id: \.element.id) { i, c in
                    HStack(spacing: 8) {
                        RoundedRectangle(cornerRadius: 2).fill(ScoreBreakdownBar.color(i)).frame(width: 10, height: 10)
                        Text(c.name).font(.caption.weight(.medium)).frame(width: 140, alignment: .leading)
                        Text("\(Int(c.value * 100))%").font(.caption.monospacedDigit()).frame(width: 38, alignment: .trailing)
                        Text(String(format: "×%.2f", c.weight)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary).frame(width: 40)
                        Text(c.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                    }
                    .accessibilityElement(children: .combine)
                }
            }
        }
    }

    // MARK: Coverage & related

    var coverageBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            SectionHeader(title: "Also covered by", detail: "\(duplicates.count) consolidated duplicate(s)")
            ForEach(duplicates) { d in
                Button { openExternal(d.url) } label: {
                    HStack(spacing: 8) {
                        FaviconView(host: d.publisherHost, name: d.extra["publisher"] ?? d.sourceName, size: 16)
                        Text(d.extra["publisher"] ?? d.sourceName).font(.caption.weight(.semibold))
                        Text(d.title).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    var relatedBlock: some View {
        VStack(alignment: .leading, spacing: 10) {
            SectionHeader(title: "Related stories")
            LazyVGrid(columns: [GridItem(.adaptive(minimum: 220), spacing: 12)], spacing: 12) {
                ForEach(related) { r in
                    Button { openExternal(r.url) } label: {
                        HStack(spacing: 10) {
                            ArticleImage(article: r, compact: true).frame(width: 64, height: 48)
                                .clipShape(RoundedRectangle(cornerRadius: 7, style: .continuous))
                            VStack(alignment: .leading, spacing: 2) {
                                Text(r.title).font(.system(size: 12.5, weight: .semibold, design: .serif)).lineLimit(2)
                                HStack(spacing: 4) {
                                    CategoryLabel(category: r.category)
                                    CompactDate(article: r).font(.caption2).foregroundStyle(.secondary)
                                }
                            }
                            Spacer(minLength: 0)
                        }
                        .padding(8)
                        .background(RoundedRectangle(cornerRadius: 10, style: .continuous).fill(Palette.card))
                        .overlay(RoundedRectangle(cornerRadius: 10, style: .continuous).strokeBorder(Palette.hairline))
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }
}

/// Avatar-style chip: a colored initial disc by entity type, then the name.
struct EntityChip: View {
    let entity: Entity
    var tint: Color {
        switch entity.type {
        case "person": return .orange
        case "organization": return Palette.color(.organization)
        case "company": return Palette.color(.industry)
        case "agency": return Palette.color(.legislation)
        case "place": return Palette.color(.employment)
        default: return .secondary
        }
    }
    var symbol: String {
        switch entity.type {
        case "person": return "person.fill"
        case "organization": return "building.2.fill"
        case "company": return "briefcase.fill"
        case "agency": return "building.columns.fill"
        case "place": return "mappin"
        default: return "tag.fill"
        }
    }
    var body: some View {
        HStack(spacing: 6) {
            ZStack {
                Circle().fill(tint.gradient)
                if entity.type == "person" {
                    Text(Monogram(text: entity.name).letters).font(.system(size: 9.5, weight: .bold, design: .rounded)).foregroundStyle(.white)
                } else {
                    Image(systemName: symbol).font(.system(size: 9, weight: .bold)).foregroundStyle(.white)
                }
            }
            .frame(width: 22, height: 22)
            Text(entity.name).font(.system(size: 12, weight: .medium))
        }
        .padding(.leading, 3).padding(.trailing, 10).padding(.vertical, 3)
        .background(Capsule().fill(tint.opacity(0.1)))
        .help(entity.type.capitalized)
    }
}

/// The relevance score as one segmented bar: each segment is a component's weighted contribution.
struct ScoreBreakdownBar: View {
    let components: [ScoreComponent]
    static let colors: [Color] = [Palette.color(.organization), Palette.color(.politics), Palette.color(.discussion),
                                  Palette.color(.conference), Palette.color(.legislation), Palette.color(.research),
                                  Palette.color(.employment), Palette.color(.industry)]
    static func color(_ i: Int) -> Color { colors[i % colors.count] }

    var body: some View {
        let totalWeight = max(0.0001, components.reduce(0) { $0 + $1.weight })
        GeometryReader { g in
            HStack(spacing: 2) {
                ForEach(Array(components.enumerated()), id: \.element.id) { i, c in
                    let w = g.size.width * (c.weight * c.value / totalWeight)
                    if w > 0.5 {
                        Rectangle().fill(Self.color(i)).frame(width: w)
                            .help("\(c.name): \(Int(c.value * 100))% × weight \(String(format: "%.2f", c.weight))")
                    }
                }
                Spacer(minLength: 0)
            }
            .background(Color.secondary.opacity(0.12))
        }
        .frame(height: 14)
        .clipShape(Capsule())
        .accessibilityLabel("Score breakdown bar")
    }
}
