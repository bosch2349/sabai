import XCTest
@testable import AssistantCore

/// End-to-end over real HTTP against Tests/mock/mock_llm.py on localhost (no internet, no API keys).
final class StreamingTests: XCTestCase {
    static var server: Process?
    static let port = 18765 + Int.random(in: 0..<1000)

    override class func setUp() {
        let script = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent()
            .appendingPathComponent("mock/mock_llm.py")
        let p = Process()
        p.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        p.arguments = ["python3", "-I", script.path, String(port)]
        p.standardError = FileHandle.nullDevice
        try? p.run()
        server = p
        Thread.sleep(forTimeInterval: 0.8)
    }
    override class func tearDown() { server?.terminate() }

    func provider(_ format: WireFormat) -> ProviderConfig {
        ProviderConfig(id: "mock", name: "Mock", format: format, baseURL: URL(string: "http://127.0.0.1:\(Self.port)/v1")!,
                       needsKey: false, isLocal: true, streamUsage: true)
    }

    func collect(_ p: ProviderConfig, model: String = "m") async throws -> (String, Int?, Int?) {
        var text = "", input: Int?, output: Int?
        let msgs = [ChatMessage(role: .system, text: "s"), ChatMessage(role: .user, text: "q")]
        for try await e in LLMClient().stream(p, model: model, messages: msgs, apiKey: nil) {
            if case .text(let t) = e { text += t }
            if case .usage(let i, let o) = e { input = i ?? input; output = o ?? output }
        }
        return (text, input, output)
    }

    func testOpenAICompatibleStream() async throws {
        let (text, i, o) = try await collect(provider(.openAI))
        XCTAssertEqual(text, "안녕하세요, OpenAI 호환 형식입니다.")
        XCTAssertEqual(i, 9); XCTAssertEqual(o, 4)
    }

    func testAnthropicStream() async throws {
        let (text, i, o) = try await collect(provider(.anthropic))
        XCTAssertEqual(text, "안녕하세요, Anthropic 형식입니다.")
        XCTAssertEqual(i, 11); XCTAssertEqual(o, 5)
    }

    func testRateLimitSurfaced() async {
        do { _ = try await collect(provider(.openAI), model: "rate-limited"); XCTFail() }
        catch { XCTAssertEqual(error as? LLMError, .rateLimited(retryAfter: "7")) }
    }

    func testListModels() async throws {
        let models = try await LLMClient().listModels(provider(.openAI), apiKey: nil)
        XCTAssertEqual(models, ["mock-a", "mock-b"])
    }

    func testUnreachable() async {
        var p = provider(.openAI); p.baseURL = URL(string: "http://127.0.0.1:1/v1")!
        do { _ = try await collect(p); XCTFail() }
        catch { if case .unreachable = error as? LLMError {} else { XCTFail("\(error)") } }
    }
}
