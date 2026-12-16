import SwiftUI
import PulseCore

// MARK: - Small pieces

/// Relevance as a ring with the score inside.
struct RelevanceRing: View {
    let score: Double
    var size: CGFloat = 30
    var onImage = false

    var tint: Color {
        score >= 70 ? Color(light: NSColor(hex: 0xC62828), dark: NSColor(hex: 0xFF6B6B))
            : score >= 50 ? Color(light: NSColor(hex: 0xC25E00), dark: NSColor(hex: 0xFFA94D))
            : score >= 30 ? Color.accentColor : Color.secondary
    }

    var body: some View {
        ZStack {
            Circle().stroke(onImage ? Color.white.opacity(0.25) : Color.secondary.opacity(0.18), lineWidth: size * 0.11)
            Circle().trim(from: 0, to: max(0.02, min(1, score / 100)))
                .stroke(onImage ? Color.white : tint, style: StrokeStyle(lineWidth: size * 0.11, lineCap: .round))
                .rotationEffect(.degrees(-90))
            Text("\(Int(score))")
                .font(.system(size: size * 0.36, weight: .bold, design: .rounded).monospacedDigit())
                .foregroundStyle(onImage ? Color.white : Color.primary)
        }
        .frame(width: size, height: size)
        .padding(onImage ? 4 : 0)
        .background { if onImage { Circle().fill(.black.opacity(0.35)) } }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Relevance \(Int(score)) of 100")
        .help("Relevance \(Int(score)) / 100")
    }
}

/// Category chip; on images it sits on a material so it stays readable over any photo.
struct CategoryChip: View {
    let category: IntelCategory
    var onImage = false
    var short = true
    var body: some View {
        Label(short ? category.shortTitle : category.title, systemImage: category.symbol)
            .symbolRenderingMode(.hierarchical)
            .font(.system(size: 10.5, weight: .semibold))
            .textCase(.uppercase)
            .kerning(0.3)
            .labelStyle(ChipLabelStyle())
            .padding(.horizontal, 8).padding(.vertical, 4)
            .foregroundStyle(onImage ? Color.white : category.color)
            .background {
                if onImage { Capsule().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
                else { Capsule().fill(category.color.opacity(0.13)) }
            }
            .overlay { if onImage { Capsule().strokeBorder(category.color.opacity(0.9), lineWidth: 1) } }
            .accessibilityLabel("Category: \(category.title)")
    }
}

struct ChipLabelStyle: LabelStyle {
    func makeBody(configuration: Configuration) -> some View {
        HStack(spacing: 4) { configuration.icon; configuration.title }
    }
}

/// Freshness badge. Old items are labelled as such and never styled as breaking.
enum Freshness {
    case new, lateFind, older, none

    init(_ a: Article) {
        if a.isLateDiscovery { self = .lateFind }
        else if let p = a.publishedAt, Date().timeIntervalSince(p) > 30 * 86_400 { self = .older }
        else if a.headlineLooksOld { self = .older }
        else if a.isBreaking { self = .new }
        else { self = .none }
    }
}

struct FreshnessBadge: View {
    let article: Article
    var onImage = false
    var body: some View {
        switch Freshness(article) {
        case .new: badge("New", "sparkle", Color(light: NSColor(hex: 0xC62828), dark: NSColor(hex: 0xFF6B6B)), help: "Published in the last 48 hours")
        case .lateFind: badge("Late find", "clock.arrow.circlepath", .orange, help: "Published \(article.publishedAt.map { Formatters.shortDate.string(from: $0) } ?? "earlier"), found \(article.discoveredAt.relativeDescription). Not breaking news.")
        case .older: badge("Older", "clock", .secondary, help: article.headlineLooksOld ? "The headline refers to an earlier year; the listed date may be a re-post" : "Published more than 30 days ago")
        case .none: EmptyView()
        }
    }
    func badge(_ text: String, _ symbol: String, _ color: Color, help: String) -> some View {
        Label(text, systemImage: symbol)
            .labelStyle(ChipLabelStyle())
            .font(.system(size: 10, weight: .bold))
            .textCase(.uppercase)
            .padding(.horizontal, 7).padding(.vertical, 3)
            .foregroundStyle(onImage ? Color.white : color)
            .background(Capsule().fill(onImage ? Color.black.opacity(0.45) : color.opacity(0.13)))
            .help(help)
    }
}

/// Compact date: publication date when known, else "found …". Full detail on hover.
struct CompactDate: View {
    let article: Article
    var body: some View {
        Group {
            if let p = article.publishedAt {
                Text(p, format: Calendar.current.isDate(p, equalTo: Date(), toGranularity: .year)
                     ? .dateTime.month(.abbreviated).day() : .dateTime.month(.abbreviated).day().year())
            } else {
                Text("found \(article.discoveredAt.relativeDescription)")
            }
        }
        .help("Published: \(article.publishedAt.map { Formatters.dateTime.string(from: $0) } ?? "not provided by source")\nFound: \(Formatters.dateTime.string(from: article.discoveredAt))")
    }
}

/// Small status icons shared by cards and rows.
struct StoryMarks: View {
    let article: Article
    var onImage = false
    var body: some View {
        HStack(spacing: 5) {
            if article.tags.contains("Names mentioned") {
                Image(systemName: "person.crop.circle.badge.exclamationmark").foregroundStyle(.orange).help("Names individuals")
            }
            if article.ai != nil { Image(systemName: "sparkles").foregroundStyle(.purple).help("AI analysed") }
            if article.duplicateCount > 0 {
                Text("+\(article.duplicateCount)").font(.system(size: 10, weight: .semibold)).foregroundStyle(onImage ? .white.opacity(0.8) : .secondary)
                    .help("Also covered by \(article.duplicateCount) other source(s)")
            }
            if article.isSaved { Image(systemName: "bookmark.fill").foregroundStyle(onImage ? Color.white : Color.accentColor).help("Saved") }
        }
        .font(.system(size: 11))
        .symbolRenderingMode(.hierarchical)
    }
}

// MARK: - Cards

/// The big story at the top of a feed: full-bleed picture, serif headline over a gradient.
struct LeadStoryCard: View {
    let article: Article
    var height: CGFloat = 380
    var label: String? = nil
    var namespace: Namespace.ID? = nil
    @State private var hover = false

    var body: some View {
        ZStack(alignment: .bottomLeading) {
            ArticleImage(article: article)
                .modifier(OptionalMatchedGeometry(id: "img-\(article.id)", namespace: namespace))
                .scaleEffect(hover ? 1.025 : 1)
            LinearGradient(stops: [.init(color: .clear, location: 0.25), .init(color: .black.opacity(0.55), location: 0.6),
                                   .init(color: .black.opacity(0.88), location: 1)], startPoint: .top, endPoint: .bottom)
            VStack(alignment: .leading, spacing: 10) {
                HStack(spacing: 8) {
                    if let label {
                        Text(label).font(.system(size: 11, weight: .heavy)).textCase(.uppercase).kerning(1.2)
                            .foregroundStyle(.white).padding(.horizontal, 8).padding(.vertical, 4)
                            .background(Capsule().fill(article.category.color))
                    }
                    CategoryChip(category: article.category, onImage: true, short: false)
                    FreshnessBadge(article: article, onImage: true)
                    Spacer()
                    RelevanceRing(score: article.relevance, size: 34, onImage: true)
                }
                Spacer(minLength: 0)
                Text(article.title)
                    .font(.system(size: 30, weight: .bold, design: .serif))
                    .foregroundStyle(.white)
                    .lineLimit(3)
                    .shadow(color: .black.opacity(0.35), radius: 6, y: 2)
                    .fixedSize(horizontal: false, vertical: true)
                Text(article.cardSummary)
                    .font(.system(size: 14))
                    .foregroundStyle(.white.opacity(0.85))
                    .lineLimit(2)
                HStack(spacing: 7) {
                    FaviconView(host: article.publisherHost, name: article.extra["publisher"] ?? article.sourceName, size: 18)
                    Text(article.extra["publisher"] ?? article.sourceName).font(.system(size: 12, weight: .semibold))
                    Text("·")
                    CompactDate(article: article).font(.system(size: 12))
                    Spacer()
                    StoryMarks(article: article, onImage: true)
                }
                .foregroundStyle(.white.opacity(0.9))
            }
            .padding(24)
        }
        .frame(height: height)
        .frame(maxWidth: .infinity)
        .clipShape(RoundedRectangle(cornerRadius: 18, style: .continuous))
        .shadow(color: .black.opacity(hover ? 0.22 : 0.10), radius: hover ? 18 : 8, y: hover ? 10 : 4)
        .opacity(article.isRead ? 0.78 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.18)) { hover = h } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Grid card: picture on top, serif headline, two-line summary, source and date.
struct StoryCard: View {
    let article: Article
    var imageHeight: CGFloat = 168
    var namespace: Namespace.ID? = nil
    @State private var hover = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            ZStack(alignment: .top) {
                ArticleImage(article: article)
                    .modifier(OptionalMatchedGeometry(id: "img-\(article.id)", namespace: namespace))
                    .frame(height: imageHeight)
                    .saturation(article.isRead ? 0.55 : 1)
                HStack(alignment: .top) {
                    CategoryChip(category: article.category, onImage: true)
                    FreshnessBadge(article: article, onImage: true)
                    Spacer()
                    RelevanceRing(score: article.relevance, size: 26, onImage: true)
                }
                .padding(10)
            }
            .frame(height: imageHeight)
            .clipped()

            VStack(alignment: .leading, spacing: 7) {
                HStack(alignment: .firstTextBaseline, spacing: 6) {
                    if !article.isRead {
                        Circle().fill(Color.accentColor).frame(width: 7, height: 7).offset(y: -2).accessibilityLabel("Unread")
                    }
                    Text(article.title)
                        .font(.system(size: 16.5, weight: article.isRead ? .medium : .semibold, design: .serif))
                        .foregroundStyle(Palette.ink)
                        .lineLimit(3)
                        .fixedSize(horizontal: false, vertical: true)
                }
                Text(article.cardSummary)
                    .font(.system(size: 12.5))
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer(minLength: 2)
                HStack(spacing: 6) {
                    FaviconView(host: article.publisherHost, name: article.extra["publisher"] ?? article.sourceName, size: 15)
                    Text(article.extra["publisher"] ?? article.sourceName).lineLimit(1).fontWeight(.medium)
                    Text("·").foregroundStyle(.tertiary)
                    CompactDate(article: article).lineLimit(1)
                    Spacer(minLength: 4)
                    StoryMarks(article: article)
                }
                .font(.system(size: 11.5))
                .foregroundStyle(.secondary)
            }
            .padding(14)
            .frame(maxWidth: .infinity, minHeight: 132, alignment: .topLeading)
        }
        .background(Palette.card)
        .clipShape(RoundedRectangle(cornerRadius: 14, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 14, style: .continuous).strokeBorder(Palette.hairline))
        .shadow(color: .black.opacity(hover ? 0.16 : 0.05), radius: hover ? 14 : 4, y: hover ? 8 : 2)
        .offset(y: hover ? -3 : 0)
        .opacity(article.isRead ? 0.72 : 1)
        .onHover { h in withAnimation(.easeOut(duration: 0.16)) { hover = h } }
        .contentShape(Rectangle())
        .accessibilityElement(children: .combine)
    }
}

/// Compact list row with a thumbnail.
struct ArticleRow: View {
    let article: Article
    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            ArticleImage(article: article, compact: true)
                .frame(width: 92, height: 64)
                .clipShape(RoundedRectangle(cornerRadius: 8, style: .continuous))
                .saturation(article.isRead ? 0.55 : 1)
            VStack(alignment: .leading, spacing: 3) {
                HStack(spacing: 6) {
                    CategoryLabel(category: article.category)
                    FreshnessBadge(article: article)
                    Spacer()
                    StoryMarks(article: article)
                    RelevanceRing(score: article.relevance, size: 20)
                }
                HStack(alignment: .firstTextBaseline, spacing: 5) {
                    if !article.isRead { Circle().fill(Color.accentColor).frame(width: 6, height: 6).accessibilityLabel("Unread") }
                    Text(article.title)
                        .font(.system(size: 13.5, weight: article.isRead ? .regular : .semibold, design: .serif))
                        .lineLimit(2)
                        .foregroundStyle(article.isRead ? .secondary : .primary)
                }
                HStack(spacing: 5) {
                    FaviconView(host: article.publisherHost, name: article.extra["publisher"] ?? article.sourceName, size: 12)
                    Text(article.extra["publisher"] ?? article.sourceName).lineLimit(1)
                    Text("·")
                    DateLine(article: article)
                }
                .font(.caption).foregroundStyle(.secondary)
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }
}

/// Applies matchedGeometryEffect only when a namespace is supplied.
struct OptionalMatchedGeometry: ViewModifier {
    let id: String
    let namespace: Namespace.ID?
    func body(content: Content) -> some View {
        if let namespace { content.matchedGeometryEffect(id: id, in: namespace, isSource: true) } else { content }
    }
}
