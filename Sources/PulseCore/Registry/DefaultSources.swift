import Foundation

/// The built-in source registry. Every source starts as `untested`; it only becomes `operational`
/// after a real fetch succeeds on the user's machine.
public enum DefaultSources {
    static func gnews(_ query: String) -> String {
        var c = URLComponents(string: "https://news.google.com/rss/search")!
        c.queryItems = [URLQueryItem(name: "q", value: query), URLQueryItem(name: "hl", value: "en-US"),
                        URLQueryItem(name: "gl", value: "US"), URLQueryItem(name: "ceid", value: "US:en")]
        return c.url!.absoluteString
    }

    static func news(_ id: String, _ name: String, query: String, category: IntelCategory, website: String = "", reliability: Double = 0.6,
                     minutes: Int = 180, notes: String = "") -> Source {
        Source(id: id, name: name, website: website, kind: .rss, url: gnews(query), category: category, reliability: reliability,
               refreshMinutes: minutes, notes: notes.isEmpty ? "Google News RSS search: \(query)" : notes, isBuiltin: true)
    }

    static let redditNote = "Reddit blocks anonymous readers, so this stays Restricted until you add Reddit access in Settings › Integrations (an API app, or your personal feed token) and a fetch succeeds."

    /// Built-in sources whose definition changed after release; `Store.upgradeBuiltinSources` rewrites them once per version.
    public static let upgrades: (version: String, ids: [String]) = ("reddit-api-1", ["community.reddit.podiatry", "community.reddit.search"])

    public static let all: [Source] = [
        // MARK: Professional organizations (news coverage via Google News RSS; their sites are tracked by the page monitor)
        news("org.apma", "APMA in the news", query: "\"American Podiatric Medical Association\" OR APMA podiatr", category: .organization, website: "https://www.apma.org", reliability: 0.7),
        news("org.acfas", "ACFAS in the news", query: "\"American College of Foot and Ankle Surgeons\" OR (ACFAS (foot OR ankle OR podiatr))", category: .organization, website: "https://www.acfas.org", reliability: 0.7),
        news("org.boards", "ABFAS / ABPM certification news", query: "\"American Board of Foot and Ankle Surgery\" OR ABFAS OR \"American Board of Podiatric Medicine\"", category: .politics, website: "https://www.abfas.org", reliability: 0.7),
        news("org.education", "AACPM / CPME / podiatric education", query: "\"Council on Podiatric Medical Education\" OR AACPM OR \"podiatric medical school\" OR \"college of podiatric medicine\"", category: .politics, website: "https://www.aacpm.org", reliability: 0.65),
        news("org.aappm-asps", "AAPPM / ASPS / other societies", query: "\"American Academy of Podiatric Practice Management\" OR \"American Society of Podiatric Surgeons\" OR ACFAOM OR AAPSM", category: .organization, reliability: 0.6),
        news("org.state", "State podiatric medical associations", query: "\"podiatric medical association\" -APMA", category: .organization, reliability: 0.6),
        news("org.aofas", "AOFAS (interprofessional watch)", query: "\"American Orthopaedic Foot & Ankle Society\" OR AOFAS", category: .politics, website: "https://www.aofas.org", reliability: 0.65),

        // MARK: Professional news
        news("news.podiatry", "Podiatry headlines", query: "podiatrist OR podiatry OR \"podiatric physician\"", category: .general, reliability: 0.55, minutes: 120),
        news("news.trade", "Podiatry trade press", query: "site:podiatrytoday.com OR site:podiatrym.com OR site:lowerextremityreview.com OR site:hmpgloballearningnetwork.com podiatry", category: .general, reliability: 0.65),
        news("news.scope", "Scope of practice & parity", query: "(podiatry OR podiatrist OR \"podiatric physician\") (\"scope of practice\" OR legislature OR \"practice act\" OR parity)", category: .legislation, reliability: 0.6),

        // MARK: Community discussions
        Source(id: "community.reddit.podiatry", name: "Reddit r/podiatry", website: "https://www.reddit.com/r/podiatry", kind: .reddit,
               url: "https://www.reddit.com/r/podiatry", config: ["subreddit": "podiatry"], category: .discussion, reliability: 0.35,
               refreshMinutes: 60, status: .restricted, notes: redditNote, isBuiltin: true),
        Source(id: "community.reddit.search", name: "Reddit: podiatry mentions", website: "https://www.reddit.com", kind: .reddit,
               url: "https://www.reddit.com/search", config: ["query": "podiatrist OR podiatry OR podiatric"], category: .discussion,
               reliability: 0.3, refreshMinutes: 120, status: .restricted,
               notes: "Site-wide Reddit search (r/medicine, r/Residency, r/premed, etc.). " + redditNote, isBuiltin: true),
        Source(id: "community.sdn", name: "Student Doctor Network — podiatry", website: "https://forums.studentdoctor.net",
               kind: .linkList, url: "https://forums.studentdoctor.net/tags/podiatry/",
               config: ["pathContains": "/threads/", "minTextLength": "12", "itemKind": "discussion"], category: .discussion,
               reliability: 0.35, refreshMinutes: 240,
               notes: "Scrapes thread titles from SDN's public podiatry tag page, honouring robots.txt.", isBuiltin: true),

        // MARK: Government & legislation
        Source(id: "gov.federalregister", name: "Federal Register — podiatry", website: "https://www.federalregister.gov", kind: .federalRegister,
               url: "https://www.federalregister.gov/api/v1/documents.json", config: ["term": "podiatrist OR podiatric OR podiatry"],
               category: .legislation, reliability: 0.95, refreshMinutes: 360, isBuiltin: true),
        Source(id: "gov.federalregister.cms", name: "Federal Register — CMS physician payment", website: "https://www.federalregister.gov", kind: .federalRegister,
               url: "https://www.federalregister.gov/api/v1/documents.json",
               config: ["term": "\"physician fee schedule\" OR \"local coverage determination\" OR \"durable medical equipment\" OR \"therapeutic shoes\"",
                        "agency": "centers-for-medicare-medicaid-services"],
               category: .legislation, reliability: 0.95, refreshMinutes: 360, isBuiltin: true),
        Source(id: "gov.congress", name: "Congress.gov — relevant bills", website: "https://www.congress.gov", kind: .congress,
               url: "https://api.congress.gov/v3/bill", config: [:], category: .legislation, reliability: 0.95, refreshMinutes: 720,
               notes: "Uses api.data.gov DEMO_KEY until you add a free key in Settings › Integrations.", isBuiltin: true),
        Source(id: "gov.legiscan", name: "State legislation (LegiScan)", website: "https://legiscan.com", kind: .legiscan,
               url: "https://api.legiscan.com/", config: ["query": "podiatr*", "state": "ALL"], category: .legislation, reliability: 0.9,
               refreshMinutes: 720, enabled: false, notes: "Requires a free LegiScan API key. Enable after adding the key.", isBuiltin: true),
        news("gov.cms.news", "CMS & Medicare policy news", query: "CMS Medicare \"physician fee schedule\" OR \"conversion factor\" OR podiatry Medicare", category: .legislation, reliability: 0.6),
        news("gov.mac", "Medicare contractors (MAC) foot care", query: "\"local coverage determination\" (foot OR podiatry OR \"skin substitute\" OR \"wound care\")", category: .legislation, reliability: 0.6),
        news("gov.coding", "CPT & coding developments", query: "CPT codes 2027 podiatry OR \"foot and ankle\" coding OR \"E/M\" podiatry", category: .legislation, reliability: 0.55),

        // MARK: Industry & technology
        Source(id: "industry.fda.recalls", name: "FDA device recalls (foot & ankle)", website: "https://open.fda.gov", kind: .openFDA,
               url: "https://api.fda.gov/device/recall.json", config: ["endpoint": "device/recall"], category: .industry, reliability: 0.95,
               refreshMinutes: 720, isBuiltin: true),
        Source(id: "industry.fda.510k", name: "FDA 510(k) clearances (foot & ankle)", website: "https://open.fda.gov", kind: .openFDA,
               url: "https://api.fda.gov/device/510k.json",
               config: ["endpoint": "device/510k", "search": "device_name:(ankle OR foot OR toe OR hallux OR bunion OR metatarsal OR calcaneal)"],
               category: .industry, reliability: 0.95, refreshMinutes: 720, isBuiltin: true),
        news("industry.pe", "Private equity & consolidation", query: "podiatry \"private equity\" OR \"podiatry practice\" acquisition OR \"foot and ankle\" practice acquired", category: .industry, reliability: 0.55),
        news("industry.devices", "Foot & ankle devices and implants", query: "\"total ankle\" OR \"bunion\" implant OR \"foot and ankle\" device launch OR Paragon 28 OR Treace", category: .industry, reliability: 0.55),
        news("industry.ai", "AI in podiatry & foot care", query: "\"artificial intelligence\" podiatry OR \"diabetic foot\" AI OR \"foot ulcer\" machine learning", category: .industry, reliability: 0.55),

        // MARK: Employment & conferences
        news("jobs.podiatry", "Podiatry employment news", query: "podiatrist hiring OR podiatrist salary OR \"podiatry residency\" OR podiatrist shortage", category: .employment, reliability: 0.5),
        news("jobs.indiana", "Indiana podiatry", query: "Indiana podiatrist OR Indiana podiatry", category: .employment, reliability: 0.5),
        news("events.conferences", "Podiatry conferences & meetings", query: "(podiatry OR podiatric OR podiatrist) (conference OR meeting OR seminar OR symposium) when:180d", category: .conference, reliability: 0.55, minutes: 720),

        // MARK: Research (PubMed E-utilities)
        Source(id: "research.journals", name: "Foot & ankle journals (PubMed)", website: "https://pubmed.ncbi.nlm.nih.gov", kind: .pubmed,
               url: "pubmed",
               config: ["term": "\"J Foot Ankle Surg\"[ta] OR \"J Am Podiatr Med Assoc\"[ta] OR \"Foot Ankle Int\"[ta] OR \"Foot Ankle Surg\"[ta] OR \"J Foot Ankle Res\"[ta] OR \"Foot Ankle Orthop\"[ta] OR \"Clin Podiatr Med Surg\"[ta] OR \"Foot Ankle Clin\"[ta]",
                        "days": "10", "max": "80"],
               category: .research, reliability: 0.9, refreshMinutes: 720, isBuiltin: true),
        Source(id: "research.podiatry", name: "Podiatry research (PubMed)", website: "https://pubmed.ncbi.nlm.nih.gov", kind: .pubmed,
               url: "pubmed", config: ["term": "podiatr*[tiab] OR \"foot and ankle surgery\"[tiab]", "days": "14", "max": "60"],
               category: .research, reliability: 0.9, refreshMinutes: 720, isBuiltin: true),
        Source(id: "research.dfu", name: "Diabetic foot trials & reviews (PubMed)", website: "https://pubmed.ncbi.nlm.nih.gov", kind: .pubmed,
               url: "pubmed",
               config: ["term": "\"diabetic foot\"[mh] AND (randomized controlled trial[pt] OR systematic review[pt] OR meta-analysis[pt])", "days": "30", "max": "40"],
               category: .research, reliability: 0.9, refreshMinutes: 1440, isBuiltin: true),

        // MARK: Email newsletters
        Source(id: "email.newsletters", name: "Email newsletters (Podiatric Medical News, PM Pulse)", website: "https://mail.google.com", kind: .email,
               url: "imap://imap.gmail.com",
               config: ["senders": "bblock@podiatricnews.com, pmpulse.podiatrymanagement.com", "host": "imap.gmail.com", "trashAfterImport": "1", "days": "21"],
               category: .general, reliability: 0.7, refreshMinutes: 180, enabled: false,
               notes: "Imports newsletter issues from Gmail over IMAP, then moves each processed email to Trash. Add your Gmail address and an app password in Settings › Integrations, then enable. Add more senders (e.g. The Footnotes' LinkedIn sender) in the source editor.",
               isBuiltin: true),
    ]

    public static let pages: [MonitoredPage] = [
        MonitoredPage(name: "APMA — News", url: "https://www.apma.org/News/", organization: "APMA", category: .organization),
        // The /advocacy hub is only a menu, and Federal Advocacy and Position Statements are members-only.
        MonitoredPage(name: "APMA — Advocacy victories", url: "https://www.apma.org/advocacy/advocacy-policy/recent-advocacy-victories/", organization: "APMA", category: .politics),
        MonitoredPage(name: "ACFAS — News", url: "https://www.acfas.org/professional-resources/latest-news", organization: "ACFAS", category: .organization),
        MonitoredPage(name: "ABFAS — Home", url: "https://www.abfas.org/", organization: "ABFAS", category: .politics, intervalMinutes: 1440),
        MonitoredPage(name: "ABPM — Home", url: "https://www.abpm.org/", organization: "ABPM", category: .politics, intervalMinutes: 1440),
        MonitoredPage(name: "CPME — Home", url: "https://www.cpme.org/", organization: "CPME", category: .politics, intervalMinutes: 1440),
        MonitoredPage(name: "AACPM — Home", url: "https://www.aacpm.org/", organization: "AACPM", category: .organization, intervalMinutes: 1440),
        MonitoredPage(name: "AAPPM — Home", url: "https://www.aappm.org/", organization: "AAPPM", category: .organization, intervalMinutes: 1440),
        MonitoredPage(name: "Indiana Board of Podiatric Medicine", url: "https://www.in.gov/pla/professions/podiatric-medicine-home/podiatric-medicine-board/",
                      organization: "Indiana PLA", category: .legislation, intervalMinutes: 1440),
        MonitoredPage(name: "CMS — Physician Fee Schedule", url: "https://www.cms.gov/medicare/payment/fee-schedules/physician",
                      organization: "CMS", category: .legislation, intervalMinutes: 1440),
    ]

    public static let watchlists: [Watchlist] = [
        Watchlist(name: "Podiatric physician recognition", keywords: ["physician recognition", "parity", "podiatric physician", "help podiatrists act", "va podiatr"], isBuiltin: true),
        Watchlist(name: "Scope of practice", keywords: ["scope of practice", "scope-of-practice", "practice act", "ankle scope"], isBuiltin: true),
        Watchlist(name: "ABFAS certification", keywords: ["abfas", "board certification", "board qualified", "case log"], organizations: ["ABFAS"], isBuiltin: true),
        Watchlist(name: "APMA advocacy", keywords: ["apma+advocacy", "apma+legislation", "apma+congress", "apma+cms"], organizations: [], isBuiltin: true),
        Watchlist(name: "Early weightbearing", keywords: ["early weightbearing", "early weight-bearing", "early weight bearing", "immediate weightbearing"], isBuiltin: true),
        Watchlist(name: "Foot and ankle surgery", keywords: ["foot and ankle surgery", "bunionectomy", "arthrodesis", "total ankle", "lapidus", "hallux valgus"], minScore: 30, isBuiltin: true),
        Watchlist(name: "Artificial intelligence in podiatry", keywords: ["artificial intelligence", "machine learning", "deep learning", "large language model", "chatgpt", "llm"], categories: [], isBuiltin: true),
        Watchlist(name: "Podiatric residency education", keywords: ["podiatric residency", "pmsr", "rrabpm", "cpme 320", "residency program", "residency match", "podiatry resident"], isBuiltin: true),
        Watchlist(name: "Private equity in podiatry", keywords: ["private equity", "acquisition+podiatr", "acquired+podiatr", "management services organization"], isBuiltin: true),
        Watchlist(name: "Indiana podiatry employment", keywords: ["indiana+podiatr", "indianapolis+podiatr"], isBuiltin: true),
        Watchlist(name: "Medicare reimbursement", keywords: ["medicare+reimburse", "physician fee schedule", "conversion factor", "medicare payment", "lcd+foot"], isBuiltin: true),
    ]
}
