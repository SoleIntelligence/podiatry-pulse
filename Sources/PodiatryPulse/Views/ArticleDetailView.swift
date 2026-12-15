import SwiftUI
import PulseCore

struct ArticleDetailView: View {
    @EnvironmentObject var model: AppModel
    let article: Article
    var onChange: () -> Void = {}

    @State private var related: [Article] = []
    @State private var duplicates: [Article] = []
    @State private var watchNames: [String] = []
    @State private var analyzing = false

    var body: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 16) {
                headerBlock
                actionBar
                if let ai = article.ai { aiBlock(ai) }
                else if model.aiClient.isAvailable { aiPrompt }
                sourceBlock
                if !article.entities.isEmpty || !article.tags.isEmpty { metaBlock }
                scoreBlock
                if !duplicates.isEmpty { coverageBlock }
                if !related.isEmpty { relatedBlock }
            }
            .padding(24)
            .frame(maxWidth: 820, alignment: .leading)
            .frame(maxWidth: .infinity)
        }
        .task(id: article.id) { loadExtras() }
        .textSelection(.enabled)
    }

    func loadExtras() {
        related = model.store.related(to: article)
        duplicates = model.store.duplicates(of: article.id)
        watchNames = model.store.watchlistNames(forArticle: article.id)
    }

    var headerBlock: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 8) {
                CategoryLabel(category: article.category, short: false)
                if article.isBreaking { Text("BREAKING · published < 48h").font(.caption2.weight(.bold)).foregroundStyle(.red) }
                if article.isLateDiscovery {
                    Text("OLDER ITEM · discovered recently").font(.caption2.weight(.bold)).foregroundStyle(.orange)
                }
                Spacer()
                RelevanceMeter(score: article.relevance)
            }
            Text(article.title)
                .font(.system(size: 22, weight: .semibold, design: .serif))
                .fixedSize(horizontal: false, vertical: true)
            Grid(alignment: .leading, horizontalSpacing: 12, verticalSpacing: 3) {
                GridRow {
                    Text("Source").foregroundStyle(.secondary)
                    Text(article.extra["publisher"].map { "\($0) via \(article.sourceName)" } ?? article.sourceName)
                }
                GridRow {
                    Text("Published").foregroundStyle(.secondary)
                    Text(article.publishedAt.map { Formatters.dateTime.string(from: $0) } ?? "Not provided by source")
                }
                GridRow {
                    Text("Discovered").foregroundStyle(.secondary)
                    Text(Formatters.dateTime.string(from: article.discoveredAt))
                }
                if let ev = article.eventDate {
                    GridRow { Text(article.kind == .regulation ? "Deadline" : "Event date").foregroundStyle(.secondary)
                              Text(Formatters.shortDate.string(from: ev)).foregroundStyle(.orange) }
                }
                if !watchNames.isEmpty {
                    GridRow { Text("Watchlists").foregroundStyle(.secondary); Text(watchNames.joined(separator: ", ")) }
                }
            }
            .font(.callout)
        }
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
        .controlSize(.small)
    }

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
        .padding(10)
        .background(Color.purple.opacity(0.06), in: RoundedRectangle(cornerRadius: 6))
    }

    func aiBlock(_ ai: AIAnalysis) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label("AI analysis", systemImage: "sparkles").font(.caption.weight(.semibold)).foregroundStyle(.purple)
                Text("· interpretation of the source below, \(ai.model ?? "model") \(ai.generatedAt.map { "· \($0.relativeDescription)" } ?? "")")
                    .font(.caption).foregroundStyle(.secondary)
                Spacer()
                if let e = ai.evidenceType { TagText(text: e.replacingOccurrences(of: "_", with: " "), color: e == "marketing" ? .orange : .purple) }
            }
            Text(ai.summary).font(.body)
            if let why = ai.whyItMatters, !why.isEmpty {
                VStack(alignment: .leading, spacing: 3) {
                    Text("Why it matters to podiatrists").font(.caption.weight(.semibold))
                    Text(why).font(.callout)
                }
            }
            HStack(alignment: .top, spacing: 16) {
                if let facts = ai.facts, !facts.isEmpty {
                    bulletList("Reported facts", facts, symbol: "checkmark.seal", tint: .green)
                }
                if let c = ai.commentary, !c.isEmpty {
                    bulletList("Commentary / claims", c, symbol: "quote.bubble", tint: .orange)
                }
            }
        }
        .padding(12)
        .background(Color.purple.opacity(0.05), in: RoundedRectangle(cornerRadius: 6))
        .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(Color.purple.opacity(0.15)))
    }

    func bulletList(_ title: String, _ items: [String], symbol: String, tint: Color) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Label(title, systemImage: symbol).font(.caption.weight(.semibold)).foregroundStyle(tint)
            ForEach(items, id: \.self) { Text("• " + $0).font(.callout).fixedSize(horizontal: false, vertical: true) }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    var sourceBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "From the source", detail: article.extra["email"] != nil ? "email newsletter — original moved out of your inbox" : nil)
            let text = article.content.trimmed.isEmpty ? article.summary : article.content
            if text.trimmed.isEmpty {
                Text("The source provided only a headline. Open the original to read it.").foregroundStyle(.secondary)
            } else {
                Text(text.count > 12_000 ? String(text.prefix(12_000)) + "…" : text)
                    .font(.system(size: 14))
                    .lineSpacing(3)
                    .fixedSize(horizontal: false, vertical: true)
            }
        }
    }

    var metaBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Entities & topics")
            FlowLayout {
                ForEach(article.entities, id: \.self) { e in
                    TagText(text: e.name, color: e.type == "person" ? .orange : (e.type == "company" ? .blue : .secondary))
                        .help(e.type.capitalized)
                }
                ForEach(article.tags, id: \.self) { TagText(text: "#" + $0) }
            }
        }
    }

    var scoreBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Why this score", detail: "\(Int(article.relevance)) / 100")
            ForEach(article.scoreBreakdown) { c in
                HStack(spacing: 8) {
                    Text(c.name).font(.caption).frame(width: 150, alignment: .leading)
                    GeometryReader { g in
                        ZStack(alignment: .leading) {
                            Rectangle().fill(Color.secondary.opacity(0.12))
                            Rectangle().fill(Color.accentColor.opacity(0.75)).frame(width: g.size.width * c.value)
                        }
                    }
                    .frame(width: 120, height: 6)
                    Text(String(format: "×%.2f", c.weight)).font(.caption2.monospacedDigit()).foregroundStyle(.tertiary)
                    Text(c.reason).font(.caption).foregroundStyle(.secondary).lineLimit(1).truncationMode(.tail)
                }
                .accessibilityElement(children: .combine)
            }
        }
    }

    var coverageBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Also covered by", detail: "\(duplicates.count) consolidated duplicate(s)")
            ForEach(duplicates) { d in
                Button { openExternal(d.url) } label: {
                    HStack {
                        Text(d.extra["publisher"] ?? d.sourceName).font(.caption.weight(.semibold))
                        Text(d.title).font(.caption).lineLimit(1)
                        Spacer()
                        Image(systemName: "arrow.up.right").font(.caption2)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }

    var relatedBlock: some View {
        VStack(alignment: .leading, spacing: 6) {
            SectionHeader(title: "Related stories")
            ForEach(related) { r in
                Button { openExternal(r.url) } label: {
                    HStack(alignment: .firstTextBaseline, spacing: 8) {
                        CategoryLabel(category: r.category)
                        Text(r.title).font(.callout).lineLimit(1)
                        Spacer()
                        Text(r.effectiveDate, format: .dateTime.month(.abbreviated).day()).font(.caption).foregroundStyle(.secondary)
                    }
                }
                .buttonStyle(.plain)
            }
        }
    }
}
