import Foundation

public struct MCPServerConfig: Codable, Hashable, Identifiable {
    public var id: String { name }
    public var name: String
    public var command: String
    public var args: [String]
    public var env: [String: String]
    public init(name: String, command: String, args: [String] = [], env: [String: String] = [:]) {
        self.name = name; self.command = command; self.args = args; self.env = env
    }
}

public struct MCPTool: Equatable { public let name: String, description: String }

public enum MCPError: Error, LocalizedError {
    case launch(String), protocolError(String), timeout
    public var errorDescription: String? {
        switch self {
        case .launch(let m): return "MCP 서버 실행 실패: \(m)"
        case .protocolError(let m): return "MCP 오류: \(m)"
        case .timeout: return "MCP 서버 응답 시간 초과"
        }
    }
}

/// Minimal MCP client over stdio (newline-delimited JSON-RPC 2.0): initialize, tools/list, tools/call.
public final class MCPClient {
    public static let protocolVersion = "2025-06-18"
    public let config: MCPServerConfig
    private let process = Process()
    private let stdin = Pipe(), stdout = Pipe()
    private var buffer = Data()
    private var eof = false
    private let lock = NSLock()
    private let dataArrived = DispatchSemaphore(value: 0)
    private var nextID = 1
    private let queue = DispatchQueue(label: "mcp.client")

    public init(config: MCPServerConfig) { self.config = config }

    public func start(timeout: TimeInterval = 15) throws {
        process.executableURL = URL(fileURLWithPath: "/usr/bin/env")
        process.arguments = [config.command] + config.args
        // Only pass what tools need; never leak the app's own environment (e.g. API keys) to servers.
        let parent = ProcessInfo.processInfo.environment
        var env = ["PATH": (parent["PATH"] ?? "/usr/bin:/bin") + ":/opt/homebrew/bin:/usr/local/bin"]
        for key in ["HOME", "LANG", "TMPDIR", "USER"] { env[key] = parent[key] }
        config.env.forEach { env[$0] = $1 }
        process.environment = env
        process.standardInput = stdin
        process.standardOutput = stdout
        process.standardError = FileHandle.nullDevice
        stdout.fileHandleForReading.readabilityHandler = { [weak self] h in
            let chunk = h.availableData
            guard let self else { return }
            self.lock.lock()
            if chunk.isEmpty { self.eof = true; h.readabilityHandler = nil } else { self.buffer.append(chunk) }
            self.lock.unlock()
            self.dataArrived.signal()
        }
        do { try process.run() } catch { throw MCPError.launch(error.localizedDescription) }
        _ = try request("initialize", [
            "protocolVersion": Self.protocolVersion,
            "capabilities": [String: Any](),
            "clientInfo": ["name": "UniversalAssistant", "version": "0.1.0"],
        ], timeout: timeout)
        try notify("notifications/initialized")
    }

    public func stop() {
        stdout.fileHandleForReading.readabilityHandler = nil
        if process.isRunning { process.terminate() }
    }
    deinit { stop() }

    public func listTools() throws -> [MCPTool] {
        let result = try request("tools/list", [:])
        return (result["tools"] as? [[String: Any]] ?? []).compactMap {
            guard let n = $0["name"] as? String else { return nil }
            return MCPTool(name: n, description: $0["description"] as? String ?? "")
        }
    }

    /// Returns the text content of the tool result.
    public func callTool(_ name: String, argumentsJSON: String, timeout: TimeInterval = 60) throws -> String {
        let args = (try? JSONSerialization.jsonObject(with: Data(argumentsJSON.utf8))) ?? [String: Any]()
        let result = try request("tools/call", ["name": name, "arguments": args], timeout: timeout)
        let text = (result["content"] as? [[String: Any]] ?? []).compactMap { $0["text"] as? String }.joined(separator: "\n")
        if result["isError"] as? Bool == true { throw MCPError.protocolError(text) }
        return text
    }

    private func notify(_ method: String) throws {
        try send(["jsonrpc": "2.0", "method": method])
    }

    private func request(_ method: String, _ params: [String: Any], timeout: TimeInterval = 30) throws -> [String: Any] {
        let id = queue.sync { () -> Int in defer { nextID += 1 }; return nextID }
        try send(["jsonrpc": "2.0", "id": id, "method": method, "params": params])
        let deadline = Date().addingTimeInterval(timeout)
        while Date() < deadline {
            guard let msg = try readMessage(until: deadline) else { break }
            guard msg["id"] as? Int == id else { continue }   // skip notifications / other ids
            if let err = msg["error"] as? [String: Any] { throw MCPError.protocolError(err["message"] as? String ?? "error") }
            return msg["result"] as? [String: Any] ?? [:]
        }
        throw MCPError.timeout
    }

    private func send(_ obj: [String: Any]) throws {
        var data = try JSONSerialization.data(withJSONObject: obj)
        data.append(0x0A)
        stdin.fileHandleForWriting.write(data)
    }

    /// Waits for one JSON line until `deadline`. On timeout the server is terminated (no hung children).
    private func readMessage(until deadline: Date) throws -> [String: Any]? {
        while true {
            lock.lock()
            if let nl = buffer.firstIndex(of: 0x0A) {
                let line = buffer[buffer.startIndex..<nl]
                buffer.removeSubrange(buffer.startIndex...nl)
                lock.unlock()
                if let obj = try? JSONSerialization.jsonObject(with: line) as? [String: Any] { return obj }
                continue
            }
            let closed = eof
            lock.unlock()
            if closed { throw MCPError.protocolError("서버 출력이 닫혔습니다") }
            if dataArrived.wait(timeout: .now() + max(0, deadline.timeIntervalSinceNow)) == .timedOut {
                stop(); throw MCPError.timeout
            }
        }
    }
}
