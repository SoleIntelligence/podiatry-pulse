import SwiftUI
import AppKit
import PulseCore

// MARK: - Palette

extension Color {
    /// A color with separate light- and dark-mode values.
    init(light: NSColor, dark: NSColor) {
        self.init(nsColor: NSColor(name: nil) { appearance in
            appearance.bestMatch(from: [.darkAqua, .vibrantDark]) != nil ? dark : light
        })
    }
    init(hex: UInt32) {
        self.init(red: Double((hex >> 16) & 0xFF) / 255, green: Double((hex >> 8) & 0xFF) / 255, blue: Double(hex & 0xFF) / 255)
    }
}

extension NSColor {
    convenience init(hex: UInt32) {
        self.init(srgbRed: CGFloat((hex >> 16) & 0xFF) / 255, green: CGFloat((hex >> 8) & 0xFF) / 255,
                  blue: CGFloat(hex & 0xFF) / 255, alpha: 1)
    }
}

/// Editorial category palette. Light values are deep enough for text on white (≥ 4.5:1);
/// dark values are lifted so they read on near-black. Hues are spaced so neighbours in charts stay distinct.
enum Palette {
    static let pairs: [IntelCategory: (light: UInt32, dark: UInt32, deep: UInt32)] = [
        .politics:     (0x6D3FC0, 0xB29AF5, 0x2C1663),
        .legislation:  (0xB4441A, 0xF59A6B, 0x4E1A06),
        .discussion:   (0x0E7C7B, 0x5BD1CB, 0x043B3A),
        .organization: (0x1F5FBF, 0x7FB0FF, 0x0B2A5C),
        .conference:   (0x9A6A00, 0xF2C14E, 0x463000),
        .employment:   (0x2E7D32, 0x7DD382, 0x0F3A12),
        .industry:     (0x4A5568, 0xA8B3C7, 0x1C2230),
        .research:     (0xB0254F, 0xF38BA8, 0x4F0D22),
        .general:      (0x5B5B66, 0xB4B4C0, 0x24242B),
    ]
    static func color(_ c: IntelCategory) -> Color {
        let p = pairs[c]!
        return Color(light: NSColor(hex: p.light), dark: NSColor(hex: p.dark))
    }
    /// Gradient stops for fallback art: a deep base and the brand hue.
    static func artGradient(_ c: IntelCategory) -> [Color] {
        let p = pairs[c]!
        return [Color(hex: p.deep), Color(hex: p.light)]
    }
    static let ink = Color(light: NSColor(hex: 0x16161D), dark: NSColor(hex: 0xF4F2EE))
    static let paper = Color(light: NSColor(hex: 0xFBFAF7), dark: NSColor(hex: 0x141417))
    static let card = Color(light: NSColor(hex: 0xFFFFFF), dark: NSColor(hex: 0x1E1E23))
    static let hairline = Color(light: NSColor(white: 0, alpha: 0.08), dark: NSColor(white: 1, alpha: 0.09))
}

// MARK: - Image loading

/// Decoded images kept in memory so scrolling a grid does not re-read files.
@MainActor
final class ImageMemory {
    static let shared = ImageMemory()
    private let cache = NSCache<NSString, NSImage>()
    init() { cache.countLimit = 400 }
    func image(_ path: String) -> NSImage? { cache.object(forKey: path as NSString) }
    func set(_ image: NSImage, _ path: String) { cache.setObject(image, forKey: path as NSString) }
}

/// Shows a cached image file, decoding it off the main thread; `placeholder` until (or unless) it loads.
struct CachedImage<Placeholder: View>: View {
    let path: String?
    var contentMode: ContentMode = .fill
    @ViewBuilder var placeholder: () -> Placeholder
    @State private var image: NSImage?

    var body: some View {
        ZStack {
            if let image {
                Image(nsImage: image).resizable().interpolation(.high).aspectRatio(contentMode: contentMode)
                    .transition(.opacity)
            } else {
                placeholder()
            }
        }
        .task(id: path) { await load() }
    }

    func load() async {
        guard let path else { image = nil; return }
        if let hit = ImageMemory.shared.image(path) { image = hit; return }
        let loaded = await Task.detached(priority: .utility) { () -> NSImage? in
            guard let img = NSImage(contentsOfFile: path), img.isValid, img.size.width >= 2 else { return nil }
            return img
        }.value
        if let loaded {
            ImageMemory.shared.set(loaded, path)
            withAnimation(.easeOut(duration: 0.2)) { image = loaded }
        }
    }
}

/// Site icon for a host, with a lettered monogram until (or unless) one is found.
struct FaviconView: View {
    let host: String?
    var name: String = ""
    var size: CGFloat = 16
    @State private var path: String?

    var body: some View {
        CachedImage(path: path, contentMode: .fit) { Monogram(text: name.isEmpty ? (host ?? "?") : name, size: size) }
            .frame(width: size, height: size)
            .clipShape(RoundedRectangle(cornerRadius: size * 0.22, style: .continuous))
            .task(id: host) {
                guard let host, !host.isEmpty else { return }
                path = await FaviconStore.shared.iconPath(for: host)
            }
            .accessibilityHidden(true)
    }
}

struct Monogram: View {
    let text: String
    var size: CGFloat = 16
    var tint: Color = .secondary
    var letters: String {
        let words = text.replacingOccurrences(of: "www.", with: "").split { !$0.isLetter && !$0.isNumber }
        let picked = words.prefix(2).compactMap(\.first).map(String.init).joined()
        return picked.isEmpty ? "•" : picked.uppercased()
    }
    var body: some View {
        RoundedRectangle(cornerRadius: size * 0.22, style: .continuous)
            .fill(tint.opacity(0.18))
            .overlay(Text(letters).font(.system(size: size * 0.42, weight: .bold, design: .rounded)).foregroundStyle(tint))
            .frame(width: size, height: size)
    }
}

/// Branded art for items without a picture: category gradient, a large SF Symbol and the publisher's icon.
struct CategoryArt: View {
    let category: IntelCategory
    var host: String?
    var publisher: String = ""
    var compact = false

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            ZStack {
                LinearGradient(colors: Palette.artGradient(category), startPoint: .bottomLeading, endPoint: .topTrailing)
                // Soft light falloff gives the flat gradient some depth.
                RadialGradient(colors: [.white.opacity(0.22), .clear], center: .topTrailing, startRadius: 0, endRadius: g.size.width * 0.9)
                Image(systemName: category.symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: side * (compact ? 0.42 : 0.5), weight: .light))
                    .foregroundStyle(.white.opacity(0.28))
                    .rotationEffect(.degrees(-8))
                    .offset(x: g.size.width * 0.22, y: g.size.height * 0.08)
                if !compact {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            FaviconView(host: host, name: publisher, size: max(14, side * 0.11))
                                .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.9)).padding(-2))
                            Text(publisher.isEmpty ? category.title : publisher)
                                .font(.system(size: max(10, side * 0.075), weight: .semibold))
                                .foregroundStyle(.white.opacity(0.92))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(side * 0.07)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// The picture for an article: its cached image, else branded category art. Never an empty grey box.
struct ArticleImage: View {
    let article: Article
    var compact = false
    var body: some View {
        let art = CategoryArt(category: article.category, host: article.publisherHost,
                              publisher: article.extra["publisher"] ?? article.sourceName, compact: compact)
        Color.clear
            .overlay { CachedImage(path: article.imagePath) { art } }
            .clipped()
    }
}
