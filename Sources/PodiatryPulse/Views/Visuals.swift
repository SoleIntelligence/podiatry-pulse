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
    /// The darkest step of a category ramp: the deep tone in light mode, the full hue in dark mode.
    static func strong(_ c: IntelCategory) -> Color {
        let p = pairs[c]!
        return Color(light: NSColor(hex: p.deep), dark: NSColor(hex: p.light))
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
    /// Varies the pattern, symbol and light per story so neighbouring cards never look identical.
    var seed: UInt64 = 0

    static func seed(_ text: String) -> UInt64 {
        var h: UInt64 = 0xcbf29ce484222325
        for b in text.utf8 { h = (h ^ UInt64(b)) &* 0x100000001b3 }
        return h
    }

    static let symbols: [IntelCategory: [String]] = [
        .politics: ["building.columns", "person.3.sequence", "megaphone", "checkmark.seal"],
        .legislation: ["doc.text.magnifyingglass", "building.columns", "scroll", "signature", "dollarsign.circle"],
        .discussion: ["bubble.left.and.bubble.right", "quote.bubble", "text.bubble", "person.2.wave.2"],
        .organization: ["person.3", "building.2", "rosette", "flag"],
        .conference: ["calendar", "mic", "person.wave.2", "ticket"],
        .employment: ["briefcase", "stethoscope", "person.badge.plus", "map"],
        .industry: ["cpu", "shippingbox", "waveform.path.ecg", "gearshape.2", "cross.case"],
        .research: ["books.vertical", "flask", "chart.bar.xaxis", "doc.richtext", "testtube.2"],
        .general: ["newspaper", "globe.americas", "text.alignleft", "dot.radiowaves.left.and.right"],
    ]

    var body: some View {
        GeometryReader { g in
            let side = min(g.size.width, g.size.height)
            let s = seed
            let options = Self.symbols[category] ?? [category.symbol]
            let symbol = options[Int(s % UInt64(options.count))]
            let pattern = Int((s >> 8) % 4)
            let flip = (s >> 12) & 1 == 1
            let tilt = Double(Int((s >> 16) % 21) - 10)
            let glow = 0.14 + Double((s >> 24) % 10) / 70
            ZStack {
                LinearGradient(colors: Palette.artGradient(category),
                               startPoint: flip ? .bottomTrailing : .bottomLeading, endPoint: flip ? .topLeading : .topTrailing)
                RadialGradient(colors: [.white.opacity(glow), .clear], center: flip ? .topLeading : .topTrailing,
                               startRadius: 0, endRadius: g.size.width * 0.9)
                ArtPattern(kind: pattern, seed: s).opacity(0.13)
                Image(systemName: symbol)
                    .symbolRenderingMode(.hierarchical)
                    .font(.system(size: side * (compact ? 0.46 : 0.52), weight: .ultraLight))
                    .foregroundStyle(.white.opacity(0.3))
                    .rotationEffect(.degrees(tilt))
                    .offset(x: g.size.width * (flip ? -0.24 : 0.24), y: g.size.height * 0.06)
                // Publisher mark on card-sized art only; lead and hero images carry the publisher in their caption.
                if !compact && g.size.height < 260 {
                    VStack {
                        Spacer()
                        HStack(spacing: 6) {
                            FaviconView(host: host, name: publisher, size: 18)
                                .background(RoundedRectangle(cornerRadius: 4).fill(.white.opacity(0.92)).padding(-2))
                            Text(publisher.isEmpty ? category.title : publisher)
                                .font(.system(size: 12, weight: .semibold))
                                .foregroundStyle(.white.opacity(0.94))
                                .lineLimit(1)
                            Spacer()
                        }
                        .padding(12)
                    }
                }
            }
        }
        .accessibilityHidden(true)
    }
}

/// Subtle line/dot textures for fallback art.
struct ArtPattern: View {
    let kind: Int
    let seed: UInt64
    var body: some View {
        Canvas { ctx, size in
            let white = GraphicsContext.Shading.color(.white)
            switch kind {
            case 0: // diagonal hairlines
                var p = Path()
                let step: CGFloat = 14
                var x: CGFloat = -size.height
                while x < size.width { p.move(to: CGPoint(x: x, y: size.height)); p.addLine(to: CGPoint(x: x + size.height, y: 0)); x += step }
                ctx.stroke(p, with: white, lineWidth: 1)
            case 1: // dot grid
                let step: CGFloat = 16
                var y: CGFloat = 8
                while y < size.height {
                    var x: CGFloat = 8
                    while x < size.width { ctx.fill(Path(ellipseIn: CGRect(x: x - 1.5, y: y - 1.5, width: 3, height: 3)), with: white); x += step }
                    y += step
                }
            case 2: // concentric rings from a corner
                let c = CGPoint(x: (seed >> 20) & 1 == 1 ? size.width : 0, y: size.height)
                var r: CGFloat = 30
                while r < max(size.width, size.height) * 1.5 {
                    ctx.stroke(Path(ellipseIn: CGRect(x: c.x - r, y: c.y - r, width: r * 2, height: r * 2)), with: white, lineWidth: 1.2)
                    r += 22
                }
            default: // horizontal bands, like a ruled page
                var y: CGFloat = 10
                var p = Path()
                while y < size.height { p.move(to: CGPoint(x: 0, y: y)); p.addLine(to: CGPoint(x: size.width, y: y)); y += 11 }
                ctx.stroke(p, with: white, lineWidth: 0.8)
            }
        }
        .allowsHitTesting(false)
    }
}

/// The picture for an article: its cached image, else branded category art. Never an empty grey box.
struct ArticleImage: View {
    let article: Article
    var compact = false
    var body: some View {
        let art = CategoryArt(category: article.category, host: article.publisherHost,
                              publisher: article.extra["publisher"] ?? article.sourceName, compact: compact,
                              seed: CategoryArt.seed(article.title))
        Color.clear
            .overlay { CachedImage(path: article.imagePath) { art } }
            .clipped()
    }

}
