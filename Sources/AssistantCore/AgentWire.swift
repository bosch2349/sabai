import Foundation

// MARK: - Tool-calling adapters (non-streaming, raw HTTP: Swift has no official SDK)

public enum AgentModels {
    public static func make(_ c: ProviderConfig, model: String, apiKey: String?, task: String,
                            tools: [AgentTool], session: URLSession = .shared) throws -> AgentModel {
        if c.needsKey && (apiKey ?? "").isEmpty { throw LLMError.missingKey(c.name) }
        switch c.format {
        case .anthropic: return AnthropicAgentModel(c, model: model, apiKey: apiKey, task: task, tools: tools, session: session)
        case .openAI: return OpenAIAgentModel(c, model: model, apiKey: apiKey, task: task, tools: tools, session: session)
        default: throw LLMError.unsupported(c.format.rawValue)
        }
    }

    /// Free Gemini API tier: "Used to improve our products: Yes" (ai.google.dev pricing, checked 2026-12-09).
    /// Treated as training on inputs unless the user declares a paid key with SABAI_GEMINI_PAID=1.
    static func trainsOnData(_ c: ProviderConfig) -> Bool {
        let gemini = c.id == "gemini" || (c.baseURL.host ?? "").lowercased().contains("generativelanguage")
        return gemini && ProcessInfo.processInfo.environment["SABAI_GEMINI_PAID"] != "1"
    }

    /// Local means the request really stays on this Mac: a user-declared local connection *and* a loopback host.
    /// (A local template pointed at a remote Base URL, e.g. Ollama's cloud API, is external.)
    static func isLocal(_ c: ProviderConfig, model: String) -> Bool {
        c.isLocal(model: model) && ["localhost", "127.0.0.1", "::1"].contains((c.baseURL.host ?? "").lowercased())
    }

    static func send(_ req: URLRequest, _ session: URLSession) async throws -> [String: Any] {
        let (data, response) = try await session.data(for: req)
        let code = (response as? HTTPURLResponse)?.statusCode ?? 0
        if code == 429 { throw LLMError.rateLimited(retryAfter: (response as? HTTPURLResponse)?.value(forHTTPHeaderField: "retry-after")) }
        guard code == 200, let obj = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
            throw LLMError.http(code, String(data: data, encoding: .utf8) ?? "")
        }
        return obj
    }

    /// Only objects/arrays may be serialized; a bare string or number would raise an uncatchable exception.
    /// Anything else becomes "" so the loop reports a bad-arguments error instead of crashing.
    static func json(_ value: Any?) -> String {
        guard let value, JSONSerialization.isValidJSONObject(value),
              let data = try? JSONSerialization.data(withJSONObject: value) else { return "" }
        return String(data: data, encoding: .utf8) ?? "{}"
    }
}

public final class AnthropicAgentModel: AgentModel {
    let config: ProviderConfig, model: String, apiKey: String?, tools: [AgentTool], session: URLSession
    var messages: [[String: Any]]
    public var isLocal: Bool { AgentModels.isLocal(config, model: model) }
    public var trainsOnData: Bool { false }

    init(_ c: ProviderConfig, model: String, apiKey: String?, task: String, tools: [AgentTool], session: URLSession) {
        config = c; self.model = model; self.apiKey = apiKey; self.tools = tools; self.session = session
        messages = [["role": "user", "content": task]]
    }

    public func next(results: [ToolResult]) async throws -> AgentReply {
        if !results.isEmpty {   // all results of one turn go back in a single user message
            messages.append(["role": "user", "content": results.map {
                ["type": "tool_result", "tool_use_id": $0.callID, "content": $0.content, "is_error": $0.isError] as [String: Any]
            }])
        }
        let obj = try await AgentModels.send(request(), session)
        let stop = obj["stop_reason"] as? String
        if stop == "refusal" || stop == "max_tokens" { throw LLMError.http(200, "모델이 응답을 멈춤: \(stop!)") }
        let content = obj["content"] as? [[String: Any]] ?? []
        messages.append(["role": "assistant", "content": content])   // unchanged, thinking blocks included
        let calls = content.filter { $0["type"] as? String == "tool_use" }.map {
            ToolCall(id: $0["id"] as? String ?? "", name: $0["name"] as? String ?? "", argumentsJSON: AgentModels.json($0["input"]))
        }
        let text = content.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }.joined()
        return calls.isEmpty ? .done(text) : .calls(calls)
    }

    func request() -> URLRequest {
        var body: [String: Any] = [
            "model": model, "max_tokens": 16000, "system": AgentLoop.system, "messages": messages,
            "tools": tools.map { ["name": $0.name, "description": $0.summary, "input_schema": $0.schema] as [String: Any] },
        ]
        let fallbackModels = ["claude-opus-5-5", "claude-sonnet-5-5", "claude-opus-5", "claude-fable-5"]
        let usesFallback = fallbackModels.contains { model.hasPrefix($0) }
        if usesFallback { body["fallbacks"] = "default" }    // server reroutes a safety refusal instead of failing
        var req = HTTP.post(config.baseURL.appendingPathComponent("messages"), body)
        req.setValue(apiKey, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
        if usesFallback { req.setValue("server-side-fallback-2026-07-01", forHTTPHeaderField: "anthropic-beta") }
        return req
    }
}

/// OpenAI-compatible chat/completions with tools: Gemini (OpenAI endpoint), Ollama, LM Studio, OpenAI, xAI.
public final class OpenAIAgentModel: AgentModel {
    let config: ProviderConfig, model: String, apiKey: String?, tools: [AgentTool], session: URLSession
    var messages: [[String: Any]]
    public var isLocal: Bool { AgentModels.isLocal(config, model: model) }
    public var trainsOnData: Bool { AgentModels.trainsOnData(config) }

    init(_ c: ProviderConfig, model: String, apiKey: String?, task: String, tools: [AgentTool], session: URLSession) {
        config = c; self.model = model; self.apiKey = apiKey; self.tools = tools; self.session = session
        messages = [["role": "system", "content": AgentLoop.system], ["role": "user", "content": task]]
    }

    public func next(results: [ToolResult]) async throws -> AgentReply {
        for r in results { messages.append(["role": "tool", "tool_call_id": r.callID, "content": r.content]) }
        let obj = try await AgentModels.send(request(), session)
        let choice = (obj["choices"] as? [[String: Any]])?.first
        if choice?["finish_reason"] as? String == "length" { throw LLMError.http(200, "모델이 응답을 멈춤: length") }
        guard let message = choice?["message"] as? [String: Any] else { throw LLMError.http(200, "응답 형식 오류") }
        messages.append(message)
        let calls = (message["tool_calls"] as? [[String: Any]] ?? []).map { c -> ToolCall in
            let fn = c["function"] as? [String: Any]
            return ToolCall(id: c["id"] as? String ?? "", name: fn?["name"] as? String ?? "", argumentsJSON: fn?["arguments"] as? String ?? "{}")
        }
        return calls.isEmpty ? .done(message["content"] as? String ?? "") : .calls(calls)
    }

    func request() -> URLRequest {
        let toolList = tools.map { ["type": "function", "function": ["name": $0.name, "description": $0.summary, "parameters": $0.schema]] as [String: Any] }
        var req = HTTP.post(config.baseURL.appendingPathComponent("chat/completions"),
                            ["model": model, "messages": messages, "tools": toolList])
        if let key = apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return req
    }
}
