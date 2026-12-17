import AssistantCore
import Foundation

/// Chrome starts this for the Sabai extension and talks over stdin and stdout: four bytes of length, then JSON.
enum BrowserHost {
    static let origin = "chrome-extension://famjokddfpkbnhiahalecfaddihmboik/"
    private static let limit = 1_000_000

    static func run() async {
        while let request = read() {
            guard let brain = LocalBrain.make() ?? SystemBrowseBrain.make() else { write(BrowseReply.stop("I need Apple Intelligence on this Mac for this. You can turn it on in System Settings.")); continue }
            write(await Browser(brain).next(request))
        }
    }

    private static func read() -> BrowseRequest? {
        let input = FileHandle.standardInput
        guard let head = try? input.read(upToCount: 4), head.count == 4 else { return nil }
        let size = Int(head.withUnsafeBytes { $0.loadUnaligned(as: UInt32.self) })
        guard size <= limit, let body = try? input.read(upToCount: size), body.count == size else { return nil }
        return try? JSONDecoder().decode(BrowseRequest.self, from: body)
    }

    private static func write(_ reply: BrowseReply) {
        guard let body = try? JSONEncoder().encode(reply) else { return }
        let head = withUnsafeBytes(of: UInt32(body.count)) { Data($0) }
        try? FileHandle.standardOutput.write(contentsOf: head + body)
    }
}

/// Only for comparing: SABAI_BROWSER_MODEL names a model of Ollama on this Mac. Nothing leaves the Mac.
private struct LocalBrain: BrowseBrain {
    let model: String
    static func make() -> BrowseBrain? { ProcessInfo.processInfo.environment["SABAI_BROWSER_MODEL"].map(LocalBrain.init) }

    func choose(_ prompt: String, among choices: [String]) async throws -> String {
        let format: [String: Any] = ["type": "object", "properties": ["step": ["type": "string", "enum": choices]], "required": ["step"]]
        let answer = try JSONDecoder().decode([String: String].self, from: Data(try await ask(Browser.instructions, prompt, format).utf8))["step"] ?? ""
        fputs("\(answer)\n", stderr)
        return answer
    }

    func write(_ prompt: String) async throws -> String { try await ask("Answer with the words for the box and nothing else.", prompt, nil) }

    private func ask(_ system: String, _ prompt: String, _ format: [String: Any]?) async throws -> String {
        struct Answer: Decodable { struct Message: Decodable { let content: String }; let message: Message }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:11434/api/chat")!, timeoutInterval: 120)
        request.httpMethod = "POST"
        var body: [String: Any] = ["model": model, "stream": false, "keep_alive": "5m", "options": ["temperature": 0, "num_ctx": 8192],
                                   "messages": [["role": "system", "content": system], ["role": "user", "content": prompt]]]
        body["format"] = format
        request.httpBody = try JSONSerialization.data(withJSONObject: body)
        return try JSONDecoder().decode(Answer.self, from: try await URLSession.shared.data(for: request).0).message.content.trimmingCharacters(in: .whitespacesAndNewlines)
    }
}
