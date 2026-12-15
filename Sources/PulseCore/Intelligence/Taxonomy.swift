import Foundation

/// Rule-based topic tagging and categorisation. Works offline; AI analysis refines it when enabled.
public enum Taxonomy {
    /// Topic tags with the phrases that trigger them (lower-case, matched case-insensitively).
    public static let topics: [(tag: String, phrases: [String])] = [
        ("Scope of practice", ["scope of practice", "scope-of-practice", "ankle scope", "practice act", "podiatric scope", "expand scope", "amputation authority"]),
        ("Board certification", ["abfas", "abpm", "board certif", "board-certif", "board qualified", "board-qualified", "certification exam", "recertif", "cbpm", "abms"]),
        ("Physician recognition", ["physician recognition", "podiatric physician", "parity", "dpm/md", "md/dpm", "dpm-md", "equal recognition", "physician status", "va podiatr", "va parity", "ehr parity", "help podiatrist act", "help act"]),
        ("Residency & education", ["residency", "residents", "pmsr", "rrabpm", "cpme 320", "cpme 330", "clerkship", "match", "casper", "aacpm", "podiatric medical school", "dpm student", "externship", "fellowship"]),
        ("Compensation", ["salary", "compensation", "rvu", "wrvu", "pay ", "income", "bonus", "paid ", "starting salary"]),
        ("Employment conditions", ["employment", "job offer", "contract", "non-compete", "noncompete", "hiring", "position available", "associate", "burnout", "partnership track"]),
        ("Professional organizations", ["apma", "acfas", "aappm", "asps", "cpme", "aacpm", "abfas", "abpm", "house of delegates", "state association"]),
        ("Interprofessional conflict", ["orthopedic", "orthopaedic", "aofas", "turf", "opposition", "oppose", "md vs", "vs. podiat", "ama "]),
        ("Controversy", ["controversy", "controversial", "backlash", "outrage", "lawsuit", "sued", "investigation", "scandal", "criticism", "resign", "dispute", "fraud", "indicted", "settlement"]),
        ("Reimbursement", ["reimbursement", "payment", "fee schedule", "mpfs", "conversion factor", "pay cut", "medicare payment", "rvu", "payer", "prior authorization"]),
        ("Medicare", ["medicare", "cms ", "cms.", "mac ", "lcd", "local coverage", "ncd", "noridian", "novitas", "palmetto", "cgs", "wps", "first coast", "ngs "]),
        ("CPT & coding", ["cpt", "icd-10", "icd 10", "hcpcs", "modifier", "coding", "e/m", "billing code", "ama cpt"]),
        ("Licensure", ["licensure", "license", "licensing board", "board of podiatric", "board of podiatry", "medical board", "disciplin"]),
        ("Legislation", ["bill ", "legislation", "senate", "house bill", "h.r.", "s. ", "assembly bill", "statute", "legislature", "governor", "signed into law", "act of 20", "hb ", "sb "]),
        ("Private equity", ["private equity", "acquisition", "acquired", "acquires", "merger", "consolidation", "platform practice", "management services organization", "mso", "rollup", "roll-up", "investment firm"]),
        ("FDA & recalls", ["fda", "recall", "510(k)", "510k", "clearance", "class i", "class ii", "warning letter", "pma", "de novo"]),
        ("Implants & devices", ["implant", "arthroplasty", "total ankle", "plate", "screw", "fixation", "bunion system", "lapiplasty", "biologic", "graft", "orthobiologic", "device"]),
        ("Surgical technology", ["minimally invasive", "mis ", "percutaneous", "robotic", "3d print", "3d-print", "arthroscop", "navigation", "patient-specific"]),
        ("AI & digital health", ["artificial intelligence", " ai ", "machine learning", "deep learning", "large language model", "llm", "chatgpt", "digital health", "telehealth", "remote monitoring", "computer vision"]),
        ("Diabetic foot", ["diabetic foot", "dfu", "diabetic ulcer", "charcot", "offloading", "amputation", "limb salvage", "wound care", "pad "]),
        ("Sports medicine", ["sports medicine", "athlete", "running", "achilles", "ankle sprain", "plantar fasciitis"]),
        ("Early weightbearing", ["early weightbearing", "early weight-bearing", "early weight bearing", "immediate weightbearing", "accelerated rehabilitation", "protected weightbearing"]),
        ("Conferences", ["conference", "annual scientific", "meeting", "symposium", "seminar", "webinar", "cme ", "the national", "acfas annual", "registration open", "call for abstracts"]),
        ("Deadlines", ["deadline", "due by", "applications due", "registration closes", "comment period", "comments due", "effective date", "submit by"]),
    ]

    /// Category signals: phrase → weight.
    static let categorySignals: [IntelCategory: [String]] = [
        .politics: ["apma", "house of delegates", "board of trustees", "abfas", "abpm", "cpme", "parity", "physician recognition",
                    "scope of practice", "resolution", "controversy", "election", "president-elect", "advocacy", "aappm", "asps", "opposition"],
        .legislation: ["bill", "legislation", "senate", "congress", "federal register", "cms", "medicare", "rule", "regulation", "proposed rule",
                       "final rule", "statute", "governor", "licensure", "lcd", "fee schedule", "comment period", "h.r.", "law"],
        .conference: ["conference", "annual scientific", "symposium", "seminar", "meeting", "registration", "webinar", "cme", "summit", "call for abstracts"],
        .employment: ["job", "hiring", "position", "salary", "compensation", "employment", "career", "recruit", "contract", "associate wanted", "rvu"],
        .industry: ["fda", "recall", "device", "implant", "acquisition", "private equity", "launch", "510(k)", "company", "stock", "investment",
                    "merger", "partnership", "startup", "technology", "artificial intelligence", "platform", "funding"],
        .research: ["study", "trial", "randomized", "systematic review", "meta-analysis", "cohort", "journal", "pubmed", "doi", "abstract"],
        .organization: ["association", "college", "society", "foundation", "announces", "appointed", "board of directors", "member", "chapter"],
    ]

    public static func tags(for text: String) -> [String] {
        let lower = " " + text.lowercased() + " "
        return topics.filter { t in t.phrases.contains { lower.contains($0) } }.map(\.tag)
    }

    /// Chooses a category from source prior + content signals.
    public static func categorize(text: String, sourceCategory: IntelCategory, hint: IntelCategory?, kind: ArticleKind) -> IntelCategory {
        if let h = hint { return h }
        switch kind {
        case .discussion: return .discussion
        case .research: return .research
        case .job: return .employment
        case .event: return .conference
        case .regulation: return .legislation
        default: break
        }
        let lower = text.lowercased()
        var scores: [IntelCategory: Double] = [sourceCategory: 1.5]
        for (cat, phrases) in categorySignals {
            for p in phrases where lower.contains(p) { scores[cat, default: 0] += 1 }
        }
        // News-aggregator sources (general) defer entirely to content.
        let best = scores.max { $0.value < $1.value }
        guard let b = best, b.value >= 1.5 else { return sourceCategory == .general ? .general : sourceCategory }
        return b.key
    }
}

/// Dictionary + pattern based entity extraction.
public enum EntityExtractor {
    public static let organizations: [(name: String, aliases: [String])] = [
        ("APMA", ["apma", "american podiatric medical association"]),
        ("ACFAS", ["acfas", "american college of foot and ankle surgeons"]),
        ("ABFAS", ["abfas", "american board of foot and ankle surgery"]),
        ("ABPM", ["abpm", "american board of podiatric medicine"]),
        ("AACPM", ["aacpm", "american association of colleges of podiatric medicine"]),
        ("CPME", ["cpme", "council on podiatric medical education"]),
        ("AAPPM", ["aappm", "american academy of podiatric practice management"]),
        ("ASPS", ["american society of podiatric surgeons"]),
        ("ACFAOM", ["acfaom", "american college of foot and ankle orthopedics"]),
        ("AAPSM", ["aapsm", "american academy of podiatric sports medicine"]),
        ("ACPM", ["american college of podiatric medicine"]),
        ("AOFAS", ["aofas", "american orthopaedic foot & ankle society", "american orthopaedic foot and ankle society"]),
        ("AMA", ["american medical association"]),
        ("NBPME", ["nbpme", "national board of podiatric medical examiners"]),
        ("FPMB", ["fpmb", "federation of podiatric medical boards"]),
        ("APMSA", ["apmsa", "american podiatric medical students"]),
        ("CMS", ["centers for medicare", "cms"]),
        ("FDA", ["food and drug administration", "fda"]),
        ("VA", ["veterans affairs", "veterans health administration"]),
        ("WHS", ["wound healing society"]),
        ("IWGDF", ["iwgdf", "international working group on the diabetic foot"]),
    ]

    public static let companies: [String] = [
        "Stryker", "Arthrex", "Zimmer Biomet", "Smith+Nephew", "Smith & Nephew", "Paragon 28", "Treace Medical", "Wright Medical",
        "Enovis", "DJO", "Orthofix", "Acumed", "In2Bones", "CrossRoads Extremity", "Novastep", "Globus Medical", "Medline",
        "Integra LifeSciences", "MiMedx", "Organogenesis", "Vilex", "OrthoPediatrics", "Nextremity", "Restor3d", "Bioventus",
        "Foot & Ankle Specialists of the Mid-Atlantic", "FASMA", "Upperline Health", "Foot & Ankle Specialists", "Podiatry Care Partners",
        "Ankle & Foot Centers of America", "PodiatryCare Partners", "US Foot and Ankle Specialists", "Foot and Ankle Group",
        "Lapiplasty", "Treace", "Paragon28", "Kerecis", "Integra", "Exactech", "Johnson & Johnson", "DePuy Synthes",
    ]

    static let stateNames = ["Alabama", "Alaska", "Arizona", "Arkansas", "California", "Colorado", "Connecticut", "Delaware", "Florida",
        "Georgia", "Hawaii", "Idaho", "Illinois", "Indiana", "Iowa", "Kansas", "Kentucky", "Louisiana", "Maine", "Maryland",
        "Massachusetts", "Michigan", "Minnesota", "Mississippi", "Missouri", "Montana", "Nebraska", "Nevada", "New Hampshire",
        "New Jersey", "New Mexico", "New York", "North Carolina", "North Dakota", "Ohio", "Oklahoma", "Oregon", "Pennsylvania",
        "Rhode Island", "South Carolina", "South Dakota", "Tennessee", "Texas", "Utah", "Vermont", "Virginia", "Washington",
        "West Virginia", "Wisconsin", "Wyoming"]

    /// "Dr. Jane Smith", "Dr Smith", "Jane Smith, DPM", "Jane Q. Smith DPM", "Dr. O'Neil-Barnes"
    static let personPatterns: [NSRegularExpression] = [
        try! NSRegularExpression(pattern: #"\bDr\.?\s+([A-Z][a-zA-Z'\-]+(?:\s+[A-Z]\.)?(?:\s+[A-Z][a-zA-Z'\-]+)?)"#),
        try! NSRegularExpression(pattern: #"\b([A-Z][a-z]+(?:\s+[A-Z]\.)?\s+[A-Z][a-zA-Z'\-]+),?\s+(?:DPM|D\.P\.M\.|MD|M\.D\.|DO|FACFAS|FACFAOM|PhD)\b"#),
    ]
    /// Capitalised words after "Dr." that are not names.
    static let notNames: Set<String> = ["Scholl", "Scholls", "Martens", "Pepper", "Who", "Oz", "Google", "Facebook", "Reddit", "Am", "Is",
                                         "The", "This", "That", "My", "Your", "Our", "Their", "If", "And", "Or", "But", "So", "Not"]

    public static func extract(_ text: String) -> [Entity] {
        var result: [Entity] = []
        var seen = Set<String>()
        let lower = " " + text.lowercased() + " "
        func add(_ name: String, _ type: String) {
            let key = type + ":" + name.lowercased()
            if seen.insert(key).inserted { result.append(Entity(name: name, type: type)) }
        }
        for org in organizations {
            if org.aliases.contains(where: { a in
                // Short acronyms must match as whole words.
                if a.count <= 5 { return lower.range(of: "\\b\(a)\\b", options: .regularExpression) != nil }
                return lower.contains(a)
            }) { add(org.name, org.name == "CMS" || org.name == "FDA" || org.name == "VA" ? "agency" : "organization") }
        }
        for c in companies where text.range(of: c, options: .caseInsensitive) != nil { add(c, "company") }
        for state in stateNames {
            if text.contains(state + " Podiatric") || text.contains(state + " podiatr") || text.contains(state + " legislat")
                || text.contains(state + " Board") || text.contains(state + " House") || text.contains(state + " Senate") {
                add(state, "place")
            }
        }
        for name in personNames(text) { add(name, "person") }
        return result
    }

    /// Detects named individuals (used to flag forum posts that name real people).
    public static func personNames(_ text: String) -> [String] {
        var names: [String] = []
        let ns = text as NSString
        for re in personPatterns {
            for m in re.matches(in: text, range: NSRange(location: 0, length: ns.length)) where m.numberOfRanges > 1 {
                let r = m.range(at: 1)
                guard r.location != NSNotFound else { continue }
                let raw = ns.substring(with: r).trimmed
                var first = raw.split(separator: " ").first.map(String.init) ?? raw
                // "Dr. Scholl's" is a brand: drop a possessive before checking the stop list.
                for suffix in ["'s", "\u{2019}s", "'"] where first.hasSuffix(suffix) {
                    first = String(first.dropLast(suffix.count)); break
                }
                if notNames.contains(first) || raw.count < 3 { continue }
                let display = re === personPatterns[0] ? "Dr. " + raw : raw
                if !names.contains(display) { names.append(display) }
            }
        }
        return names
    }
}
