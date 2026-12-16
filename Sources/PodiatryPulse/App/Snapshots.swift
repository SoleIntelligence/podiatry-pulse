import SwiftUI
import AppKit
import PulseCore

/// Renders the main screens to PNG files in light and dark mode, then quits.
/// Run with: `PodiatryPulse --snapshot <folder>` (see scripts/screenshots.sh).
/// Uses offscreen windows, so it works even when the display is asleep or locked.
@MainActor
enum Snapshot {
    static var requested: Bool { CommandLine.arguments.contains("--snapshot") }

    static var outputFolder: URL {
        let args = CommandLine.arguments
        if let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count {
            return URL(fileURLWithPath: args[i + 1], isDirectory: true)
        }
        return URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("docs/screenshots", isDirectory: true)
    }

    struct Shot {
        let name: String
        let selection: SidebarItem
        var height: CGFloat = 900
        var reader = false
    }

    static let shots: [Shot] = [
        Shot(name: "today", selection: .today),
        Shot(name: "today-full", selection: .today, height: 2350),
        Shot(name: "all-intelligence-grid", selection: .all),
        Shot(name: "reader", selection: .all, reader: true),
        Shot(name: "organizations", selection: .category(.organization)),
        Shot(name: "sources", selection: .sources),
        Shot(name: "research", selection: .research),
    ]

    static func run(_ model: AppModel) async {
        let folder = outputFolder
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var q = ArticleQuery(); q.since = Date().daysAgo(3); q.limit = 30
        let readerArticle = model.store.articles(q).first { $0.imagePath != nil } ?? model.store.articles(q).first
        for shot in shots {
            for dark in [false, true] {
                model.selection = shot.selection
                let root = ZStack {
                    RootView()
                    if shot.reader, let a = readerArticle {
                        Color.black.opacity(0.28).ignoresSafeArea()
                        ReaderPanel(article: a, onChange: {}, onClose: {})
                            .frame(maxWidth: 900)
                            .padding(.vertical, 18)
                    }
                }
                .modifier(SnapshotRendering())
                .environmentObject(model)
                let url = folder.appendingPathComponent("\(shot.name)-\(dark ? "dark" : "light").png")
                await render(root, size: CGSize(width: 1440, height: shot.height), dark: dark, to: url)
            }
        }
        print("Wrote \(shots.count * 2) screenshots to \(folder.path)")
        NSApp.terminate(nil)
    }

    static func render<V: View>(_ view: V, size: CGSize, dark: Bool, to url: URL) async {
        let window = UnconstrainedWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: size.width, height: size.height),
                              styleMask: [.titled, .closable, .miniaturizable, .resizable],
                              backing: .buffered, defer: false)
        window.isReleasedWhenClosed = false
        window.title = "Podiatry Pulse"
        window.appearance = NSAppearance(named: dark ? .darkAqua : .aqua)
        let host = NSHostingView(rootView: view)
        window.contentView = host
        window.setContentSize(size)
        window.orderFrontRegardless()
        // Let data load, images decode and animations settle.
        try? await Task.sleep(nanoseconds: 4_000_000_000)
        host.layoutSubtreeIfNeeded()
        window.display()
        // Content only: the glass toolbar does not draw offscreen in dark mode.
        let frameView: NSView = host
        if let rep = frameView.bitmapImageRepForCachingDisplay(in: frameView.bounds) {
            frameView.cacheDisplay(in: frameView.bounds, to: rep)
            if let png = rep.representation(using: .png, properties: [:]) { try? png.write(to: url) }
        }
        window.orderOut(nil)
        window.close()
    }
}

/// Offscreen capture cannot draw the glass scroll-edge effect, so snapshots turn it off.
struct SnapshotRendering: ViewModifier {
    func body(content: Content) -> some View {
        if #available(macOS 26.0, *) {
            content.scrollEdgeEffectHidden(true, for: .all)
        } else {
            content
        }
    }
}

/// A window that may be taller than the screen, for full-page snapshots.
final class UnconstrainedWindow: NSWindow {
    override func constrainFrameRect(_ frameRect: NSRect, to screen: NSScreen?) -> NSRect { frameRect }
}
