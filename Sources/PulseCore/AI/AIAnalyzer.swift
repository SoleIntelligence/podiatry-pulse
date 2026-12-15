import Foundation

/// Structured AI analysis. All prompts forbid invented facts and require the model to work only from supplied text.
public struct AIAnalyzer: Sendable {
    public let client: AIClient

    public init(client: AIClient) { self.client = client }

    static let groundingRules = """
    Ground rules (mandatory):
    - Use ONLY the source text provided. Never invent facts, numbers, quotations, people, citations, or events.
    - If the text does not support a claim, leave it out or say the information is not in the source.
    - Keep verified facts (stated by the source) separate from commentary, opinion, speculation, or marketing claims.
    - Distinguish clinical evidence (study results) from marketing or promotional claims.
    - Write for a podiatric physician or resident. Be concise and specific.
    """

    static let articleSchema: [String: Any] = [
        "type": "object",
        "additionalProperties": false,
        "required": ["summary", "category", "secondary_categories", "entities", "why_it_matters", "facts", "commentary",
                     "evidence_type", "professional_significance", "clinical_impact", "regulatory_impact"],
        "properties": [
            "summary": ["type": "string", "description": "2-3 sentence neutral summary of what the source reports."],
            "category": ["type": "string", "enum": IntelCategory.allCases.map(\.rawValue)],
            "secondary_categories": ["type": "array", "items": ["type": "string", "enum": IntelCategory.allCases.map(\.rawValue)]],
            "entities": ["type": "array", "items": [
                "type": "object", "additionalProperties": false, "required": ["name", "type"],
                "properties": ["name": ["type": "string"],
                               "type": ["type": "string", "enum": ["organization", "person", "company", "agency", "place", "product"]]],
            ]],
            "why_it_matters": ["type": "string", "description": "Why this matters to podiatrists (AI interpretation). Empty if not relevant."],
            "facts": ["type": "array", "items": ["type": "string"], "description": "Facts explicitly stated in the source."],
            "commentary": ["type": "array", "items": ["type": "string"], "description": "Opinion, speculation or marketing claims in the source, attributed."],
            "evidence_type": ["type": "string", "enum": ["clinical_evidence", "regulatory", "news_report", "opinion", "marketing", "discussion", "announcement"]],
            "professional_significance": ["type": "number", "description": "0-10"],
            "clinical_impact": ["type": "number", "description": "0-10"],
            "regulatory_impact": ["type": "number", "description": "0-10"],
        ],
    ]

    public func analyze(_ a: Article) async throws -> AIAnalysis {
        let system = """
        You are an intelligence analyst for the podiatric medical profession (podiatric medicine and foot & ankle surgery).
        \(Self.groundingRules)
        Respond with JSON matching the provided schema.
        """
        let body = String((a.content.isEmpty ? a.summary : a.content).prefix(9_000))
        let user = """
        Source: \(a.sourceName)
        URL: \(a.url)
        Published: \(a.publishedAt.map { Formatters.ymd.string(from: $0) } ?? "unknown")
        Headline: \(a.title)

        Source text:
        \"\"\"
        \(body)
        \"\"\"
        """
        let c = try await client.complete(system: system, user: user, schema: Self.articleSchema, purpose: "article", maxTokens: 4000)
        guard let json = JSON.extractObject(c.text), let data = json.data(using: .utf8),
              var analysis = try? JSONDecoder().decode(AIAnalysis.self, from: data) else {
            throw AIError.badResponse(c.text.truncated(200))
        }
        analysis.model = client.config.model
        analysis.generatedAt = Date()
        return analysis
    }

    /// Explains a webpage change from the diff only.
    public func explainChange(pageName: String, url: String, added: [String], removed: [String]) async throws -> String {
        let system = """
        You explain changes to professional organisation and government webpages for a podiatric physician.
        \(Self.groundingRules)
        Output 2-5 short bullet points: what changed, and whether it looks substantive (policy, requirement, deadline, fee, eligibility)
        or routine (formatting, dates, navigation). Say plainly when the significance is unclear.
        """
        let user = """
        Page: \(pageName) (\(url))
        Lines removed:
        \(removed.prefix(80).map { "- \($0)" }.joined(separator: "\n"))

        Lines added:
        \(added.prefix(80).map { "+ \($0)" }.joined(separator: "\n"))
        """
        return try await client.complete(system: system, user: user, schema: nil, purpose: "page-change", maxTokens: 1500).text.trimmed
    }

    /// Writes the digest's executive summary from numbered items. Citations [n] are validated by the caller.
    public func digestNarrative(items: [(index: Int, title: String, source: String, summary: String, category: String)],
                                trends: [String]) async throws -> String {
        let system = """
        You are the editor of a weekly intelligence briefing for podiatric physicians, residents and students.
        \(Self.groundingRules)
        Every claim must cite one or more of the numbered items as [n]. Do not cite anything that is not in the list.
        Write in a clear, professional newsletter voice suitable for adaptation into a Substack article.
        Return Markdown with exactly these sections:
        ## Executive summary   (one paragraph, 4-6 sentences)
        ## Issues worth monitoring   (3-6 bullets)
        Do not add other sections.
        """
        let list = items.map { "[\($0.index)] (\($0.category)) \($0.title) — \($0.source). \($0.summary.truncated(400))" }.joined(separator: "\n")
        let user = "This week's items:\n\(list)\n\nDetected emerging topics (by frequency change): \(trends.joined(separator: ", "))"
        return try await client.complete(system: system, user: user, schema: nil, purpose: "digest", maxTokens: 6000).text.trimmed
    }
}
