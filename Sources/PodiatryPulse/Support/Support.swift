import Foundation
import Security
import UserNotifications
import AppKit
import WebKit
import UniformTypeIdentifiers
import PulseCore

/// Keychain-backed secrets (API keys, email app password). Never stored in the database.
final class Keychain: SecretsProvider, @unchecked Sendable {
    static let shared = Keychain()
    private let service = "com.soleintelligence.podiatrypulse"
    private var cache: [String: String] = [:]
    private let lock = NSLock()

    func secret(_ name: String) -> String? {
        lock.lock(); defer { lock.unlock() }
        if let v = cache[name] { return v }
        let query: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                    kSecAttrAccount as String: name, kSecReturnData as String: true,
                                    kSecMatchLimit as String: kSecMatchLimitOne]
        var item: CFTypeRef?
        guard SecItemCopyMatching(query as CFDictionary, &item) == errSecSuccess, let data = item as? Data,
              let value = String(data: data, encoding: .utf8) else { return nil }
        cache[name] = value
        return value
    }

    func set(_ name: String, _ value: String?) {
        lock.lock(); defer { lock.unlock() }
        let base: [String: Any] = [kSecClass as String: kSecClassGenericPassword, kSecAttrService as String: service,
                                   kSecAttrAccount as String: name]
        SecItemDelete(base as CFDictionary)
        cache[name] = nil
        guard let v = value, !v.isEmpty else { return }
        var add = base
        add[kSecValueData as String] = Data(v.utf8)
        add[kSecAttrAccessible as String] = kSecAttrAccessibleAfterFirstUnlock
        SecItemAdd(add as CFDictionary, nil)
        cache[name] = v
    }
}

/// User preferences, persisted as JSON in the settings table.
struct AppSettings: Codable, Equatable {
    var refreshMinutes = 60
    var notificationThreshold = 70.0
    var quietHoursEnabled = true
    var quietStart = 22
    var quietEnd = 7
    var notifyHighPriority = true
    var notifyWatchlists = true
    var notifyPageChanges = true
    var notifyResearch = true
    var notifyLegislation = true
    var notifyDigest = true
    var notifyNamesMentioned = true
    var interests: [String] = ["podiatric physician", "scope of practice", "ABFAS", "residency", "artificial intelligence",
                               "private equity", "Indiana", "Medicare", "early weightbearing"]
    var weights = ScoringWeights()
    var retentionDays = 365
    var autoDigest = true
    var digestWeekday = 2   // Monday (Calendar weekday: 1 = Sunday)
    var digestHour = 7
    var pageAlertThreshold = 0.35
    var ai = AIConfig()
    var hasCompletedFirstRun = false
}

/// Native notifications with quiet hours. No-ops when running outside an app bundle.
@MainActor
final class Notifier {
    static let shared = Notifier()
    private var authorized = false
    var available: Bool { Bundle.main.bundleIdentifier != nil && Bundle.main.bundleURL.pathExtension == "app" }

    func requestAuthorization() {
        guard available else { return }
        UNUserNotificationCenter.current().requestAuthorization(options: [.alert, .sound, .badge]) { granted, _ in
            Task { @MainActor in self.authorized = granted }
        }
    }

    func post(title: String, body: String, id: String = UUID().uuidString, settings: AppSettings, userInfo: [String: String] = [:]) {
        guard available else { return }
        if settings.quietHoursEnabled && Self.inQuietHours(settings) { return }
        let content = UNMutableNotificationContent()
        content.title = title
        content.body = body
        content.sound = .default
        content.userInfo = userInfo
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: id, content: content, trigger: nil))
    }

    static func inQuietHours(_ s: AppSettings, now: Date = Date()) -> Bool {
        let h = Calendar.current.component(.hour, from: now)
        if s.quietStart == s.quietEnd { return false }
        return s.quietStart < s.quietEnd ? (h >= s.quietStart && h < s.quietEnd) : (h >= s.quietStart || h < s.quietEnd)
    }
}

/// Renders HTML to PDF with WebKit (used for digest export).
@MainActor
final class PDFRenderer: NSObject, WKNavigationDelegate {
    private var webView: WKWebView?
    private var continuation: CheckedContinuation<Data, Error>?

    func render(html: String) async throws -> Data {
        let wv = WKWebView(frame: NSRect(x: 0, y: 0, width: 816, height: 1056))
        wv.navigationDelegate = self
        webView = wv
        return try await withCheckedThrowingContinuation { cont in
            continuation = cont
            wv.loadHTMLString(html, baseURL: nil)
        }
    }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        let config = WKPDFConfiguration()
        webView.createPDF(configuration: config) { result in
            Task { @MainActor in
                switch result {
                case .success(let data): self.continuation?.resume(returning: data)
                case .failure(let e): self.continuation?.resume(throwing: e)
                }
                self.continuation = nil
                self.webView = nil
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) {
        continuation?.resume(throwing: error)
        continuation = nil
    }
}

enum FileExport {
    /// Shows a save panel and writes data. Returns the URL written, if any.
    @MainActor
    static func save(data: Data, suggestedName: String, allowedExtension: String) -> URL? {
        let panel = NSSavePanel()
        panel.nameFieldStringValue = suggestedName
        panel.canCreateDirectories = true
        if let t = UTTypeLookup.type(forExtension: allowedExtension) { panel.allowedContentTypes = [t] }
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        do { try data.write(to: url); return url } catch {
            NSAlert(error: error).runModal()
            return nil
        }
    }

    @MainActor
    static func copy(_ string: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(string, forType: .string)
    }
}

enum UTTypeLookup {
    static func type(forExtension ext: String) -> UTType? { UTType(filenameExtension: ext) }
}
