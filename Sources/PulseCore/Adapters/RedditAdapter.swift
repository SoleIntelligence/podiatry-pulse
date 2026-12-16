import Foundation

/// Secret names for Reddit access, all stored in the Keychain.
public enum RedditSecrets {
    public static let clientID = "reddit.clientID"
    public static let clientSecret = "reddit.clientSecret"
    public static let username = "reddit.username"
    public static let password = "reddit.password"
    public static let feedToken = "reddit.feedToken"
    public static let feedUser = "reddit.feedUser"
}

/// An OAuth bearer token with its expiry.
public struct RedditToken: Sendable, Equatable {
    public var accessToken: String
    public var expiresAt: Date

    public func isValid(at now: Date = Date()) -> Bool { now.addingTimeInterval(60) < expiresAt }
}

/// Reddit API access: OAuth "script" app (password grant), else a personal RSS feed token, else anonymous RSS.
public enum RedditAPI {
    public static let tokenURL = URL(string: "https://www.reddit.com/api/v1/access_token")!
    public static let apiBase = "https://oauth.reddit.com"
    public static let restrictedMessage = "Add Reddit credentials in Settings › Integrations"

    public static func userAgent(username: String?) -> String {
        let who = (username?.trimmed.isEmpty ?? true) ? "unknown" : username!.trimmed
        return "macos:com.soleintelligence.podiatrypulse:v1.0 (by /u/\(who))"
    }

    struct TokenResponse: Decodable {
        let access_token: String?
        let expires_in: Double?
        let error: String?
        let message: String?
    }

    /// Parses Reddit's token endpoint response. Reddit answers 200 with an `error` field for bad credentials.
    public static func parseToken(_ data: Data, now: Date = Date()) throws -> RedditToken {
        guard let r = try? JSONDecoder().decode(TokenResponse.self, from: data) else {
            throw FetchError.parse("Reddit token response")
        }
        if let e = r.error {
            if e == "invalid_grant" || e == "unauthorized_client" || e == "401" {
                throw FetchError.accessRequired("Reddit rejected the username, password or app keys (\(e)). Check them in Settings › Integrations.")
            }
            throw FetchError.parse("Reddit token error: \(e)\(r.message.map { " — \($0)" } ?? "")")
        }
        guard let t = r.access_token, !t.isEmpty else { throw FetchError.parse("Reddit token response had no access_token") }
        return RedditToken(accessToken: t, expiresAt: now.addingTimeInterval(r.expires_in ?? 3600))
    }

    struct Listing: Decodable {
        struct Child: Decodable { let kind: String?; let data: Post }
        struct DataBox: Decodable { let children: [Child] }
        let data: DataBox
    }

    struct Post: Decodable {
        let title: String?
        let selftext: String?
        let url: String?
        let permalink: String?
        let author: String?
        let created_utc: Double?
        let subreddit: String?
        let num_comments: Int?
        let score: Int?
        let thumbnail: String?
        let over_18: Bool?
        let preview: Preview?
        struct Preview: Decodable { let images: [Image]? }
        struct Image: Decodable { let source: ImageSource? }
        struct ImageSource: Decodable { let url: String? }
    }

    /// Turns a Reddit JSON listing into fetched discussion items.
    public static func parseListing(_ data: Data) throws -> [FetchedItem] {
        guard let listing = try? JSONDecoder().decode(Listing.self, from: data) else { throw FetchError.parse("Reddit listing JSON") }
        return listing.data.children.compactMap { child in
            let p = child.data
            guard let title = p.title?.trimmed, !title.isEmpty, let permalink = p.permalink else { return nil }
            let text = HTMLText.decodeEntities(p.selftext ?? "").trimmed
            var extra: [String: String] = [:]
            if let s = p.subreddit { extra["subreddit"] = s; extra["publisher"] = "r/\(s)" }
            if let c = p.num_comments { extra["comments"] = "\(c)" }
            if let s = p.score { extra["score"] = "\(s)" }
            if let link = p.url, link.hasPrefix("http"), !link.contains("reddit.com") { extra["linkedURL"] = link }
            var image: String?
            if p.over_18 != true {
                if let src = p.preview?.images?.first?.source?.url { image = HTMLText.decodeEntities(src) }
                else if let t = p.thumbnail, t.hasPrefix("http") { image = t }
            }
            return FetchedItem(url: "https://www.reddit.com" + permalink, title: HTMLText.decodeEntities(title),
                               summary: text.truncated(700), content: text,
                               author: p.author.map { "u/\($0)" },
                               publishedAt: p.created_utc.map { Date(timeIntervalSince1970: $0) },
                               kind: .discussion, extra: extra, imageURL: image)
        }
    }

    /// Appends a personal feed token to a Reddit RSS URL.
    public static func tokenizedFeedURL(_ base: String, token: String, user: String) -> String {
        guard var c = URLComponents(string: base) else { return base }
        var items = (c.queryItems ?? []).filter { $0.name != "feed" && $0.name != "user" }
        items += [URLQueryItem(name: "feed", value: token), URLQueryItem(name: "user", value: user)]
        c.queryItems = items
        return c.url?.absoluteString ?? base
    }
}

/// Caches OAuth tokens and tracks Reddit's rate-limit headers across sources.
actor RedditSession {
    static let shared = RedditSession()
    private var tokens: [String: RedditToken] = [:]
    private var remaining: Double?
    private var resetAt: Date?

    func token(for key: String) -> RedditToken? {
        guard let t = tokens[key], t.isValid() else { return nil }
        return t
    }
    func store(_ t: RedditToken, for key: String) { tokens[key] = t }
    func invalidate(_ key: String) { tokens[key] = nil }

    func record(_ response: HTTPURLResponse) {
        if let r = response.value(forHTTPHeaderField: "X-Ratelimit-Remaining").flatMap(Double.init) { remaining = r }
        if let s = response.value(forHTTPHeaderField: "X-Ratelimit-Reset").flatMap(Double.init) { resetAt = Date().addingTimeInterval(s) }
    }

    /// Waits out an exhausted window (up to a minute) rather than hammering the API.
    func waitIfNeeded() async throws {
        guard let r = remaining, r < 2, let reset = resetAt, reset > Date() else { return }
        let wait = reset.timeIntervalSinceNow
        guard wait <= 60 else { throw FetchError.http(429, "oauth.reddit.com (rate limit resets in \(Int(wait))s)") }
        try? await Task.sleep(nanoseconds: UInt64(wait * 1_000_000_000))
        remaining = nil
    }
}

/// Reddit source. Config: `subreddit` (e.g. "podiatry"), optional `query` (search instead of /new),
/// `limit`. Picks OAuth when app keys + login are saved, then a personal RSS feed token, then anonymous RSS.
public struct RedditAdapter: SourceAdapter {
    public init() {}

    public enum Route: String, Sendable { case oauth, feedToken, anonymous }

    public static func route(secrets: SecretsProvider) -> Route {
        func has(_ k: String) -> Bool { !(secrets.secret(k)?.trimmed.isEmpty ?? true) }
        if has(RedditSecrets.clientID) && has(RedditSecrets.clientSecret) && has(RedditSecrets.username) && has(RedditSecrets.password) {
            return .oauth
        }
        if has(RedditSecrets.feedToken) && has(RedditSecrets.feedUser) { return .feedToken }
        return .anonymous
    }

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        switch Self.route(secrets: ctx.secrets) {
        case .oauth:
            return try await fetchOAuth(source, ctx: ctx)
        case .feedToken:
            let token = ctx.secrets.secret(RedditSecrets.feedToken)!.trimmed
            let user = ctx.secrets.secret(RedditSecrets.feedUser)!.trimmed
            do {
                return try await fetchRSS(source, ctx: ctx, url: RedditAPI.tokenizedFeedURL(Self.rssURL(source), token: token, user: user))
            } catch let e as FetchError where e.isRestriction || Self.isBlock(e) {
                throw FetchError.accessRequired("Reddit refused the feed token (\(e)). Check it in Settings › Integrations.")
            }
        case .anonymous:
            do {
                return try await fetchRSS(source, ctx: ctx, url: Self.rssURL(source))
            } catch {
                // Reddit blocks anonymous readers; say how to fix it rather than reporting a broken source.
                throw FetchError.accessRequired(RedditAPI.restrictedMessage)
            }
        }
    }

    static func isBlock(_ e: FetchError) -> Bool {
        if case .http(let code, _) = e { return code == 404 || code == 429 }
        return false
    }

    static func subreddit(_ s: Source) -> String { (s.config["subreddit"] ?? "").trimmed }
    static func query(_ s: Source) -> String { (s.config["query"] ?? "").trimmed }

    static func rssURL(_ s: Source) -> String {
        let sub = subreddit(s), q = query(s)
        var c: URLComponents
        if q.isEmpty {
            c = URLComponents(string: "https://www.reddit.com/r/\(sub.isEmpty ? "podiatry" : sub)/new/.rss")!
        } else if sub.isEmpty {
            c = URLComponents(string: "https://www.reddit.com/search.rss")!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "sort", value: "new")]
        } else {
            c = URLComponents(string: "https://www.reddit.com/r/\(sub)/search.rss")!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "restrict_sr", value: "1"), URLQueryItem(name: "sort", value: "new")]
        }
        return c.url!.absoluteString
    }

    static func apiURL(_ s: Source) -> URL {
        let sub = subreddit(s), q = query(s)
        let limit = s.config["limit"] ?? "50"
        var c: URLComponents
        if q.isEmpty {
            c = URLComponents(string: RedditAPI.apiBase + "/r/\(sub.isEmpty ? "podiatry" : sub)/new.json")!
            c.queryItems = [URLQueryItem(name: "limit", value: limit), URLQueryItem(name: "raw_json", value: "1")]
        } else {
            c = URLComponents(string: RedditAPI.apiBase + (sub.isEmpty ? "/search.json" : "/r/\(sub)/search.json"))!
            c.queryItems = [URLQueryItem(name: "q", value: q), URLQueryItem(name: "sort", value: "new"),
                            URLQueryItem(name: "limit", value: limit), URLQueryItem(name: "raw_json", value: "1")]
            if !sub.isEmpty { c.queryItems?.append(URLQueryItem(name: "restrict_sr", value: "1")) }
        }
        return c.url!
    }

    func fetchRSS(_ source: Source, ctx: AdapterContext, url: String) async throws -> [FetchedItem] {
        var s = source
        s.url = url
        s.config["itemKind"] = "discussion"
        return try await RSSAdapter().fetch(s, ctx: ctx)
    }

    func fetchOAuth(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        let id = ctx.secrets.secret(RedditSecrets.clientID)!.trimmed
        let secret = ctx.secrets.secret(RedditSecrets.clientSecret)!.trimmed
        let user = ctx.secrets.secret(RedditSecrets.username)!.trimmed
        let pass = ctx.secrets.secret(RedditSecrets.password)!
        let ua = RedditAPI.userAgent(username: user)
        let key = "\(id)|\(user)"

        for attempt in 0..<2 {
            let token = try await bearer(key: key, id: id, secret: secret, user: user, pass: pass, ua: ua, http: ctx.http)
            try await RedditSession.shared.waitIfNeeded()
            var req = URLRequest(url: Self.apiURL(source))
            req.setValue("bearer \(token.accessToken)", forHTTPHeaderField: "Authorization")
            req.setValue(ua, forHTTPHeaderField: "User-Agent")
            do {
                let (data, resp) = try await ctx.http.send(req)
                await RedditSession.shared.record(resp)
                return try RedditAPI.parseListing(data)
            } catch FetchError.http(401, _) where attempt == 0 {
                await RedditSession.shared.invalidate(key)   // token revoked or expired early: get a new one once
            } catch FetchError.http(403, _) {
                throw FetchError.accessRequired("Reddit denied API access for this app (403). Check the app keys in Settings › Integrations.")
            }
        }
        throw FetchError.accessRequired("Reddit kept rejecting the access token. Check the app keys in Settings › Integrations.")
    }

    func bearer(key: String, id: String, secret: String, user: String, pass: String, ua: String, http: HTTPClient) async throws -> RedditToken {
        if let t = await RedditSession.shared.token(for: key) { return t }
        var req = URLRequest(url: RedditAPI.tokenURL)
        req.httpMethod = "POST"
        let basic = Data("\(id):\(secret)".utf8).base64EncodedString()
        req.setValue("Basic \(basic)", forHTTPHeaderField: "Authorization")
        req.setValue(ua, forHTTPHeaderField: "User-Agent")
        req.setValue("application/x-www-form-urlencoded", forHTTPHeaderField: "Content-Type")
        var form = URLComponents()
        form.queryItems = [URLQueryItem(name: "grant_type", value: "password"), URLQueryItem(name: "username", value: user),
                           URLQueryItem(name: "password", value: pass)]
        // URLComponents leaves "+" alone; a "+" in a password must reach Reddit as %2B, not a space.
        req.httpBody = Data((form.percentEncodedQuery ?? "").replacingOccurrences(of: "+", with: "%2B").utf8)
        let data: Data
        do {
            (data, _) = try await http.send(req)
        } catch FetchError.http(let code, _) where code == 401 || code == 403 {
            throw FetchError.accessRequired("Reddit rejected the app's client ID or secret (\(code)). Check them in Settings › Integrations.")
        }
        let token = try RedditAPI.parseToken(data)
        await RedditSession.shared.store(token, for: key)
        return token
    }
}
