import SwiftUI
import AppKit
import PulseCore

final class AppDelegate: NSObject, NSApplicationDelegate {
    func applicationDidFinishLaunching(_ notification: Notification) {
        // Ensure a regular, foreground app even when launched from the command line.
        NSApp.setActivationPolicy(.regular)
        NSApp.activate(ignoringOtherApps: true)
    }
    func applicationShouldTerminateAfterLastWindowClosed(_ sender: NSApplication) -> Bool { false }
}

@main
struct PodiatryPulseApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) var delegate
    @StateObject private var model = AppModel()

    var body: some Scene {
        WindowGroup("Podiatry Pulse", id: "main") {
            RootView()
                .environmentObject(model)
                .frame(minWidth: 1080, minHeight: 680)
                .task { if Snapshot.requested { await Snapshot.run(model) } }
        }
        .defaultSize(width: 1440, height: 900)
        .commands { PulseCommands(model: model) }

        Settings {
            SettingsView()
                .environmentObject(model)
                .frame(width: 720, height: 560)
        }

        MenuBarExtra {
            MenuBarContent().environmentObject(model)
        } label: {
            Image(systemName: model.counts.unreadTotal > 0 ? "waveform.path.ecg" : "waveform.path")
        }
    }
}

struct PulseCommands: Commands {
    @ObservedObject var model: AppModel

    var body: some Commands {
        CommandGroup(after: .newItem) {
            Button("Refresh All Sources") { Task { await model.refresh(force: true) } }
                .keyboardShortcut("r", modifiers: [.command])
                .disabled(model.isRefreshing)
            Button("Generate Weekly Digest") {
                model.selection = .digest
                Task { _ = await model.generateDigest() }
            }
            .keyboardShortcut("d", modifiers: [.command, .shift])
        }
        CommandGroup(after: .textEditing) {
            Button("Search Everything") { model.selection = .search; model.focusSearch = true }
                .keyboardShortcut("f", modifiers: [.command, .shift])
        }
        CommandMenu("Go") {
            Button("Today") { model.selection = .today }.keyboardShortcut("1", modifiers: .command)
            Button("All Intelligence") { model.selection = .all }.keyboardShortcut("2", modifiers: .command)
            Button("Professional Politics") { model.selection = .category(.politics) }.keyboardShortcut("3", modifiers: .command)
            Button("Legislation & Policy") { model.selection = .category(.legislation) }.keyboardShortcut("4", modifiers: .command)
            Button("Online Discussions") { model.selection = .category(.discussion) }.keyboardShortcut("5", modifiers: .command)
            Button("Research") { model.selection = .research }.keyboardShortcut("6", modifiers: .command)
            Button("Watchlists") { model.selection = .watchlists }.keyboardShortcut("7", modifiers: .command)
            Button("Saved Articles") { model.selection = .saved }.keyboardShortcut("8", modifiers: .command)
            Button("Weekly Digest") { model.selection = .digest }.keyboardShortcut("9", modifiers: .command)
            Divider()
            Button("Page Changes") { model.selection = .pageChanges }.keyboardShortcut("0", modifiers: .command)
            Button("Sources") { model.selection = .sources }.keyboardShortcut("s", modifiers: [.command, .option])
        }
    }
}

struct MenuBarContent: View {
    @EnvironmentObject var model: AppModel
    var body: some View {
        Text("\(model.counts.unreadTotal) unread · \(model.counts.unreadChanges) page change(s)")
        if let last = model.lastRefresh { Text("Updated \(last.relativeDescription)") }
        Divider()
        Button(model.isRefreshing ? "Refreshing…" : "Refresh Now") { Task { await model.refresh(force: true) } }
            .disabled(model.isRefreshing)
        Button("Open Podiatry Pulse") {
            NSApp.activate(ignoringOtherApps: true)
            NSApp.windows.first { $0.canBecomeMain }?.makeKeyAndOrderFront(nil)
        }
        Divider()
        Button("Quit") { NSApp.terminate(nil) }.keyboardShortcut("q")
    }
}
