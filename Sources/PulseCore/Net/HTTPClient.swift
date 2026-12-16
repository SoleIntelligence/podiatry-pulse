import Foundation

public enum FetchError: Error, CustomStringConvertible, Sendable {
    case http(Int, String)
    case robotsDisallowed(String)
    case invalidURL(String)
    case emptyResponse
    case parse(String)
    case missingCredential(String)
    case network(String)
    case loginRequired(String)
    /// The site needs the user's own credentials; the message says where to add them.
    case accessRequired(String)

    public var description: String {
        switch self {
        case .http(let code, let url): return "HTTP \(code) from \(url)"
        case .robotsDisallowed(let url): return "robots.txt disallows automated access to \(url)"
        case .invalidURL(let u): return "Invalid URL: \(u)"
        case .emptyResponse: return "Empty response"
        case .parse(let m): return "Could not parse response: \(m)"
        case .missingCredential(let m): return "Missing credential: \(m)"
        case .network(let m): return "Network error: \(m)"
        case .loginRequired(let url): return "Redirected to a sign-in page: \(url) is not public"
        case .accessRequired(let m): return m
        }
    }

    /// Access denied rather than transient failure.
    public var isRestriction: Bool {
        switch self {
        case .http(let code, _): return code == 401 || code == 403 || code == 451
        case .robotsDisallowed, .missingCredential, .loginRequired, .accessRequired: return true
        default: return false
        }
    }
}

/// Shared HTTP client: polite user agent, timeouts, conditional robots.txt checks.
public final class HTTPClient: @unchecked Sendable {
    public static let userAgent = "PodiatryPulse/1.0 (personal macOS news reader; +https://github.com/SoleIntelligence)"
    private let session: URLSession
    private var robotsCache: [String: RobotsRules] = [:]
    private let lock = NSLock()

    public init() {
        let cfg = URLSessionConfiguration.default
        cfg.timeoutIntervalForRequest = 30
        cfg.timeoutIntervalForResource = 90
        cfg.httpAdditionalHeaders = ["User-Agent": Self.userAgent, "Accept-Language": "en-US,en;q=0.8"]
        cfg.requestCachePolicy = .reloadIgnoringLocalCacheData
        session = URLSession(configuration: cfg)
    }

    public func get(_ urlString: String, headers: [String: String] = [:], respectRobots: Bool = false) async throws -> (Data, HTTPURLResponse) {
        guard let url = URL(string: urlString), url.scheme?.hasPrefix("http") == true else { throw FetchError.invalidURL(urlString) }
        if respectRobots {
            let allowed = try await isAllowed(url)
            if !allowed { throw FetchError.robotsDisallowed(urlString) }
        }
        var req = URLRequest(url: url)
        for (k, v) in headers { req.setValue(v, forHTTPHeaderField: k) }
        return try await perform(req)
    }

    public func send(_ request: URLRequest) async throws -> (Data, HTTPURLResponse) {
        try await perform(request)
    }

    private func perform(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let data: Data
        let response: URLResponse
        do {
            (data, response) = try await session.data(for: req)
        } catch {
            throw FetchError.network(error.localizedDescription)
        }
        guard let http = response as? HTTPURLResponse else { throw FetchError.emptyResponse }
        guard (200..<300).contains(http.statusCode) else {
            throw FetchError.http(http.statusCode, req.url?.host ?? req.url?.absoluteString ?? "")
        }
        if Self.redirectedToLogin(from: req.url, to: http.url) {
            throw FetchError.loginRequired(req.url?.absoluteString ?? "")
        }
        return (data, http)
    }

    /// True when following redirects landed on a sign-in page the original URL did not ask for
    /// (members-only pages answer 200 with a login form, which must not count as a successful fetch).
    static func redirectedToLogin(from original: URL?, to final: URL?) -> Bool {
        guard let original, let final, original != final else { return false }
        let markers = ["login", "log-in", "signin", "sign-in", "sso", "auth"]
        func hits(_ u: URL) -> Bool {
            let s = (u.path + "?" + (u.query ?? "")).lowercased()
            return markers.contains { m in
                s.contains("/\(m)") || s.contains("=\(m)") || s.contains("display=\(m)")
            }
        }
        return hits(final) && !hits(original)
    }

    public func getString(_ url: String, headers: [String: String] = [:], respectRobots: Bool = false) async throws -> String {
        let (data, resp) = try await get(url, headers: headers, respectRobots: respectRobots)
        return Self.decodeText(data, response: resp)
    }

    static func decodeText(_ data: Data, response: HTTPURLResponse?) -> String {
        if let enc = response?.textEncodingName?.lowercased(), enc.contains("1252") || enc.contains("latin") {
            return String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
        }
        return String(data: data, encoding: .utf8) ?? String(data: data, encoding: .windowsCP1252) ?? String(decoding: data, as: UTF8.self)
    }

    // MARK: robots.txt

    public func isAllowed(_ url: URL) async throws -> Bool {
        guard let host = url.host, let scheme = url.scheme else { return false }
        let key = "\(scheme)://\(host)"
        let cached = lock.withLock { robotsCache[key] }
        let rules: RobotsRules
        if let c = cached {
            rules = c
        } else {
            var fetched = RobotsRules(disallow: [], allow: [])
            if let robotsURL = URL(string: key + "/robots.txt") {
                var req = URLRequest(url: robotsURL)
                req.timeoutInterval = 15
                if let (data, resp) = try? await session.data(for: req), let http = resp as? HTTPURLResponse {
                    if http.statusCode == 200 {
                        fetched = RobotsRules.parse(String(decoding: data, as: UTF8.self), agent: "PodiatryPulse")
                    } else if http.statusCode == 401 || http.statusCode == 403 {
                        fetched = RobotsRules(disallow: ["/"], allow: [])
                    }
                }
            }
            lock.withLock { robotsCache[key] = fetched }
            rules = fetched
        }
        var path = url.path.isEmpty ? "/" : url.path
        if let q = url.query { path += "?" + q }
        return rules.allows(path)
    }
}

/// Minimal robots.txt evaluator (longest-match wins, Allow beats Disallow on ties).
public struct RobotsRules: Sendable {
    public var disallow: [String]
    public var allow: [String]

    public static func parse(_ text: String, agent: String) -> RobotsRules {
        var groups: [(agents: [String], allow: [String], disallow: [String])] = []
        var current: (agents: [String], allow: [String], disallow: [String])?
        var lastWasAgent = false
        for raw in text.components(separatedBy: .newlines) {
            let line = raw.split(separator: "#", maxSplits: 1, omittingEmptySubsequences: false).first.map(String.init)?.trimmed ?? ""
            guard let colon = line.firstIndex(of: ":") else { continue }
            let field = line[..<colon].lowercased().trimmed
            let value = line[line.index(after: colon)...].trimmingCharacters(in: .whitespaces)
            switch field {
            case "user-agent":
                if !lastWasAgent { if let c = current { groups.append(c) }; current = ([], [], []) }
                current?.agents.append(value.lowercased())
                lastWasAgent = true
            case "allow":
                lastWasAgent = false
                if !value.isEmpty { current?.allow.append(value) }
            case "disallow":
                lastWasAgent = false
                if !value.isEmpty { current?.disallow.append(value) }
            default:
                lastWasAgent = false
            }
        }
        if let c = current { groups.append(c) }
        let a = agent.lowercased()
        let specific = groups.filter { $0.agents.contains { a.contains($0) && $0 != "*" } }
        let chosen = specific.isEmpty ? groups.filter { $0.agents.contains("*") } : specific
        return RobotsRules(disallow: chosen.flatMap(\.disallow), allow: chosen.flatMap(\.allow))
    }

    public func allows(_ path: String) -> Bool {
        func matchLength(_ rule: String) -> Int? {
            var pattern = rule
            let anchored = pattern.hasSuffix("$")
            if anchored { pattern.removeLast() }
            let parts = pattern.components(separatedBy: "*")
            var idx = path.startIndex
            for (i, part) in parts.enumerated() {
                if part.isEmpty { continue }
                if i == 0 {
                    guard path[idx...].hasPrefix(part) else { return nil }
                    idx = path.index(idx, offsetBy: part.count)
                } else {
                    guard let r = path.range(of: part, range: idx..<path.endIndex) else { return nil }
                    idx = r.upperBound
                }
            }
            if anchored && idx != path.endIndex { return nil }
            return rule.count
        }
        let bestDisallow = disallow.compactMap(matchLength).max() ?? -1
        let bestAllow = allow.compactMap(matchLength).max() ?? -1
        if bestDisallow < 0 { return true }
        return bestAllow >= bestDisallow
    }
}
