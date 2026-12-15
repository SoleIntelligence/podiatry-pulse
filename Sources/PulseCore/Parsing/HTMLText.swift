import Foundation

/// Tolerant HTML → text conversion without WebKit, suitable for background threads.
public enum HTMLText {
    /// Tags whose entire contents are dropped.
    static let dropContentTags: Set<String> = ["script", "style", "noscript", "template", "svg", "iframe", "canvas", "head", "select"]
    /// Structural boilerplate dropped when `stripBoilerplate` is on.
    static let boilerplateTags: Set<String> = ["nav", "header", "footer", "aside", "form"]
    static let blockTags: Set<String> = ["p", "div", "br", "li", "ul", "ol", "h1", "h2", "h3", "h4", "h5", "h6", "tr", "table",
                                         "section", "article", "blockquote", "pre", "hr", "dd", "dt", "dl", "main", "td", "th",
                                         "figure", "figcaption", "address"]
    static let voidTags: Set<String> = ["br", "hr", "img", "input", "meta", "link", "area", "base", "col", "embed", "source", "track", "wbr"]
    /// class/id/role words that usually mark chrome rather than content.
    static let boilerplateWords: Set<String> = ["nav", "navbar", "menu", "breadcrumb", "breadcrumbs", "cookie", "cookies", "consent",
                                                "banner", "advert", "ad", "ads", "sponsor", "social", "share", "footer", "header",
                                                "sidebar", "newsletter-signup", "skip-link", "carousel", "slider", "modal", "popup"]
    /// Component prefixes whose "header"/"footer" parts hold real content (an accordion or card title).
    static let contentComponentPrefixes = ["card-", "accordion-", "panel-", "entry-", "article-", "post-", "news-", "item-", "media-"]

    /// True when a class/id/role value marks page chrome. Matches whole tokens, or a keyword at the start or end of a
    /// hyphenated token ("site-footer", "nav-main"), so a layout wrapper such as "layout-2col-sidebar-left" is kept.
    static func isBoilerplate(_ attrs: String) -> Bool {
        for raw in attrs.lowercased().split(whereSeparator: { $0.isWhitespace }) {
            let token = String(raw)
            if boilerplateWords.contains(token) { return true }
            if contentComponentPrefixes.contains(where: { token.hasPrefix($0) }) { continue }
            for word in boilerplateWords where token.hasPrefix(word + "-") || token.hasPrefix(word + "_")
                || token.hasSuffix("-" + word) || token.hasSuffix("_" + word) {
                return true
            }
        }
        return false
    }

    public struct Link: Hashable, Sendable {
        public var href: String
        public var text: String
    }

    public static func text(from html: String, stripBoilerplate: Bool = false) -> String {
        render(html, stripBoilerplate: stripBoilerplate).text
    }

    /// Lines of visible text, one per block element.
    public static func lines(from html: String, stripBoilerplate: Bool = true) -> [String] {
        render(html, stripBoilerplate: stripBoilerplate).text
            .components(separatedBy: "\n").map { $0.collapsedWhitespace }.filter { !$0.isEmpty }
    }

    public static func links(from html: String, baseURL: URL?, stripBoilerplate: Bool = true) -> [Link] {
        render(html, stripBoilerplate: stripBoilerplate, base: baseURL).links
    }

    /// Plain-text summary from an HTML fragment (RSS descriptions etc.).
    public static func plain(_ fragment: String, limit: Int = 600) -> String {
        guard fragment.contains("<") || fragment.contains("&") else { return fragment.collapsedWhitespace.truncated(limit) }
        return text(from: fragment).collapsedWhitespace.truncated(limit)
    }

    private struct Rendered { var text: String; var links: [Link] }

    private static func render(_ html: String, stripBoilerplate: Bool, base: URL? = nil) -> Rendered {
        var out = ""
        out.reserveCapacity(html.count / 3)
        var links: [Link] = []
        var skipStack: [String] = []   // tag names currently being skipped
        var linkHref: String?
        var linkText = ""
        var i = html.startIndex
        let end = html.endIndex

        func appendText(_ s: String) {
            guard skipStack.isEmpty else { return }
            let decoded = decodeEntities(s)
            out += decoded
            if linkHref != nil { linkText += decoded }
        }

        while i < end {
            guard let lt = html[i...].firstIndex(of: "<") else {
                appendText(String(html[i...]))
                break
            }
            if lt > i { appendText(String(html[i..<lt])) }
            // Comments
            if html[lt...].hasPrefix("<!--") {
                if let close = html.range(of: "-->", range: lt..<end) { i = close.upperBound } else { i = end }
                continue
            }
            guard let gt = html[lt...].firstIndex(of: ">") else { appendText(String(html[lt...])); break }
            let rawTag = html[html.index(after: lt)..<gt]
            i = html.index(after: gt)
            if rawTag.hasPrefix("!") || rawTag.hasPrefix("?") { continue }
            let isClosing = rawTag.hasPrefix("/")
            let body = isClosing ? rawTag.dropFirst() : rawTag
            let name = body.prefix { !$0.isWhitespace && $0 != "/" && $0 != ">" }.lowercased()
            guard !name.isEmpty else { continue }
            let selfClosing = rawTag.hasSuffix("/") || voidTags.contains(name)

            if isClosing {
                if let top = skipStack.last, top == name { skipStack.removeLast(); continue }
                if !skipStack.isEmpty { continue }
                if name == "a", let href = linkHref {
                    let t = linkText.collapsedWhitespace
                    if !t.isEmpty { links.append(Link(href: href, text: t)) }
                    linkHref = nil; linkText = ""
                }
                if blockTags.contains(name) { out += "\n" }
                continue
            }

            // Opening tag
            if !skipStack.isEmpty {
                // Nested same-name tag inside a skipped region keeps depth balanced.
                if !selfClosing && skipStack.last == name { skipStack.append(name) }
                continue
            }
            var shouldSkip = dropContentTags.contains(name)
            if stripBoilerplate && !shouldSkip {
                if boilerplateTags.contains(name) { shouldSkip = true }
                else if let attrs = attributeValue(String(body), names: ["class", "id", "role"]),
                        isBoilerplate(attrs),
                        ["div", "section", "ul", "span", "aside", "p"].contains(name) {
                    shouldSkip = true
                }
            }
            if shouldSkip && !selfClosing { skipStack.append(name); continue }
            if name == "a", let href = attributeValue(String(body), names: ["href"]) {
                linkHref = resolve(href, base: base)
                linkText = ""
            }
            if blockTags.contains(name) { out += "\n" }
            if name == "img", let alt = attributeValue(String(body), names: ["alt"]), !alt.isEmpty { /* alt text intentionally ignored */ }
        }
        // Normalise whitespace per line.
        let lines = out.components(separatedBy: "\n").map { $0.collapsedWhitespace }
        var compact: [String] = []
        for l in lines where !(l.isEmpty && (compact.last?.isEmpty ?? true)) { compact.append(l) }
        return Rendered(text: compact.joined(separator: "\n").trimmed, links: links)
    }

    static func attributeValue(_ tagBody: String, names: [String]) -> String? {
        var values: [String] = []
        for n in names {
            let pattern = "(?i)\\b\(n)\\s*=\\s*(\"([^\"]*)\"|'([^']*)'|([^\\s>]+))"
            guard let re = try? NSRegularExpression(pattern: pattern),
                  let m = re.firstMatch(in: tagBody, range: NSRange(tagBody.startIndex..., in: tagBody)) else { continue }
            for g in 2...4 {
                if let r = Range(m.range(at: g), in: tagBody) { values.append(String(tagBody[r])); break }
            }
        }
        return values.isEmpty ? nil : values.joined(separator: " ")
    }

    static func resolve(_ href: String, base: URL?) -> String {
        let h = decodeEntities(href).trimmed
        if h.hasPrefix("http://") || h.hasPrefix("https://") { return h }
        if let b = base, let u = URL(string: h, relativeTo: b) { return u.absoluteURL.absoluteString }
        return h
    }

    static let namedEntities: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": " ", "ndash": "–", "mdash": "—",
        "lsquo": "‘", "rsquo": "’", "ldquo": "“", "rdquo": "”", "hellip": "…", "copy": "©", "reg": "®", "trade": "™",
        "bull": "•", "middot": "·", "deg": "°", "eacute": "é", "egrave": "è", "aacute": "á", "iacute": "í", "oacute": "ó",
        "uacute": "ú", "ntilde": "ñ", "uuml": "ü", "ouml": "ö", "auml": "ä", "ccedil": "ç", "times": "×", "frac12": "½",
        "sect": "§", "para": "¶", "laquo": "«", "raquo": "»", "rarr": "→", "larr": "←", "shy": "", "zwnj": "", "zwj": "",
    ]

    public static func decodeEntities(_ s: String) -> String {
        guard s.contains("&") else { return s }
        var result = ""
        result.reserveCapacity(s.count)
        var i = s.startIndex
        while i < s.endIndex {
            let ch = s[i]
            if ch == "&", let semi = s[i...].prefix(12).firstIndex(of: ";") {
                let entity = s[s.index(after: i)..<semi]
                var replacement: String?
                if entity.hasPrefix("#x") || entity.hasPrefix("#X") {
                    if let v = UInt32(entity.dropFirst(2), radix: 16), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else if entity.hasPrefix("#") {
                    if let v = UInt32(entity.dropFirst()), let u = Unicode.Scalar(v) { replacement = String(Character(u)) }
                } else {
                    replacement = namedEntities[String(entity)]
                }
                if let r = replacement {
                    result += r
                    i = s.index(after: semi)
                    continue
                }
            }
            result.append(ch)
            i = s.index(after: i)
        }
        return result
    }

    /// Extracts <title> or og:title.
    public static func pageTitle(_ html: String) -> String? {
        if let r = html.range(of: "<title[^>]*>([\\s\\S]*?)</title>", options: [.regularExpression, .caseInsensitive]) {
            let inner = html[r].replacingOccurrences(of: "<[^>]+>", with: "", options: .regularExpression)
            let t = decodeEntities(inner).collapsedWhitespace
            if !t.isEmpty { return t }
        }
        return nil
    }

    /// Extracts meta description / og:description.
    public static func metaDescription(_ html: String) -> String? {
        let pattern = #"<meta[^>]+(?:name|property)\s*=\s*["'](?:description|og:description)["'][^>]*>"#
        guard let r = html.range(of: pattern, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return attributeValue(String(html[r]), names: ["content"]).map(decodeEntities)
    }
}
