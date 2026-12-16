import Foundation

/// On-disk image cache under Application Support/Podiatry Pulse/images, with a size cap.
public final class ImageCache: @unchecked Sendable {
    public let directory: URL
    public let faviconDirectory: URL
    public var maxBytes: Int

    public static func defaultDirectory() -> URL {
        Store.defaultURL().deletingLastPathComponent().appendingPathComponent("images", isDirectory: true)
    }

    public init(directory: URL = ImageCache.defaultDirectory(), maxBytes: Int = 400 * 1024 * 1024) {
        self.directory = directory
        self.faviconDirectory = directory.appendingPathComponent("favicons", isDirectory: true)
        self.maxBytes = maxBytes
        try? FileManager.default.createDirectory(at: faviconDirectory, withIntermediateDirectories: true)
    }

    /// Writes image bytes named after the source URL; returns the file path.
    public func store(_ data: Data, for url: String, contentType: String?) throws -> String {
        let ext = Self.fileExtension(contentType: contentType, url: url)
        let file = directory.appendingPathComponent(Hashing.sha256(url).prefix(32) + "." + ext)
        try data.write(to: file, options: .atomic)
        return file.path
    }

    static func fileExtension(contentType: String?, url: String) -> String {
        let t = (contentType ?? "").lowercased()
        if t.contains("png") { return "png" }
        if t.contains("webp") { return "webp" }
        if t.contains("gif") { return "gif" }
        if t.contains("jpeg") || t.contains("jpg") { return "jpg" }
        if t.contains("icon") || t.contains("ico") { return "ico" }
        let path = (URL(string: url)?.path ?? "").lowercased()
        for e in ["png", "webp", "gif", "jpg", "jpeg", "ico"] where path.hasSuffix("." + e) { return e == "jpeg" ? "jpg" : e }
        return "img"
    }

    /// Deletes the least recently used article images until the cache is under 80% of the cap,
    /// plus any file no article references any more. Returns the deleted paths.
    @discardableResult
    public func prune(referenced: Set<String>) -> [String] {
        let fm = FileManager.default
        let keys: [URLResourceKey] = [.fileSizeKey, .contentAccessDateKey, .contentModificationDateKey, .isRegularFileKey]
        guard let files = try? fm.contentsOfDirectory(at: directory, includingPropertiesForKeys: keys) else { return [] }
        // Compare resolved paths (/var vs /private/var), but report deletions as the database spells them.
        func resolved(_ p: String) -> String { URL(fileURLWithPath: p).resolvingSymlinksInPath().path }
        let known = Dictionary(referenced.map { (resolved($0), $0) }, uniquingKeysWith: { a, _ in a })
        var entries: [(url: URL, recorded: String, size: Int, used: Date)] = []
        var deleted: [String] = []
        for f in files {
            guard let v = try? f.resourceValues(forKeys: Set(keys)), v.isRegularFile == true else { continue }
            guard let recorded = known[resolved(f.path)] else {
                try? fm.removeItem(at: f); deleted.append(f.path); continue
            }
            entries.append((f, recorded, v.fileSize ?? 0, v.contentAccessDate ?? v.contentModificationDate ?? .distantPast))
        }
        var total = entries.reduce(0) { $0 + $1.size }
        guard total > maxBytes else { return deleted }
        for e in entries.sorted(by: { $0.used < $1.used }) where total > maxBytes * 8 / 10 {
            try? fm.removeItem(at: e.url)
            deleted.append(e.recorded)
            total -= e.size
        }
        return deleted
    }

    public var totalBytes: Int {
        let files = (try? FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: [.fileSizeKey])) ?? []
        return files.reduce(0) { $0 + ((try? $1.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) }
    }
}

/// Finds and caches lead images for articles: feed media first, else the page's og:image / twitter:image.
public final class ImageFetcher: @unchecked Sendable {
    public let store: Store
    public let http: HTTPClient
    public let cache: ImageCache
    public var maxConcurrent = 4

    public init(store: Store, http: HTTPClient, cache: ImageCache = ImageCache()) {
        self.store = store; self.http = http; self.cache = cache
    }

    /// Processes up to `limit` unchecked articles. Returns how many got an image.
    @discardableResult
    public func processPending(limit: Int = 120) async -> Int {
        let pending = store.articlesNeedingImages(limit: limit)
        guard !pending.isEmpty else { return 0 }
        var found = 0
        await withTaskGroup(of: Bool.self) { group in
            var index = 0
            while index < min(maxConcurrent, pending.count) {
                let a = pending[index]; index += 1
                group.addTask { await self.process(a) }
            }
            while let ok = await group.next() {
                if ok { found += 1 }
                if index < pending.count {
                    let a = pending[index]; index += 1
                    group.addTask { await self.process(a) }
                }
            }
        }
        let deleted = cache.prune(referenced: store.referencedImagePaths())
        store.clearImagePaths(deleted)
        Log.info("Images: \(found) of \(pending.count) article(s) got a picture", source: "images")
        return found
    }

    func process(_ a: Article) async -> Bool {
        var candidates: [String] = []
        if let u = a.imageURL, u.hasPrefix("http") { candidates.append(u) }
        if candidates.isEmpty, Self.shouldReadPage(a), let og = await pageImage(a.url) { candidates.append(og) }
        for c in candidates {
            if let path = await download(c) {
                store.setImage(a.id, url: c, path: path)
                return true
            }
        }
        store.setImage(a.id, url: candidates.first, path: nil)
        return false
    }

    /// Pages worth opening for an og:image. Google News article links are robots-disallowed and only
    /// redirect through JavaScript, and database records (PubMed, FDA, Federal Register) carry only a logo.
    static func shouldReadPage(_ a: Article) -> Bool {
        guard let host = URL(string: a.url)?.host?.lowercased(), a.url.hasPrefix("http") else { return false }
        if a.url.contains("#pulse-change-") { return false }
        let skip = ["news.google.com", "pubmed.ncbi.nlm.nih.gov", "ncbi.nlm.nih.gov", "accessdata.fda.gov", "fda.gov",
                    "federalregister.gov", "congress.gov", "legiscan.com", "reddit.com"]
        if skip.contains(where: { host == $0 || host.hasSuffix("." + $0) }) { return false }
        switch a.kind {
        case .research, .regulation, .pageChange: return false
        default: return true
        }
    }

    static let metaRegex = try! NSRegularExpression(pattern: #"<meta\s[^>]*>"#, options: [.caseInsensitive])

    /// Extracts og:image / twitter:image from page HTML, resolved against the page URL.
    public static func metaImage(in html: String, base: URL?) -> String? {
        let head = String(html.prefix(400_000))
        var og: String?, tw: String?
        for m in metaRegex.matches(in: head, range: NSRange(head.startIndex..., in: head)) {
            guard let r = Range(m.range, in: head) else { continue }
            let tag = String(head[r])
            guard let key = HTMLText.attributeValue(tag, names: ["property"]) ?? HTMLText.attributeValue(tag, names: ["name"]),
                  let content = HTMLText.attributeValue(tag, names: ["content"]), !content.isEmpty else { continue }
            switch key.lowercased() {
            case "og:image", "og:image:url", "og:image:secure_url": if og == nil { og = content }
            case "twitter:image", "twitter:image:src": if tw == nil { tw = content }
            default: break
            }
        }
        guard let raw = og ?? tw else { return nil }
        let resolved = HTMLText.resolve(raw, base: base)
        return resolved.hasPrefix("http") ? resolved : nil
    }

    func pageImage(_ pageURL: String) async -> String? {
        guard let html = try? await http.getString(pageURL, headers: ["Accept": "text/html"], respectRobots: true) else { return nil }
        return Self.metaImage(in: html, base: URL(string: pageURL))
    }

    func download(_ url: String) async -> String? {
        guard let (data, resp) = try? await http.get(url, headers: ["Accept": "image/avif,image/webp,image/png,image/jpeg,image/*;q=0.8"]) else { return nil }
        let type = resp.value(forHTTPHeaderField: "Content-Type")?.lowercased()
        // Real pictures only: no SVG, no tracking pixels, nothing huge.
        if let t = type, !t.hasPrefix("image/") || t.contains("svg") { return nil }
        guard data.count >= 3_000, data.count <= 8 * 1024 * 1024 else { return nil }
        return try? cache.store(data, for: url, contentType: type)
    }
}

/// Fetches and caches site icons per host (apple-touch-icon, then <link rel=icon>, then /favicon.ico).
public actor FaviconStore {
    public static let shared = FaviconStore()
    private let http = HTTPClient()
    private let cache = ImageCache()
    private var inFlight: [String: Task<String?, Never>] = [:]

    /// Path of the cached icon for a host, fetching it on first use. Misses are remembered for a week.
    public func iconPath(for host: String) async -> String? {
        let h = host.lowercased()
        let file = cache.faviconDirectory.appendingPathComponent(h.replacingOccurrences(of: "/", with: "_"))
        let miss = file.appendingPathExtension("none")
        let fm = FileManager.default
        if fm.fileExists(atPath: file.path) { return file.path }
        if let attrs = try? fm.attributesOfItem(atPath: miss.path), let d = attrs[.modificationDate] as? Date,
           Date().timeIntervalSince(d) < 7 * 86_400 { return nil }
        if let t = inFlight[h] { return await t.value }
        let http = self.http
        let task = Task<String?, Never> {
            for candidate in await Self.candidates(host: h, http: http) {
                guard let (data, resp) = try? await http.get(candidate), data.count > 100, data.count < 1_000_000 else { continue }
                let type = resp.value(forHTTPHeaderField: "Content-Type")?.lowercased() ?? ""
                if type.contains("svg") || type.contains("html") { continue }
                if (try? data.write(to: file, options: .atomic)) != nil { return file.path }
            }
            fm.createFile(atPath: miss.path, contents: Data())
            return nil
        }
        inFlight[h] = task
        let result = await task.value
        inFlight[h] = nil
        return result
    }

    static let linkRegex = try! NSRegularExpression(pattern: #"<link\s[^>]*>"#, options: [.caseInsensitive])

    static func candidates(host: String, http: HTTPClient) async -> [String] {
        let base = URL(string: "https://\(host)/")
        var out: [String] = []
        if let html = try? await http.getString("https://\(host)/", headers: ["Accept": "text/html"], respectRobots: true) {
            let head = String(html.prefix(200_000))
            var touch: [String] = [], icons: [String] = []
            for m in linkRegex.matches(in: head, range: NSRange(head.startIndex..., in: head)) {
                guard let r = Range(m.range, in: head) else { continue }
                let tag = String(head[r])
                guard let rel = HTMLText.attributeValue(tag, names: ["rel"])?.lowercased(),
                      let href = HTMLText.attributeValue(tag, names: ["href"]) else { continue }
                let url = HTMLText.resolve(href, base: base)
                guard url.hasPrefix("http"), !url.lowercased().hasSuffix(".svg") else { continue }
                if rel.contains("apple-touch-icon") { touch.append(url) } else if rel.split(separator: " ").contains("icon") { icons.append(url) }
            }
            out = touch + icons
        }
        out.append("https://\(host)/favicon.ico")
        return out
    }
}
