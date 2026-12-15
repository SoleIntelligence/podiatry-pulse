import SwiftUI
import WebKit
import PulseCore

struct DigestView: View {
    @EnvironmentObject var model: AppModel
    @State private var digests: [Digest] = []
    @State private var selectedID: Int64?
    @State private var showSource = false

    var selected: Digest? { digests.first { $0.id == selectedID } }

    var body: some View {
        HSplitView {
            VStack(spacing: 0) {
                HStack {
                    Text("Weekly Digests").font(.headline)
                    Spacer()
                    Button {
                        Task { if let d = await model.generateDigest() { load(); selectedID = d.id } }
                    } label: {
                        if model.isBuildingDigest { ProgressView().controlSize(.small) } else { Label("Generate", systemImage: "wand.and.stars") }
                    }
                    .disabled(model.isBuildingDigest)
                    .help("Build a digest for the past 7 days (⇧⌘D)")
                }
                .padding(10)
                Divider()
                List(selection: $selectedID) {
                    ForEach(digests) { d in
                        VStack(alignment: .leading, spacing: 2) {
                            Text("Week ending \(Formatters.shortDate.string(from: d.weekEnd))").font(.system(size: 13, weight: .medium))
                            HStack(spacing: 6) {
                                Text("Generated \(d.generatedAt.relativeDescription)")
                                if d.usedAI { Label("AI", systemImage: "sparkles").foregroundStyle(.purple) }
                            }
                            .font(.caption).foregroundStyle(.secondary)
                        }
                        .tag(d.id)
                        .contextMenu { Button("Delete", role: .destructive) { model.store.deleteDigest(d.id); load() } }
                    }
                }
                if digests.isEmpty {
                    Text("Digests are generated automatically each \(weekdayName) at \(model.settings.digestHour):00, or on demand.")
                        .font(.caption).foregroundStyle(.secondary).padding(10)
                }
            }
            .frame(minWidth: 220, idealWidth: 250, maxWidth: 320)

            Group {
                if let d = selected {
                    VStack(spacing: 0) {
                        HStack(spacing: 8) {
                            Picker("", selection: $showSource) { Text("Preview").tag(false); Text("Markdown").tag(true) }
                                .pickerStyle(.segmented).labelsHidden().frame(width: 180)
                            Spacer()
                            Menu("Copy") {
                                Button("Markdown") { FileExport.copy(d.markdown) }
                                Button("Plain text") { FileExport.copy(DigestExporter.plainText(d.markdown)) }
                                Button("Rich text (for email / Substack)") { copyRich(d) }
                            }
                            .fixedSize()
                            Menu("Export") {
                                Button("Markdown (.md)…") { export(d, "md", Data(d.markdown.utf8)) }
                                Button("HTML (.html)…") { export(d, "html", Data(DigestExporter.html(d.markdown).utf8)) }
                                Button("Plain text (.txt)…") { export(d, "txt", Data(DigestExporter.plainText(d.markdown).utf8)) }
                                Button("PDF (.pdf)…") { exportPDF(d) }
                            }
                            .fixedSize()
                        }
                        .controlSize(.small)
                        .padding(10)
                        Divider()
                        if showSource {
                            ScrollView {
                                Text(d.markdown).font(.system(size: 12, design: .monospaced)).textSelection(.enabled)
                                    .frame(maxWidth: .infinity, alignment: .leading).padding(16)
                            }
                        } else {
                            HTMLView(html: DigestExporter.html(d.markdown))
                        }
                    }
                } else {
                    EmptyStateView(symbol: "doc.richtext", title: "No digest selected",
                                   message: "Generate a weekly briefing with an executive summary, politics, legislation, research, discussions, industry and upcoming events — ready to adapt into a newsletter.")
                }
            }
            .frame(minWidth: 520, maxWidth: .infinity, maxHeight: .infinity)
        }
        .navigationTitle("Weekly Digest")
        .onAppear { load(); if selectedID == nil { selectedID = digests.first?.id } }
        .onChange(of: model.dataVersion) { load() }
    }

    var weekdayName: String { Calendar.current.weekdaySymbols[(model.settings.digestWeekday - 1 + 7) % 7] }

    func load() { digests = model.store.digests() }

    func fileName(_ d: Digest, _ ext: String) -> String { "Podiatry-Pulse-Digest-\(Formatters.ymd.string(from: d.weekEnd)).\(ext)" }

    func export(_ d: Digest, _ ext: String, _ data: Data) {
        _ = FileExport.save(data: data, suggestedName: fileName(d, ext), allowedExtension: ext)
    }

    func exportPDF(_ d: Digest) {
        Task {
            do {
                let pdf = try await PDFRenderer().render(html: DigestExporter.html(d.markdown))
                export(d, "pdf", pdf)
            } catch { model.errorMessage = "PDF export failed: \(error.localizedDescription)" }
        }
    }

    func copyRich(_ d: Digest) {
        let html = DigestExporter.html(d.markdown)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(html, forType: .html)
        pb.setString(DigestExporter.plainText(d.markdown), forType: .string)
    }
}

/// Read-only WebKit view for rendered HTML; links open in the default browser.
struct HTMLView: NSViewRepresentable {
    let html: String

    func makeCoordinator() -> Coordinator { Coordinator() }

    func makeNSView(context: Context) -> WKWebView {
        let wv = WKWebView()
        wv.navigationDelegate = context.coordinator
        wv.setValue(false, forKey: "drawsBackground")
        return wv
    }

    func updateNSView(_ wv: WKWebView, context: Context) {
        if context.coordinator.lastHTML != html {
            context.coordinator.lastHTML = html
            wv.loadHTMLString(html, baseURL: nil)
        }
    }

    final class Coordinator: NSObject, WKNavigationDelegate {
        var lastHTML = ""
        func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction, decisionHandler: @escaping @MainActor @Sendable (WKNavigationActionPolicy) -> Void) {
            if action.navigationType == .linkActivated, let url = action.request.url {
                NSWorkspace.shared.open(url)
                decisionHandler(.cancel)
            } else {
                decisionHandler(.allow)
            }
        }
    }
}
