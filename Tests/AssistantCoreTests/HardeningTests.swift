import XCTest
@testable import AssistantCore

final class HardeningTests: XCTestCase {
    func testOpenURLHttpsPublicOnly() {
        func parsed(_ url: String) -> [ProposedAction] {
            ActionParser.parse("```action\n{\"type\":\"open_url\",\"url\":\"\(url)\"}\n```")
        }
        XCTAssertEqual(parsed("https://example.com/a").count, 1)
        for bad in ["http://example.com", "https://localhost/x", "https://127.0.0.1", "https://192.168.0.10",
                    "https://10.1.2.3", "https://169.254.169.254/latest", "https://nas.local"] {
            XCTAssertTrue(parsed(bad).isEmpty, bad)
        }
    }

    func testOpenAppValidation() {
        func parsed(_ app: String) -> [ProposedAction] {
            ActionParser.parse("```action\n{\"type\":\"open_app\",\"name\":\"\(app)\"}\n```")
        }
        XCTAssertEqual(parsed("Notes"), [.openApp("Notes")])
        XCTAssertTrue(parsed("/bin/sh").isEmpty)
        XCTAssertTrue(parsed("-n").isEmpty)
    }

    func testNewSecretPatterns() {
        let g = SensitivityGuard()
        for secret in ["주민번호900101-1234567입니다", "카드4111111111111111로", "sk_live_abcdefghijklmnop1234",
                       "github_pat_11ABCDEFG0123456789_abcdefghijkl", "비밀번호는 hunter2!",
                       "eyJhbGciOiJIUzI1NiJ9.eyJzdWIiOiIxIn0.abcDEF123_-x",
                       "-----BEGIN PGP PRIVATE KEY BLOCK-----", "123456 is your verification code"] {
            if case .allow = g.scan(text: secret) { XCTFail(secret) }
        }
        if case .allow = g.scan(text: "카드번호 4111111111111112") {} else { XCTFail("Luhn-invalid number should pass") }
    }

    func testTokenBudgetDropsOldestKeepsSystemAndLast() {
        let long = String(repeating: "가", count: 4000)
        let msgs = [ChatMessage(role: .system, text: "rules")] +
            (0..<5).map { ChatMessage(role: .user, text: "\($0)" + long) } + [ChatMessage(role: .user, text: "질문")]
        let (fitted, dropped) = TokenBudget.fit(msgs, caps: ModelCapabilities(contextTokens: 6000, maxOutputTokens: 1000))
        XCTAssertGreaterThan(dropped, 0)
        XCTAssertEqual(fitted.first?.role, .system)
        XCTAssertEqual(fitted.last?.text, "질문")
    }

    func testOllamaCapabilityParsing() {
        let caps = LLMClient.ollamaCapabilities(["capabilities": ["completion", "vision"],
                                                 "model_info": ["gemma3.context_length": 131072]])
        XCTAssertTrue(caps.vision); XCTAssertEqual(caps.contextTokens, 131072)
        XCTAssertFalse(LLMClient.ollamaCapabilities([:]).vision)
    }

    func testConnectionsAndCloudModels() {
        var s = AppSettings()
        XCTAssertTrue(s.providers.isEmpty)                       // no default LLM connection
        let ollama = ProviderConfig.templates.first { $0.id == "ollama" }!
        let a = s.addConnection(ollama), b = s.addConnection(ollama)
        XCTAssertNotEqual(a, b)
        XCTAssertTrue(ollama.isLocal(model: "llama3.2"))
        XCTAssertFalse(ollama.isLocal(model: "gpt-oss:120b-cloud"))
        XCTAssertNotNil(ConnectorRegistry.connector(for: .openAI))
        XCTAssertNotNil(ConnectorRegistry.connector(for: .anthropic))
    }

    func testNonStreamResponseParsing() {
        let body = #"{"choices":[{"message":{"content":"안녕"}}],"usage":{"prompt_tokens":3,"completion_tokens":2}}"#
        let events = ConnectorRegistry.connector(for: .openAI)!.parseResponse(Data(body.utf8))
        XCTAssertTrue(events.contains { if case .text("안녕") = $0 { return true }; return false })
    }
}
