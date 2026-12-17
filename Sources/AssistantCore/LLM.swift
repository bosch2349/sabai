import Foundation

// MARK: - Connectors (BYOLLM)
//
// The app ships no LLM. It ships *connectors*: ways to talk to an LLM endpoint. A user-created
// `ProviderConfig` (a "connection") = connector kind + Base URL + optional API key + model IDs.
// New LLM families are added by registering another `LLMConnector`.

public struct WireFormat: RawRepresentable, Codable, Hashable {
    public let rawValue: String
    public init(rawValue: String) { self.rawValue = rawValue }
    public static let openAI = WireFormat(rawValue: "openAI")          // OpenAI-compatible chat/completions
    public static let anthropic = WireFormat(rawValue: "anthropic")    // Anthropic Messages API
}

public protocol LLMConnector {
    var kind: WireFormat { get }
    var displayName: String { get }
    func chatRequest(_ c: ProviderConfig, model: String, messages: [ChatMessage], apiKey: String?,
                     maxTokens: Int, stream: Bool) throws -> URLRequest
    func parseStreamLine(_ line: String) -> StreamEvent?
    func parseResponse(_ data: Data) -> [StreamEvent]
    func modelsRequest(_ c: ProviderConfig, apiKey: String?) -> URLRequest
    func parseModels(_ data: Data) -> [String]
}

public enum ConnectorRegistry {
    private static var connectors: [WireFormat: LLMConnector] = [:]
    private static let lock = NSLock()

    public static func register(_ c: LLMConnector) { lock.lock(); connectors[c.kind] = c; lock.unlock() }

    public static func connector(for kind: WireFormat) -> LLMConnector? {
        lock.lock(); defer { lock.unlock() }
        if connectors.isEmpty {
            let builtIn: [LLMConnector] = [OpenAICompatibleConnector(), AnthropicConnector()]
            for c in builtIn { connectors[c.kind] = c }
        }
        return connectors[kind]
    }

    public static var all: [LLMConnector] {
        _ = connector(for: .openAI)
        lock.lock(); defer { lock.unlock() }
        return connectors.values.sorted { $0.displayName < $1.displayName }
    }
}

/// A user's connection to one LLM endpoint.
public struct ProviderConfig: Codable, Hashable, Identifiable {
    public var id: String
    public var name: String
    public var format: WireFormat
    public var baseURL: URL
    public var needsKey: Bool
    public var isLocal: Bool                 // user-declared: "my device / my network"
    public var defaultModel: String
    public var streamUsage: Bool
    public var maxTokensField: String        // "max_tokens" or "max_completion_tokens"

    public init(id: String, name: String, format: WireFormat, baseURL: URL, needsKey: Bool, isLocal: Bool,
                defaultModel: String = "", streamUsage: Bool = false, maxTokensField: String = "max_tokens") {
        self.id = id; self.name = name; self.format = format; self.baseURL = baseURL; self.needsKey = needsKey
        self.isLocal = isLocal; self.defaultModel = defaultModel; self.streamUsage = streamUsage
        self.maxTokensField = maxTokensField
    }

    /// Ollama "-cloud" models are proxied to a remote service even via localhost: never treat as local.
    public func isLocal(model: String) -> Bool { isLocal && !model.lowercased().contains("cloud") }

    /// Templates offered in "연결 추가". Nothing is connected until the user adds one. Endpoints only, no model IDs.
    public static let templates: [ProviderConfig] = [
        .init(id: "openai", name: "OpenAI", format: .openAI, baseURL: URL(string: "https://api.openai.com/v1")!,
              needsKey: true, isLocal: false, streamUsage: true, maxTokensField: "max_completion_tokens"),
        .init(id: "anthropic", name: "Anthropic", format: .anthropic, baseURL: URL(string: "https://api.anthropic.com/v1")!,
              needsKey: true, isLocal: false),
        .init(id: "gemini", name: "Google Gemini (OpenAI 호환)", format: .openAI,
              baseURL: URL(string: "https://generativelanguage.googleapis.com/v1beta/openai")!, needsKey: true, isLocal: false),
        .init(id: "xai", name: "xAI", format: .openAI, baseURL: URL(string: "https://api.x.ai/v1")!,
              needsKey: true, isLocal: false, streamUsage: true),
        .init(id: "ollama", name: "Ollama", format: .openAI, baseURL: URL(string: "http://localhost:11434/v1")!,
              needsKey: false, isLocal: true),
        .init(id: "lmstudio", name: "LM Studio", format: .openAI, baseURL: URL(string: "http://localhost:1234/v1")!,
              needsKey: false, isLocal: true),
        .init(id: "custom", name: "직접 입력 (OpenAI 호환)", format: .openAI, baseURL: URL(string: "https://")!,
              needsKey: false, isLocal: false),
    ]
}

/// What a model can do. Unknown capabilities default to the safe side.
public struct ModelCapabilities: Codable, Hashable {
    public var vision = false
    public var streaming = true
    public var contextTokens = 8192
    public var maxOutputTokens = 2048
    public init(vision: Bool = false, streaming: Bool = true, contextTokens: Int = 8192, maxOutputTokens: Int = 2048) {
        self.vision = vision; self.streaming = streaming; self.contextTokens = contextTokens; self.maxOutputTokens = maxOutputTokens
    }
}

public struct ChatMessage: Codable, Hashable {
    public enum Role: String, Codable { case system, user, assistant }
    public var role: Role
    public var text: String
    public var imagePNG: Data?
    public init(role: Role, text: String, imagePNG: Data? = nil) {
        self.role = role; self.text = text; self.imagePNG = imagePNG
    }
}

public enum StreamEvent: Equatable {
    case text(String)
    case usage(input: Int?, output: Int?)
    case done
    case failure(String)
}

public enum LLMError: Error, Equatable, LocalizedError {
    case missingKey(String)
    case rateLimited(retryAfter: String?)
    case http(Int, String)
    case unreachable(String)
    case unsupported(String)

    public var errorDescription: String? {
        switch self {
        case .missingKey(let p): return "\(p) API Key가 없습니다. 설정 > 연결에서 등록하세요."
        case .rateLimited(let after): return "Rate limit에 걸렸습니다." + (after.map { " \($0)초 후 다시 시도하세요." } ?? "")
        case .http(let code, let body): return "HTTP \(code): \(body.prefix(300))"
        case .unreachable(let msg): return "연결 실패: \(msg)"
        case .unsupported(let kind): return "지원하지 않는 연결 방식: \(kind)"
        }
    }
}

// MARK: - OpenAI-compatible

public struct OpenAICompatibleConnector: LLMConnector {
    public init() {}
    public var kind: WireFormat { .openAI }
    public var displayName: String { "OpenAI 호환 (Ollama, LM Studio, vLLM, 사내 LLM 등)" }

    public func chatRequest(_ c: ProviderConfig, model: String, messages: [ChatMessage], apiKey: String?,
                            maxTokens: Int, stream: Bool) throws -> URLRequest {
        let msgs: [[String: Any]] = messages.map { m in
            guard let png = m.imagePNG else { return ["role": m.role.rawValue, "content": m.text] }
            return ["role": m.role.rawValue, "content": [
                ["type": "text", "text": m.text],
                ["type": "image_url", "image_url": ["url": "data:image/png;base64," + png.base64EncodedString()]],
            ]]
        }
        var body: [String: Any] = ["model": model, "messages": msgs, "stream": stream, c.maxTokensField: maxTokens]
        if stream && c.streamUsage { body["stream_options"] = ["include_usage": true] }
        var req = HTTP.post(c.baseURL.appendingPathComponent("chat/completions"), body)
        if let key = apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return req
    }

    public func parseStreamLine(_ line: String) -> StreamEvent? {
        guard let obj = HTTP.sseJSON(line) else { return line.hasPrefix("data:") && line.contains("[DONE]") ? .done : nil }
        if let err = obj["error"] as? [String: Any] { return .failure(err["message"] as? String ?? "error") }
        if let usage = obj["usage"] as? [String: Any] {
            return .usage(input: usage["prompt_tokens"] as? Int, output: usage["completion_tokens"] as? Int)
        }
        let delta = (obj["choices"] as? [[String: Any]])?.first?["delta"] as? [String: Any]
        guard let text = delta?["content"] as? String, !text.isEmpty else { return nil }
        return .text(text)
    }

    public func parseResponse(_ data: Data) -> [StreamEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [.failure("응답 형식 오류")] }
        if let err = obj["error"] as? [String: Any] { return [.failure(err["message"] as? String ?? "error")] }
        let message = (obj["choices"] as? [[String: Any]])?.first?["message"] as? [String: Any]
        let usage = obj["usage"] as? [String: Any]
        return [.text(message?["content"] as? String ?? ""),
                .usage(input: usage?["prompt_tokens"] as? Int, output: usage?["completion_tokens"] as? Int), .done]
    }

    public func modelsRequest(_ c: ProviderConfig, apiKey: String?) -> URLRequest {
        var req = URLRequest(url: c.baseURL.appendingPathComponent("models"), timeoutInterval: 15)
        if let key = apiKey, !key.isEmpty { req.setValue("Bearer \(key)", forHTTPHeaderField: "Authorization") }
        return req
    }

    public func parseModels(_ data: Data) -> [String] { HTTP.modelIDs(data) }
}

// MARK: - Anthropic Messages

public struct AnthropicConnector: LLMConnector {
    public init() {}
    public var kind: WireFormat { .anthropic }
    public var displayName: String { "Anthropic Messages API (공식)" }

    public func chatRequest(_ c: ProviderConfig, model: String, messages: [ChatMessage], apiKey: String?,
                            maxTokens: Int, stream: Bool) throws -> URLRequest {
        let system = messages.filter { $0.role == .system }.map(\.text).joined(separator: "\n\n")
        let msgs: [[String: Any]] = messages.filter { $0.role != .system }.map { m in
            var parts: [[String: Any]] = []
            if let png = m.imagePNG {
                parts.append(["type": "image", "source": ["type": "base64", "media_type": "image/png", "data": png.base64EncodedString()]])
            }
            parts.append(["type": "text", "text": m.text])
            return ["role": m.role.rawValue, "content": parts]
        }
        var body: [String: Any] = ["model": model, "messages": msgs, "max_tokens": maxTokens, "stream": stream]
        if !system.isEmpty { body["system"] = system }
        var req = HTTP.post(c.baseURL.appendingPathComponent("messages"), body)
        applyAuth(&req, apiKey)
        return req
    }

    func applyAuth(_ req: inout URLRequest, _ key: String?) {
        guard let key, !key.isEmpty else { return }
        req.setValue(key, forHTTPHeaderField: "x-api-key")
        req.setValue("2023-06-01", forHTTPHeaderField: "anthropic-version")
    }

    public func parseStreamLine(_ line: String) -> StreamEvent? {
        guard let obj = HTTP.sseJSON(line) else { return nil }
        switch obj["type"] as? String {
        case "content_block_delta": return ((obj["delta"] as? [String: Any])?["text"] as? String).map(StreamEvent.text)
        case "message_start":
            let usage = (obj["message"] as? [String: Any])?["usage"] as? [String: Any]
            return .usage(input: usage?["input_tokens"] as? Int, output: nil)
        case "message_delta": return .usage(input: nil, output: (obj["usage"] as? [String: Any])?["output_tokens"] as? Int)
        case "message_stop": return .done
        case "error": return .failure((obj["error"] as? [String: Any])?["message"] as? String ?? "error")
        default: return nil
        }
    }

    public func parseResponse(_ data: Data) -> [StreamEvent] {
        guard let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return [.failure("응답 형식 오류")] }
        if let err = obj["error"] as? [String: Any] { return [.failure(err["message"] as? String ?? "error")] }
        let text = (obj["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined()
        let usage = obj["usage"] as? [String: Any]
        return [.text(text), .usage(input: usage?["input_tokens"] as? Int, output: usage?["output_tokens"] as? Int), .done]
    }

    public func modelsRequest(_ c: ProviderConfig, apiKey: String?) -> URLRequest {
        var req = URLRequest(url: c.baseURL.appendingPathComponent("models"), timeoutInterval: 15)
        applyAuth(&req, apiKey)
        return req
    }

    public func parseModels(_ data: Data) -> [String] { HTTP.modelIDs(data) }
}

enum HTTP {
    static func post(_ url: URL, _ body: [String: Any]) -> URLRequest {
        var req = URLRequest(url: url, timeoutInterval: 120)
        req.httpMethod = "POST"
        req.setValue("application/json", forHTTPHeaderField: "Content-Type")
        req.httpBody = try? JSONSerialization.data(withJSONObject: body)
        return req
    }

    static func sseJSON(_ line: String) -> [String: Any]? {
        guard line.hasPrefix("data:") else { return nil }
        let payload = line.dropFirst(5).trimmingCharacters(in: .whitespaces)
        return (try? JSONSerialization.jsonObject(with: Data(payload.utf8))) as? [String: Any]
    }

    static func modelIDs(_ data: Data) -> [String] {
        let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any]
        return (obj?["data"] as? [[String: Any]] ?? []).compactMap { $0["id"] as? String }.sorted()
    }
}

// MARK: - Facade used by app and tests

public enum LLMWire {
    public static func connector(_ c: ProviderConfig) throws -> LLMConnector {
        guard let conn = ConnectorRegistry.connector(for: c.format) else { throw LLMError.unsupported(c.format.rawValue) }
        return conn
    }

    public static func chatRequest(_ c: ProviderConfig, model: String, messages: [ChatMessage], apiKey: String?,
                                   maxTokens: Int = 2048, stream: Bool = true) throws -> URLRequest {
        if c.needsKey && (apiKey ?? "").isEmpty { throw LLMError.missingKey(c.name) }
        return try connector(c).chatRequest(c, model: model, messages: messages, apiKey: apiKey, maxTokens: maxTokens, stream: stream)
    }

    public static func parse(line: String, format: WireFormat) -> StreamEvent? {
        ConnectorRegistry.connector(for: format)?.parseStreamLine(line)
    }
}

/// Network side.
public struct LLMClient {
    public let session: URLSession
    public init(session: URLSession = .shared) { self.session = session }

    public func stream(_ c: ProviderConfig, model: String, messages: [ChatMessage], apiKey: String?,
                       capabilities: ModelCapabilities = ModelCapabilities()) -> AsyncThrowingStream<StreamEvent, Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    let conn = try LLMWire.connector(c)
                    let req = try LLMWire.chatRequest(c, model: model, messages: messages, apiKey: apiKey,
                                                      maxTokens: capabilities.maxOutputTokens, stream: capabilities.streaming)
                    if capabilities.streaming {
                        let (bytes, response) = try await session.bytes(for: req)
                        try await Self.check(response, bytes: bytes)
                        for try await line in bytes.lines {
                            guard let event = conn.parseStreamLine(line) else { continue }
                            if case .failure(let msg) = event { throw LLMError.http(200, msg) }
                            continuation.yield(event)
                        }
                    } else {
                        let (data, response) = try await session.data(for: req)
                        try Self.check(response, data: data)
                        for event in conn.parseResponse(data) {
                            if case .failure(let msg) = event { throw LLMError.http(200, msg) }
                            continuation.yield(event)
                        }
                    }
                    continuation.finish()
                } catch let e as URLError {
                    continuation.finish(throwing: e.code == .cancelled ? CancellationError() : LLMError.unreachable(e.localizedDescription))
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    static func check(_ response: URLResponse, bytes: URLSession.AsyncBytes) async throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        var body = ""
        for try await line in bytes.lines { body += line; if body.count > 2000 { break } }
        try check(response, data: Data(body.utf8))
    }

    static func check(_ response: URLResponse, data: Data) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode != 200 else { return }
        if http.statusCode == 429 { throw LLMError.rateLimited(retryAfter: http.value(forHTTPHeaderField: "retry-after")) }
        throw LLMError.http(http.statusCode, String(decoding: data.prefix(2000), as: UTF8.self))
    }

    public func listModels(_ c: ProviderConfig, apiKey: String?) async throws -> [String] {
        let conn = try LLMWire.connector(c)
        let (data, response) = try await session.data(for: conn.modelsRequest(c, apiKey: apiKey))
        try Self.check(response, data: data)
        return conn.parseModels(data)
    }

    /// Ollama exposes capabilities and context length via POST /api/show (outside the /v1 compat path).
    /// Returns nil when the server is not Ollama or does not answer; callers keep their safe defaults.
    public func probeOllama(_ c: ProviderConfig, model: String) async -> ModelCapabilities? {
        var root = c.baseURL
        if root.lastPathComponent == "v1" { root.deleteLastPathComponent() }
        let req = HTTP.post(root.appendingPathComponent("api/show"), ["model": model])
        guard let (data, r) = try? await session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200,
              let obj = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return nil }
        return Self.ollamaCapabilities(obj)
    }

    static func ollamaCapabilities(_ obj: [String: Any]) -> ModelCapabilities {
        var caps = ModelCapabilities()
        caps.vision = (obj["capabilities"] as? [String])?.contains("vision") ?? false
        if let info = obj["model_info"] as? [String: Any],
           let ctx = info.first(where: { $0.key.hasSuffix(".context_length") })?.value as? Int {
            caps.contextTokens = ctx
        }
        return caps
    }

    /// Finds OpenAI-compatible servers running on this Mac (suggestions only; nothing is auto-connected).
    public func detectLocal() async -> [ProviderConfig] {
        var found: [ProviderConfig] = []
        for t in ProviderConfig.templates where t.isLocal {
            var req = URLRequest(url: t.baseURL.appendingPathComponent("models"), timeoutInterval: 1.5)
            req.httpMethod = "GET"
            if let (_, r) = try? await session.data(for: req), (r as? HTTPURLResponse)?.statusCode == 200 { found.append(t) }
        }
        return found
    }
}

/// User-entered prices (USD per 1M tokens). Never shipped built-in: they change too often.
public struct ModelPrice: Codable, Hashable {
    public var inputPerMillion: Double
    public var outputPerMillion: Double
    public init(inputPerMillion: Double, outputPerMillion: Double) {
        self.inputPerMillion = inputPerMillion; self.outputPerMillion = outputPerMillion
    }
    public func cost(input: Int, output: Int) -> Double {
        (Double(input) * inputPerMillion + Double(output) * outputPerMillion) / 1_000_000
    }
}

/// Rough token estimate: conservative for Korean (≈2 chars/token). Images count a fixed amount.
public enum TokenBudget {
    public static func estimate(_ m: ChatMessage) -> Int { m.text.count / 2 + 4 + (m.imagePNG == nil ? 0 : 1600) }

    /// Drops the oldest non-system history until the request fits the model's context window.
    public static func fit(_ messages: [ChatMessage], caps: ModelCapabilities) -> (messages: [ChatMessage], dropped: Int) {
        let limit = caps.contextTokens - caps.maxOutputTokens
        var msgs = messages, dropped = 0
        while msgs.map(estimate).reduce(0, +) > limit, msgs.count > 2,
              let i = msgs.firstIndex(where: { $0.role != .system }), i < msgs.count - 1 {
            msgs.remove(at: i); dropped += 1
        }
        return (msgs, dropped)
    }
}
