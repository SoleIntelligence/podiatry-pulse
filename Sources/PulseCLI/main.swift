import Foundation
import PulseCore

/// Command-line companion used for endpoint verification and headless runs.
///   pulse-cli verify [--db PATH]   Test every built-in source and monitored page against the live internet.
///   pulse-cli refresh [--db PATH]  Run one full collection pass into the database.
///   pulse-cli digest [--db PATH]   Print a weekly digest (Markdown) from the database.

let args = CommandLine.arguments.dropFirst()
let command = args.first ?? "verify"
var dbPath = FileManager.default.temporaryDirectory.appendingPathComponent("pulse-cli-\(ProcessInfo.processInfo.processIdentifier).sqlite").path
if let i = args.firstIndex(of: "--db"), args.index(after: i) < args.endIndex { dbPath = args[args.index(after: i)] }

let env = ProcessInfo.processInfo.environment
let secrets = StaticSecrets([
    "congress.apiKey": env["CONGRESS_API_KEY"] ?? "",
    "legiscan.apiKey": env["LEGISCAN_API_KEY"] ?? "",
    "ncbi.apiKey": env["NCBI_API_KEY"] ?? "",
].filter { !$0.value.isEmpty })

let store = try Store(path: dbPath)
store.seedSourcesIfNeeded(DefaultSources.all)
store.seedPagesIfNeeded(DefaultSources.pages)
store.seedWatchlistsIfNeeded(DefaultSources.watchlists)
let http = HTTPClient()
let engine = IngestionEngine(store: store, http: http, secrets: secrets)

func pad(_ s: String, _ n: Int) -> String { s.count >= n ? String(s.prefix(n)) : s + String(repeating: " ", count: n - s.count) }

switch command {
case "verify":
    print("Verifying \(DefaultSources.all.count) sources and \(DefaultSources.pages.count) monitored pages…")
    print("Every source and page is fetched live, including ones that ship disabled. OK = operational,")
    print("RESTR = the site refuses anonymous access (403/robots/login), FAIL = broken or erroring.\n")
    var ok = 0, restricted = 0, failed = 0, skipped = 0
    func label(_ status: SourceStatus, _ success: Bool) -> String {
        if success { return "OK   " }
        return status == .restricted ? "RESTR" : "FAIL "
    }
    for s in store.sources() where s.kind != .webpage {
        if s.kind == .email || (s.kind == .legiscan && secrets.secret("legiscan.apiKey") == nil) {
            print("SKIP   \(pad(s.name, 46)) needs credentials")
            skipped += 1
            continue
        }
        let r = await engine.test(source: s)
        let status = store.source(id: s.id)?.status ?? .failing
        if r.ok { ok += 1 } else if status == .restricted { restricted += 1 } else { failed += 1 }
        print("\(label(status, r.ok))  \(pad(s.name, 46)) \(r.message)\(s.enabled ? "" : "  [ships disabled]")")
        if let first = r.sample.first { print("       e.g. \(first.title.prefix(90)) | published: \(first.publishedAt.map { Formatters.ymd.string(from: $0) } ?? "n/a")") }
    }
    let monitor = PageMonitor(store: store, http: http)
    for p in store.monitoredPages() {
        let r = await monitor.check(p)
        let status = store.monitoredPages().first { $0.id == p.id }?.status ?? .failing
        if r.error == nil { ok += 1 } else if status == .restricted { restricted += 1 } else { failed += 1 }
        let lines = store.latestSnapshot(pageID: p.id)?.text.components(separatedBy: "\n").count ?? 0
        print("\(label(status, r.error == nil))  \(pad("Page: " + p.name, 46)) \(r.error ?? "baseline captured (\(lines) lines)")")
    }
    print("\n\(ok) operational, \(restricted) restricted, \(failed) failing, \(skipped) skipped (need credentials)")
case "refresh":
    let report = await engine.refresh(force: true)
    let monitor = PageMonitor(store: store, http: http)
    let changes = await monitor.checkDue(force: true)
    print("Inserted \(report.inserted) items from \(report.results.count) sources; \(report.failures) failures; \(changes.filter(\.changed).count) page changes")
    for r in report.results where r.error != nil { print("  \(r.sourceID): \(r.error!)") }
case "digest":
    let result = await DigestBuilder(store: store, ai: nil).build()
    print(result.markdown)
default:
    print("Usage: pulse-cli [verify|refresh|digest] [--db PATH]")
}
