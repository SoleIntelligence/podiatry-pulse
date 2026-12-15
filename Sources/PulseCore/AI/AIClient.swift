import Foundation

public enum AIProviderKind: String, CaseIterable, Codable, Identifiable, Sendable {
    case anthropic, openAICompatible
    public var id: String { rawValue }
    public var title: String {
        switch self {
        case .anthropic: return "Anthropic Claude"
        case .openAICompatible: return "OpenAI-compatible (OpenAI, LM Studio, Ollama…)"
        }
    }
}

/// A selectable model with its per-million-token prices (USD). Prices are editable in Settings.
public struct AIModelOption: Identifiable, Hashable, Sendable {
    public var id: String
    public var label: String
    public var inputPerM: Double
    public var outputPerM: Double

    /// Anthropic list prices as of late 2026 (first-party API).
    public static let anthropic: [AIModelOption] = [
        AIModelOption(id: "claude-opus-5-5", label: "Claude Opus 5.5 — best quality", inputPerM: 4.00, outputPerM: 20.00),
        AIModelOption(id: "claude-sonnet-5-5", label: "Claude Sonnet 5.5 — balanced", inputPerM: 2.00, outputPerM: 10.00),
        AIModelOption(id: "claude-haiku-5-5", label: "Claude Haiku 5.5 — lowest cost", inputPerM: 0.10, outputPerM: 0.50),
    ]
}

public struct AIConfig: Codable, Equatable, Sendable {
    public var enabled = false
    public var provider: AIProviderKind = .anthropic
    public var model = "claude-opus-5-5"
    public var baseURL = "https://api.openai.com/v1"
    public var inputPricePerM = 4.00
    public var outputPricePerM = 20.00
    public var monthlyLimitUSD = 10.0
    public var autoAnalyzeMinScore = 35.0
    public var maxAutoAnalysesPerRefresh = 25
    public var explainPageChanges = true
    public init() {}

    public func estimatedCost(input: Int, output: Int) -> Double {
        Double(input) / 1_000_000 * inputPricePerM + Double(output) / 1_000_000 * outputPricePerM
    }
}

public enum AIError: Error, CustomStringConvertible, Sendable {
    case notConfigured
    case missingKey
    case spendingLimit(Double, Double)
    case api(Int, String)
    case refusal
    case badResponse(String)

    public var description: String {
        switch self {
        case .notConfigured: return "AI analysis is turned off. Enable it in Settings › AI."
        case .missingKey: return "No API key saved for the selected AI provider."
        case .spendingLimit(let spent, let limit): return String(format: "Monthly AI spending limit reached ($%.2f of $%.2f).", spent, limit)
        case .api(let code, let msg): return "AI provider error \(code): \(msg)"
        case .refusal: return "The model declined this request."
        case .badResponse(let m): return "Unexpected AI response: \(m)"
        }
    }
}

/// Provider-agnostic completion client with response caching, usage accounting and a hard monthly limit.
public final class AIClient: @unchecked Sendable {
    public var config: AIConfig
    private let http: HTTPClient
    private let store: Store
    private let secrets: SecretsProvider

    public init(config: AIConfig, http: HTTPClient, store: Store, secrets: SecretsProvider) {
        self.config = config; self.http = http; self.store = store; self.secrets = secrets
    }

    public var isAvailable: Bool {
        config.enabled && !(apiKey ?? "").isEmpty || (config.enabled && config.provider == .openAICompatible && isLocal)
    }

    private var isLocal: Bool { config.baseURL.contains("localhost") || config.baseURL.contains("127.0.0.1") }

    private var apiKey: String? {
        secrets.secret(config.provider == .anthropic ? "ai.anthropic.key" : "ai.openai.key")
    }

    public struct Completion: Sendable {
        public var text: String
        public var cached: Bool
        public var inputTokens: Int
        public var outputTokens: Int
        public var cost: Double
    }

    /// Runs a prompt. Identical (model, prompt, schema) requests are served from the local cache at no cost.
    public func complete(system: String, user: String, schema: [String: Any]?, purpose: String, maxTokens: Int = 2000) async throws -> Completion {
        guard config.enabled else { throw AIError.notConfigured }
        let schemaString = schema.flatMap { try? JSONSerialization.data(withJSONObject: $0, options: [.sortedKeys]) }
            .map { String(decoding: $0, as: UTF8.self) } ?? ""
        let cacheKey = Hashing.sha256([config.provider.rawValue, config.model, system, user, schemaString].joined(separator: "\u{1F}"))
        if let hit = store.cachedAI(key: cacheKey) {
            store.recordUsage(model: config.model, purpose: purpose, input: 0, output: 0, cost: 0, cached: true)
            return Completion(text: hit, cached: true, inputTokens: 0, outputTokens: 0, cost: 0)
        }
        // Spending guard: block when month-to-date + a conservative estimate would exceed the limit.
        let spent = store.usageSummary().monthCost
        let estimate = config.estimatedCost(input: (system.count + user.count) / 3, output: maxTokens / 2)
        if config.monthlyLimitUSD > 0 && spent + estimate > config.monthlyLimitUSD {
            throw AIError.spendingLimit(spent, config.monthlyLimitUSD)
        }
        let result: (String, Int, Int)
        switch config.provider {
        case .anthropic: result = try await anthropic(system: system, user: user, schema: schema, maxTokens: maxTokens)
        case .openAICompatible: result = try await openAI(system: system, user: user, schema: schema, maxTokens: maxTokens)
        }
        let cost = config.estimatedCost(input: result.1, output: result.2)
        store.recordUsage(model: config.model, purpose: purpose, input: result.1, output: result.2, cost: cost, cached: false)
        store.storeAI(key: cacheKey, model: config.model, response: result.0)
        return Completion(text: result.0, cached: false, inputTokens: result.1, outputTokens: result.2, cost: cost)
    }

    // MARK: Anthropic Messages API (raw HTTP; there is no official Swift SDK)

    private func anthropic(system: String, user: String, schema: [String: Any]?, maxTokens: Int) async throws -> (String, Int, Int) {
        guard let key = apiKey, !key.isEmpty else { throw AIError.missingKey }
        var req = URLRequest(url: URL(string: "https://api.anthropic.com/v1/messages")!)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        var outputConfig: [String: Any] = ["effort": "low"]
        if let s = schema { outputConfig["format"] = ["type": "json_schema", "schema": s] }
        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": maxTokens,
            "system": system,
            "messages": [["role": "user", "content": user]],
            "output_config": outputConfig,
        ]
        // Server-side fallback on policy declines for the 5.5 Opus/Sonnet models.
        if config.model == "claude-opus-5-5" || config.model == "claude-sonnet-5-5" {
            body["fallbacks"] = "default"
            req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta")
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await rawSend(req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIError.badResponse("non-JSON") }
        if resp.statusCode >= 300 {
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(resp.statusCode)"
            throw AIError.api(resp.statusCode, msg)
        }
        if (obj["stop_reason"] as? String) == "refusal" { throw AIError.refusal }
        let blocks = obj["content"] as? [[String: Any]] ?? []
        let text = blocks.filter { ($0["type"] as? String) == "text" }.compactMap { $0["text"] as? String }.joined()
        let usage = obj["usage"] as? [String: Any] ?? [:]
        let inTok = (usage["input_tokens"] as? Int ?? 0) + (usage["cache_creation_input_tokens"] as? Int ?? 0) + (usage["cache_read_input_tokens"] as? Int ?? 0)
        return (text, inTok, usage["output_tokens"] as? Int ?? 0)
    }

    // MARK: OpenAI-compatible Chat Completions

    private func openAI(system: String, user: String, schema: [String: Any]?, maxTokens: Int) async throws -> (String, Int, Int) {
        let base = config.baseURL.hasSuffix("/") ? String(config.baseURL.dropLast()) : config.baseURL
        guard let url = URL(string: base + "/chat/completions") else { throw AIError.notConfigured }
        var req = URLRequest(url: url)
        req.httpMethod = "POST"
        req.timeoutInterval = 180
        req.setValue("application/json", forHTTPHeaderField: "content-type")
        if let k = apiKey, !k.isEmpty { req.setValue("Bearer \(k)", forHTTPHeaderField: "Authorization") }
        else if !isLocal { throw AIError.missingKey }
        var body: [String: Any] = [
            "model": config.model,
            "max_tokens": maxTokens,
            "messages": [["role": "system", "content": system], ["role": "user", "content": user]],
        ]
        if let s = schema {
            body["response_format"] = ["type": "json_schema", "json_schema": ["name": "result", "schema": s]]
        }
        req.httpBody = try JSONSerialization.data(withJSONObject: body)
        let (data, resp) = try await rawSend(req)
        guard let obj = try JSONSerialization.jsonObject(with: data) as? [String: Any] else { throw AIError.badResponse("non-JSON") }
        if resp.statusCode >= 300 {
            let msg = ((obj["error"] as? [String: Any])?["message"] as? String) ?? "HTTP \(resp.statusCode)"
            throw AIError.api(resp.statusCode, msg)
        }
        let choice = (obj["choices"] as? [[String: Any]])?.first
        let text = ((choice?["message"] as? [String: Any])?["content"] as? String) ?? ""
        let usage = obj["usage"] as? [String: Any] ?? [:]
        return (text, usage["prompt_tokens"] as? Int ?? 0, usage["completion_tokens"] as? Int ?? 0)
    }

    private func rawSend(_ req: URLRequest) async throws -> (Data, HTTPURLResponse) {
        let (data, resp) = try await URLSession.shared.data(for: req)
        guard let http = resp as? HTTPURLResponse else { throw AIError.badResponse("no HTTP response") }
        return (data, http)
    }

    /// Sends a tiny request to confirm the key, model and endpoint work.
    public func testConnection() async throws -> String {
        let c = try await complete(system: "Reply with exactly: OK", user: "Connection test \(Date().timeIntervalSince1970)",
                                   schema: nil, purpose: "test", maxTokens: 200)
        return c.text.trimmed.isEmpty ? "(empty reply)" : c.text.trimmed
    }
}
