import Foundation

public struct RunRequest: Equatable {
    public let sessionID: String
    public let folder: String
    public let prompt: String
    public let fork: Bool    // true: work on a copy and leave the original conversation alone
    public init(sessionID: String, folder: String, prompt: String, fork: Bool = false) {
        self.sessionID = sessionID; self.folder = folder; self.prompt = prompt; self.fork = fork
    }
}

public struct RunResult: Equatable {
    public var text: String
    public var isError = false
    public var stopped = false
    public var blocked: [String] = []     // "Write LoginView.swift": what Claude Code wanted to do and was not allowed to
    public var sessionID: String?
    public var fromClaude = false          // false: Sabai's own message, never shown as Claude Code's words
    public var launched = true             // false: the process never started
    public init(text: String, isError: Bool = false, stopped: Bool = false, blocked: [String] = [], sessionID: String? = nil,
                fromClaude: Bool = false, launched: Bool = true) {
        self.text = text; self.isError = isError; self.stopped = stopped; self.blocked = blocked; self.sessionID = sessionID
        self.fromClaude = fromClaude; self.launched = launched
    }
}

/// Everything the Code screens need from Claude Code. Real, demo and test versions.
public protocol CodeBackend: AnyObject, Sendable {
    var isInstalled: Bool { get }
    func loadRooms() async -> [CodeRoom]
    /// Session ids open in another Claude Code window right now. Nil when that could not be checked.
    func openSessionIDs() async -> Set<String>?
    func folderExists(_ path: String) -> Bool
    func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult
    func stopAll()
    var runningCount: Int { get }
}

/// "Editing LoginView.swift" while it works, "edit LoginView.swift" for what was blocked.
enum ToolPhrase {
    private static let verbs: [String: (doing: String, wanted: String)] = [
        "Write": ("Editing", "edit"), "Edit": ("Editing", "edit"), "MultiEdit": ("Editing", "edit"), "NotebookEdit": ("Editing", "edit"),
        "Read": ("Reading", "read"), "Grep": ("Searching", "search"), "Glob": ("Searching", "search"), "Bash": ("Running a command", "run a command")]

    static func doing(_ name: String, _ input: [String: Any]) -> String { phrase(name, input).doing }
    static func wanted(_ name: String, _ input: [String: Any]) -> String { phrase(name, input).wanted }

    private static func phrase(_ name: String, _ input: [String: Any]) -> (doing: String, wanted: String) {
        let safeName = CodeText.cap(name, 30, singleLine: true)
        let verb = verbs[name] ?? ("Using \(safeName)", "use \(safeName)")
        guard name != "Bash", name != "Grep", name != "Glob",
              let path = (input["file_path"] ?? input["notebook_path"]) as? String else { return verb }
        let file = CodeText.cap((path as NSString).lastPathComponent, 60, singleLine: true)
        return ("\(verb.doing) \(file)", "\(verb.wanted) \(file)")
    }
}

/// Reads `claude -p --output-format stream-json` one line at a time. Unknown or broken lines are ignored.
struct StreamParser {
    private(set) var result: RunResult?

    /// Returns a short "what it is doing" line when the line shows a tool being used.
    mutating func feed(_ line: String) -> String? {
        guard let json = (try? JSONSerialization.jsonObject(with: Data(line.utf8))) as? [String: Any] else { return nil }
        switch json["type"] as? String {
        case "assistant": return working(json)
        case "result": result = Self.finish(json); return nil
        default: return nil
        }
    }

    private func working(_ json: [String: Any]) -> String? {
        let blocks = (json["message"] as? [String: Any])?["content"] as? [[String: Any]] ?? []
        guard let tool = blocks.last(where: { $0["type"] as? String == "tool_use" }), let name = tool["name"] as? String else { return nil }
        return ToolPhrase.doing(name, tool["input"] as? [String: Any] ?? [:])
    }

    private static func finish(_ json: [String: Any]) -> RunResult {
        let denials = json["permission_denials"] as? [[String: Any]] ?? []
        let blocked = denials.compactMap { d in (d["tool_name"] as? String).map { ToolPhrase.wanted($0, d["tool_input"] as? [String: Any] ?? [:]) } }
        return RunResult(text: CodeText.cap(json["result"] as? String ?? "", 8000), isError: json["is_error"] as? Bool ?? false,
                         blocked: blocked, sessionID: (json["session_id"] as? String).flatMap { CodeText.isSessionID($0) ? $0 : nil }, fromClaude: true)
    }
}
