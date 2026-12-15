import SwiftUI
import PulseCore

extension IntelCategory {
    var color: Color {
        switch self {
        case .politics: return Color(red: 0.62, green: 0.36, blue: 0.86)
        case .legislation: return Color(red: 0.86, green: 0.42, blue: 0.20)
        case .discussion: return Color(red: 0.18, green: 0.62, blue: 0.62)
        case .organization: return Color(red: 0.20, green: 0.48, blue: 0.90)
        case .conference: return Color(red: 0.85, green: 0.65, blue: 0.10)
        case .employment: return Color(red: 0.30, green: 0.65, blue: 0.32)
        case .industry: return Color(red: 0.45, green: 0.50, blue: 0.60)
        case .research: return Color(red: 0.82, green: 0.30, blue: 0.45)
        case .general: return Color.secondary
        }
    }
}

extension SourceStatus {
    var color: Color {
        switch self {
        case .operational: return .green
        case .degraded: return .yellow
        case .failing: return .red
        case .restricted: return .orange
        case .untested: return .gray
        case .disabled: return Color.gray.opacity(0.4)
        }
    }
}

/// Compact colored category label (a dot + text, not a pill).
struct CategoryLabel: View {
    let category: IntelCategory
    var short = true
    var body: some View {
        HStack(spacing: 4) {
            Circle().fill(category.color).frame(width: 6, height: 6)
            Text(short ? category.shortTitle : category.title)
                .font(.caption2.weight(.semibold))
                .textCase(.uppercase)
                .foregroundStyle(category.color)
        }
        .accessibilityLabel("Category: \(category.title)")
    }
}

/// Five-segment relevance meter with the numeric score.
struct RelevanceMeter: View {
    let score: Double
    var showNumber = true
    var body: some View {
        HStack(spacing: 4) {
            HStack(spacing: 1.5) {
                ForEach(0..<5, id: \.self) { i in
                    Rectangle()
                        .fill(Double(i) < (score / 20).rounded(.up) ? tint : Color.secondary.opacity(0.18))
                        .frame(width: 4, height: 9)
                }
            }
            if showNumber {
                Text("\(Int(score))").font(.caption2.monospacedDigit()).foregroundStyle(.secondary)
            }
        }
        .accessibilityElement(children: .ignore)
        .accessibilityLabel("Relevance \(Int(score)) of 100")
    }
    var tint: Color { score >= 70 ? .red : score >= 50 ? .orange : score >= 30 ? .accentColor : .secondary }
}

struct StatusDot: View {
    let status: SourceStatus
    var body: some View {
        Circle().fill(status.color).frame(width: 8, height: 8)
            .accessibilityLabel(status.title)
            .help(status.title)
    }
}

/// Publication vs discovery date, never conflated.
struct DateLine: View {
    let article: Article
    var body: some View {
        HStack(spacing: 6) {
            if let p = article.publishedAt {
                Text(p, format: .dateTime.month(.abbreviated).day().year())
                    .help("Published \(Formatters.dateTime.string(from: p))")
            } else {
                Text("Date unknown").help("The source did not provide a publication date")
            }
            if article.isLateDiscovery {
                Text("· found \(article.discoveredAt.relativeDescription)")
                    .foregroundStyle(.orange)
                    .help("Older item discovered recently — not breaking news")
            } else if article.publishedAt == nil {
                Text("· found \(article.discoveredAt.relativeDescription)")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }
}

struct SectionHeader: View {
    let title: String
    var detail: String? = nil
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).font(.system(size: 11, weight: .semibold)).textCase(.uppercase).kerning(0.6).foregroundStyle(.secondary)
            if let d = detail { Text(d).font(.caption).foregroundStyle(.tertiary) }
            Spacer()
        }
        .padding(.bottom, 2)
        .overlay(alignment: .bottom) { Divider() }
        .accessibilityAddTraits(.isHeader)
    }
}

struct EmptyStateView: View {
    let symbol: String
    let title: String
    let message: String
    var body: some View {
        VStack(spacing: 8) {
            Image(systemName: symbol).font(.system(size: 28, weight: .light)).foregroundStyle(.tertiary)
            Text(title).font(.headline)
            Text(message).font(.callout).foregroundStyle(.secondary).multilineTextAlignment(.center).frame(maxWidth: 360)
        }
        .padding(40)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
    }
}

/// Simple wrapping layout for tags/entities.
struct FlowLayout: Layout {
    var spacing: CGFloat = 6
    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let width = proposal.width ?? 400
        var x: CGFloat = 0, y: CGFloat = 0, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > width && x > 0 { x = 0; y += rowH + spacing; rowH = 0 }
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
        return CGSize(width: width, height: y + rowH)
    }
    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        var x = bounds.minX, y = bounds.minY, rowH: CGFloat = 0
        for v in subviews {
            let s = v.sizeThatFits(.unspecified)
            if x + s.width > bounds.maxX && x > bounds.minX { x = bounds.minX; y += rowH + spacing; rowH = 0 }
            v.place(at: CGPoint(x: x, y: y), proposal: ProposedViewSize(s))
            x += s.width + spacing; rowH = max(rowH, s.height)
        }
    }
}

struct TagText: View {
    let text: String
    var color: Color = .secondary
    var body: some View {
        Text(text)
            .font(.caption)
            .padding(.horizontal, 6).padding(.vertical, 2)
            .background(color.opacity(0.10), in: RoundedRectangle(cornerRadius: 3))
            .foregroundStyle(color == .secondary ? Color.primary.opacity(0.8) : color)
    }
}

@MainActor
func openExternal(_ s: String) {
    if let u = URL(string: s), u.scheme?.hasPrefix("http") == true { NSWorkspace.shared.open(u) }
}
