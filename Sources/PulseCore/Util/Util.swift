import Foundation
import CryptoKit
import os

/// Small JSON helpers for storing arrays/dictionaries in TEXT columns.
public enum JSON {
    public static func encode<T: Encodable>(_ value: T) -> String {
        let enc = JSONEncoder()
        enc.outputFormatting = [.sortedKeys]
        guard let data = try? enc.encode(value) else { return "null" }
        return String(decoding: data, as: UTF8.self)
    }

    public static func decode<T: Decodable>(_ type: T.Type, _ string: String?) -> T? {
        guard let s = string, let data = s.data(using: .utf8) else { return nil }
        return try? JSONDecoder().decode(type, from: data)
    }

    public static func decodeArray(_ string: String?) -> [String] {
        decode([String].self, string) ?? []
    }

    /// Extracts the first top-level JSON object from free text (models sometimes wrap JSON in prose or fences).
    public static func extractObject(_ text: String) -> String? {
        guard let start = text.firstIndex(of: "{") else { return nil }
        var depth = 0
        var inString = false
        var escaped = false
        var idx = start
        while idx < text.endIndex {
            let ch = text[idx]
            if inString {
                if escaped { escaped = false }
                else if ch == "\\" { escaped = true }
                else if ch == "\"" { inString = false }
            } else {
                if ch == "\"" { inString = true }
                else if ch == "{" { depth += 1 }
                else if ch == "}" {
                    depth -= 1
                    if depth == 0 { return String(text[start...idx]) }
                }
            }
            idx = text.index(after: idx)
        }
        return nil
    }
}

public enum Hashing {
    public static func sha256(_ string: String) -> String {
        sha256(Data(string.utf8))
    }
    public static func sha256(_ data: Data) -> String {
        SHA256.hash(data: data).map { String(format: "%02x", $0) }.joined()
    }
}

/// App-wide logging: unified logging plus an in-database ring buffer shown in the Sources view.
public enum Log {
    public static let subsystem = "com.soleintelligence.podiatrypulse"
    static let logger = Logger(subsystem: subsystem, category: "core")
    nonisolated(unsafe) public static var sink: ((String, String, String) -> Void)?

    public static func info(_ message: String, source: String = "app") {
        logger.info("\(source, privacy: .public): \(message, privacy: .public)")
        sink?("info", source, message)
    }
    public static func warn(_ message: String, source: String = "app") {
        logger.warning("\(source, privacy: .public): \(message, privacy: .public)")
        sink?("warn", source, message)
    }
    public static func error(_ message: String, source: String = "app") {
        logger.error("\(source, privacy: .public): \(message, privacy: .public)")
        sink?("error", source, message)
    }
}

extension StringProtocol {
    public var trimmed: String { trimmingCharacters(in: .whitespacesAndNewlines) }
}

extension String {

    /// Collapses all whitespace runs into single spaces.
    public var collapsedWhitespace: String {
        split(whereSeparator: { $0.isWhitespace }).joined(separator: " ")
    }

    public func truncated(_ max: Int) -> String {
        count <= max ? self : String(prefix(max)).trimmed + "…"
    }

    public func containsWord(_ word: String) -> Bool {
        range(of: word, options: [.caseInsensitive, .diacriticInsensitive]) != nil
    }
}

extension Date {
    public func daysAgo(_ n: Int) -> Date { addingTimeInterval(-Double(n) * 86_400) }

    public var relativeDescription: String {
        let f = RelativeDateTimeFormatter()
        f.unitsStyle = .abbreviated
        return f.localizedString(for: self, relativeTo: Date())
    }

    public var startOfWeek: Date {
        var cal = Calendar(identifier: .iso8601)
        cal.timeZone = .current
        let comps = cal.dateComponents([.yearForWeekOfYear, .weekOfYear], from: self)
        return cal.date(from: comps) ?? self
    }
}

public enum Formatters {
    public static let shortDate: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .none; return f
    }()
    public static let dateTime: DateFormatter = {
        let f = DateFormatter(); f.dateStyle = .medium; f.timeStyle = .short; return f
    }()
    public static let iso: ISO8601DateFormatter = ISO8601DateFormatter()
    public static let ymd: DateFormatter = {
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"; f.locale = Locale(identifier: "en_US_POSIX"); return f
    }()
}
