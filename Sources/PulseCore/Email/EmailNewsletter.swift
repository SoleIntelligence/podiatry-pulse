import Foundation

/// Minimal RFC 822 / MIME parser sufficient for newsletters.
public struct MIMEMessage: Sendable {
    public var headers: [String: String]
    public var html: String?
    public var text: String?

    public var subject: String { MIMEMessage.decodeEncodedWords(headers["subject"] ?? "(no subject)") }
    public var from: String { headers["from"] ?? "" }
    public var messageID: String { (headers["message-id"] ?? "").trimmingCharacters(in: CharacterSet(charactersIn: "<> ")) }
    public var date: Date? {
        guard var d = headers["date"] else { return nil }
        if let p = d.firstIndex(of: "(") { d = String(d[..<p]).trimmed }
        return DateParsing.parse(d)
    }

    public static func parse(_ data: Data) -> MIMEMessage {
        let raw = String(data: data, encoding: .utf8) ?? String(decoding: data, as: UTF8.self)
        var msg = MIMEMessage(headers: [:], html: nil, text: nil)
        let (headers, body) = splitHeaders(raw)
        msg.headers = headers
        msg.walk(headers: headers, body: body)
        return msg
    }

    static func splitHeaders(_ raw: String) -> ([String: String], String) {
        let normalized = raw.replacingOccurrences(of: "\r\n", with: "\n")
        let parts = normalized.components(separatedBy: "\n\n")
        let headerBlock = parts.first ?? ""
        let body = parts.dropFirst().joined(separator: "\n\n")
        var headers: [String: String] = [:]
        var lastKey: String?
        for line in headerBlock.components(separatedBy: "\n") {
            if let first = line.first, first == " " || first == "\t", let k = lastKey {
                headers[k, default: ""] += " " + line.trimmed
                continue
            }
            guard let colon = line.firstIndex(of: ":") else { continue }
            let key = line[..<colon].lowercased().trimmed
            let value = line[line.index(after: colon)...].trimmed
            if headers[key] == nil { headers[key] = value }
            lastKey = key
        }
        return (headers, body)
    }

    static func param(_ header: String, _ name: String) -> String? {
        let pattern = "(?i)\(name)\\s*=\\s*(\"([^\"]*)\"|([^;\\s]+))"
        guard let re = try? NSRegularExpression(pattern: pattern),
              let m = re.firstMatch(in: header, range: NSRange(header.startIndex..., in: header)) else { return nil }
        for g in [2, 3] { if let r = Range(m.range(at: g), in: header) { return String(header[r]) } }
        return nil
    }

    mutating func walk(headers: [String: String], body: String) {
        let ctype = headers["content-type"] ?? "text/plain"
        let lower = ctype.lowercased()
        if lower.hasPrefix("multipart/"), let boundary = Self.param(ctype, "boundary") {
            let delimiter = "--" + boundary
            let sections = body.components(separatedBy: delimiter).dropFirst()
            for section in sections {
                if section.hasPrefix("--") { break }
                let trimmedSection = section.hasPrefix("\n") ? String(section.dropFirst()) : section
                let (h, b) = Self.splitHeaders(trimmedSection)
                walk(headers: h, body: b)
            }
            return
        }
        let charset = Self.param(ctype, "charset")
        let decoded = Self.decodeBody(body, encoding: headers["content-transfer-encoding"], charset: charset)
        if lower.hasPrefix("text/html"), html == nil { html = decoded }
        else if lower.hasPrefix("text/plain"), text == nil { text = decoded }
    }

    static func stringEncoding(_ charset: String?) -> String.Encoding {
        switch charset?.lowercased() {
        case "iso-8859-1", "latin1": return .isoLatin1
        case "windows-1252", "cp1252": return .windowsCP1252
        case "us-ascii", "ascii": return .ascii
        default: return .utf8
        }
    }

    static func decodeBody(_ body: String, encoding: String?, charset: String?) -> String {
        let enc = stringEncoding(charset)
        switch encoding?.lowercased().trimmed {
        case "base64":
            let compact = body.components(separatedBy: .whitespacesAndNewlines).joined()
            guard let d = Data(base64Encoded: compact, options: .ignoreUnknownCharacters) else { return body }
            return String(data: d, encoding: enc) ?? String(decoding: d, as: UTF8.self)
        case "quoted-printable":
            let d = quotedPrintable(body)
            return String(data: d, encoding: enc) ?? String(decoding: d, as: UTF8.self)
        default:
            return body
        }
    }

    static func quotedPrintable(_ s: String) -> Data {
        var out = Data()
        let bytes = Array(s.replacingOccurrences(of: "=\n", with: "").replacingOccurrences(of: "=\r\n", with: "").utf8)
        var i = 0
        while i < bytes.count {
            if bytes[i] == UInt8(ascii: "="), i + 2 < bytes.count,
               let v = UInt8(String(decoding: bytes[(i + 1)...(i + 2)], as: UTF8.self), radix: 16) {
                out.append(v); i += 3
            } else {
                out.append(bytes[i]); i += 1
            }
        }
        return out
    }

    /// RFC 2047 encoded-words in headers (=?utf-8?Q?...?= / =?utf-8?B?...?=).
    public static func decodeEncodedWords(_ s: String) -> String {
        guard s.contains("=?") else { return s }
        let re = try! NSRegularExpression(pattern: #"=\?([^?]+)\?([bBqQ])\?([^?]*)\?="#)
        var result = s
        for m in re.matches(in: s, range: NSRange(s.startIndex..., in: s)).reversed() {
            guard let whole = Range(m.range, in: s), let csR = Range(m.range(at: 1), in: s),
                  let encR = Range(m.range(at: 2), in: s), let txtR = Range(m.range(at: 3), in: s) else { continue }
            let enc = stringEncoding(String(s[csR]))
            let payload = String(s[txtR])
            let decoded: String
            if s[encR].uppercased() == "B" {
                decoded = Data(base64Encoded: payload).flatMap { String(data: $0, encoding: enc) } ?? payload
            } else {
                decoded = String(data: quotedPrintable(payload.replacingOccurrences(of: "_", with: " ")), encoding: enc) ?? payload
            }
            if let rr = Range(m.range, in: result), whole == rr { result.replaceSubrange(rr, with: decoded) }
        }
        return result.replacingOccurrences(of: "?= =?", with: "")
    }
}

/// Pulls newsletter emails over IMAP, turns them into intelligence items, then optionally moves them to Trash.
///
/// Config keys: `senders` (comma list), `host` (default imap.gmail.com), `trashAfterImport` ("1"/"0"), `days` (lookback).
/// Secrets: `email.username`, `email.password` (an app password for Gmail).
public struct EmailNewsletterAdapter: SourceAdapter {
    public init() {}

    static let junkLinkText = ["unsubscribe", "view in browser", "view online", "manage preferences", "update your preferences",
                               "privacy policy", "forward to a friend", "click here", "facebook", "twitter", "linkedin", "instagram",
                               "youtube", "advertise", "contact us", "email preferences", "terms of use", "read online", "subscribe"]

    public func fetch(_ source: Source, ctx: AdapterContext) async throws -> [FetchedItem] {
        guard let user = ctx.secrets.secret("email.username"), !user.isEmpty,
              let pass = ctx.secrets.secret("email.password"), !pass.isEmpty else {
            throw FetchError.missingCredential("email address and app password — add them in Settings › Integrations")
        }
        let senders = (source.config["senders"] ?? "").split(separator: ",").map { $0.trimmed }.filter { !$0.isEmpty }
        guard !senders.isEmpty else { throw FetchError.parse("No newsletter senders configured for this source") }
        let trash = source.config["trashAfterImport"] != "0"
        let days = Int(source.config["days"] ?? "") ?? 21

        let client = IMAPClient(host: source.config["host"] ?? "imap.gmail.com")
        try await client.connect()
        defer { client.close() }
        try await client.login(user: user, password: pass)
        try await client.select("INBOX")

        let since = Date().daysAgo(days)
        let fmt = DateFormatter()
        fmt.locale = Locale(identifier: "en_US_POSIX")
        fmt.dateFormat = "dd-MMM-yyyy"
        var uids: [Int] = []
        for sender in senders {
            uids += try await client.uidSearch("SINCE \(fmt.string(from: since)) FROM \(IMAPClient.quote(sender))")
        }
        uids = Array(Set(uids)).sorted()
        var items: [FetchedItem] = []
        var trashBox: String?
        for uid in uids.suffix(40) {
            guard let raw = try await client.fetchRaw(uid: uid) else { continue }
            let msg = MIMEMessage.parse(raw)
            let messageID = msg.messageID.isEmpty ? "uid-\(uid)-\(msg.subject)" : msg.messageID
            if ctx.store.emailSeen(messageID) { continue }
            let newItems = await Self.items(from: msg, messageID: messageID, sourceName: source.name, ai: ctx.ai)
            items += newItems
            var trashed = false
            // Only remove the email once its content has been captured.
            if trash && !newItems.isEmpty {
                do {
                    if trashBox == nil { trashBox = try await client.trashMailbox() }
                    try await client.move(uid: uid, to: trashBox!)
                    trashed = true
                } catch {
                    Log.warn("Could not move newsletter to Trash: \(error)", source: source.id)
                }
            }
            ctx.store.markEmailSeen(messageID, sourceID: source.id, trashed: trashed)
        }
        await client.logout()
        return items
    }

    /// One item for the newsletter issue plus one per story (AI-split when available, link-based otherwise).
    static func items(from msg: MIMEMessage, messageID: String, sourceName: String, ai: AIAnalyzer?) async -> [FetchedItem] {
        let html = msg.html ?? ""
        let text = html.isEmpty ? (msg.text ?? "") : HTMLText.text(from: html, stripBoilerplate: false)
        guard !text.trimmed.isEmpty else { return [] }
        let issueURL = "pulse-email://\(messageID.addingPercentEncoding(withAllowedCharacters: .urlPathAllowed) ?? messageID)"
        var items = [FetchedItem(url: issueURL, title: msg.subject, summary: text.collapsedWhitespace.truncated(600),
                                 content: text, author: msg.from, publishedAt: msg.date, kind: .newsletter,
                                 extra: ["email": "1", "from": msg.from, "messageID": messageID])]

        if let ai, ai.client.isAvailable, let stories = try? await ai.splitNewsletter(subject: msg.subject, text: text) {
            for (i, s) in stories.enumerated() {
                let url = s.link.flatMap { $0.hasPrefix("http") ? $0 : nil } ?? "\(issueURL)#story-\(i + 1)"
                items.append(FetchedItem(url: url, title: s.headline, summary: s.summary, content: s.summary,
                                         author: sourceName, publishedAt: msg.date, kind: .news,
                                         extra: ["email": "1", "newsletter": msg.subject, "aiExtracted": "1"]))
            }
        } else if !html.isEmpty {
            var seen = Set<String>()
            for link in HTMLText.links(from: html, baseURL: nil, stripBoilerplate: false) {
                let t = link.text.lowercased()
                guard link.href.hasPrefix("http"), link.text.count >= 28, link.text.count <= 200,
                      !junkLinkText.contains(where: { t.contains($0) }),
                      seen.insert(Dedup.canonicalURL(link.href)).inserted else { continue }
                items.append(FetchedItem(url: link.href, title: link.text, summary: "From \(msg.subject)", author: sourceName,
                                         publishedAt: msg.date, kind: .news, extra: ["email": "1", "newsletter": msg.subject]))
                if items.count > 30 { break }
            }
        }
        return items
    }
}

extension AIAnalyzer {
    public struct NewsletterStory: Codable, Sendable {
        public var headline: String
        public var summary: String
        public var link: String?
    }

    static let newsletterSchema: [String: Any] = [
        "type": "object", "additionalProperties": false, "required": ["stories"],
        "properties": ["stories": ["type": "array", "items": [
            "type": "object", "additionalProperties": false, "required": ["headline", "summary", "link"],
            "properties": ["headline": ["type": "string"], "summary": ["type": "string"],
                           "link": ["type": "string", "description": "URL that appears in the text for this story, or empty string"]],
        ]]],
    ]

    /// Splits a newsletter issue into its individual stories, using only the newsletter's own text.
    public func splitNewsletter(subject: String, text: String) async throws -> [NewsletterStory] {
        let system = """
        You split a podiatry newsletter issue into its separate stories or items.
        \(Self.groundingRules)
        For each distinct item give a short factual headline, a 1-3 sentence summary of what the newsletter says, and
        the item's link if a URL for it appears in the text (else empty string). Skip ads, sponsor blurbs, and boilerplate.
        """
        let user = "Newsletter: \(subject)\n\n\"\"\"\n\(text.prefix(14_000))\n\"\"\""
        let c = try await client.complete(system: system, user: user, schema: Self.newsletterSchema, purpose: "newsletter", maxTokens: 6000)
        struct Wrapper: Decodable { let stories: [NewsletterStory] }
        guard let json = JSON.extractObject(c.text), let w = JSON.decode(Wrapper.self, json) else { throw AIError.badResponse(c.text.truncated(120)) }
        return w.stories.filter { !$0.headline.trimmed.isEmpty }
    }
}
