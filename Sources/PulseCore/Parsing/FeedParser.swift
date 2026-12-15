import Foundation

public enum DateParsing {
    private static let formats = [
        "EEE, dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm:ss zzz", "EEE, d MMM yyyy HH:mm:ss Z",
        "EEE, d MMM yyyy HH:mm:ss zzz", "dd MMM yyyy HH:mm:ss Z", "EEE, dd MMM yyyy HH:mm Z", "EEE, dd MMM yyyy",
        "yyyy-MM-dd'T'HH:mm:ssZZZZZ", "yyyy-MM-dd'T'HH:mm:ss.SSSZZZZZ", "yyyy-MM-dd'T'HH:mm:ss'Z'",
        "yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd HH:mm:ss", "yyyy-MM-dd", "yyyy/MM/dd", "MM/dd/yyyy",
        "MMMM d, yyyy", "MMM d, yyyy", "yyyy MMM d", "yyyy MMM", "yyyy",
    ]

    private static let formatters: [DateFormatter] = formats.map {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.timeZone = TimeZone(secondsFromGMT: 0)
        f.dateFormat = $0
        return f
    }
    private static let lock = NSLock()

    public static func parse(_ raw: String?) -> Date? {
        guard var s = raw?.trimmed, !s.isEmpty else { return nil }
        // Normalise some common oddities.
        s = s.replacingOccurrences(of: "  ", with: " ")
        if let iso = ISO8601DateFormatter().date(from: s) { return sanity(iso) }
        lock.lock(); defer { lock.unlock() }
        for f in formatters {
            if let d = f.date(from: s) { return sanity(d) }
        }
        return nil
    }

    /// Rejects obviously wrong dates (far future, before 1990).
    static func sanity(_ d: Date) -> Date? {
        if d > Date().addingTimeInterval(2 * 86_400) { return nil }
        if d < Date(timeIntervalSince1970: 631_152_000) { return nil }
        return d
    }
}

/// RSS 2.0 / RSS 1.0 (RDF) / Atom parser built on Foundation's XMLParser.
public final class FeedParser: NSObject, XMLParserDelegate {
    public struct Entry: Sendable {
        public var title = ""
        public var link = ""
        public var summary = ""
        public var content = ""
        public var author: String?
        public var published: Date?
        public var guid: String?
    }

    public private(set) var feedTitle = ""
    public private(set) var entries: [Entry] = []

    private var current: Entry?
    private var text = ""
    private var stack: [String] = []
    private var rawDate: String?

    public static func parse(_ data: Data) throws -> (title: String, entries: [Entry]) {
        let p = FeedParser()
        let parser = XMLParser(data: data)
        parser.delegate = p
        parser.shouldResolveExternalEntities = false
        if !parser.parse() && p.entries.isEmpty {
            throw FetchError.parse(parser.parserError?.localizedDescription ?? "Not a valid RSS/Atom feed")
        }
        return (p.feedTitle, p.entries)
    }

    public func parser(_ parser: XMLParser, didStartElement elementName: String, namespaceURI: String?,
                       qualifiedName qName: String?, attributes attributeDict: [String: String] = [:]) {
        let name = elementName.lowercased()
        stack.append(name)
        text = ""
        if name == "item" || name == "entry" {
            current = Entry()
            rawDate = nil
        }
        if name == "link", current != nil {
            // Atom: <link rel="alternate" href="..."/>
            if let href = attributeDict["href"] {
                let rel = attributeDict["rel"] ?? "alternate"
                if rel == "alternate" || current?.link.isEmpty == true { current?.link = href }
            }
        }
    }

    public func parser(_ parser: XMLParser, foundCharacters string: String) {
        text += string
    }

    public func parser(_ parser: XMLParser, foundCDATA CDATABlock: Data) {
        text += String(decoding: CDATABlock, as: UTF8.self)
    }

    public func parser(_ parser: XMLParser, didEndElement elementName: String, namespaceURI: String?, qualifiedName qName: String?) {
        let name = elementName.lowercased()
        defer { if !stack.isEmpty { stack.removeLast() } }
        let value = text.trimmed
        if current == nil {
            if name == "title" && feedTitle.isEmpty { feedTitle = HTMLText.decodeEntities(value) }
            return
        }
        switch name {
        case "title":
            if stack.count >= 2, ["item", "entry"].contains(stack[stack.count - 2]) {
                current?.title = HTMLText.plain(value, limit: 400)
            }
        case "link":
            if !value.isEmpty && (current?.link.isEmpty ?? true) { current?.link = value }
        case "description", "summary", "subtitle":
            if current?.summary.isEmpty ?? true { current?.summary = value }
        case "content:encoded", "content", "encoded":
            current?.content = value
        case "pubdate", "published", "dc:date", "date", "updated", "issued", "a10:updated":
            if rawDate == nil || name == "pubdate" || name == "published" { rawDate = value }
        case "author", "dc:creator", "creator", "name":
            if current?.author == nil, !value.isEmpty { current?.author = HTMLText.plain(value, limit: 120) }
        case "guid", "id":
            current?.guid = value
        case "item", "entry":
            if var e = current {
                e.published = DateParsing.parse(rawDate)
                if e.link.isEmpty, let g = e.guid, g.hasPrefix("http") { e.link = g }
                if !e.title.isEmpty || !e.link.isEmpty { entries.append(e) }
            }
            current = nil
        default:
            break
        }
        text = ""
    }
}
