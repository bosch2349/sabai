import Foundation

/// `--demo`: made-up conversations and a fake runner. Nothing under ~/.claude is read and `claude` is never started.
public final class DemoCodeBackend: CodeBackend, @unchecked Sendable {
    public static let openID = "00000000-0000-4000-8000-000000000002"
    public init() {}

    public var isInstalled: Bool { true }
    public func folderExists(_ path: String) -> Bool { true }
    public func stopAll() {}
    public var runningCount: Int { 0 }
    public func openSessionIDs() async -> Set<String>? { [Self.openID] }

    public func loadRooms() async -> [CodeRoom] {
        let now = Date()
        func room(_ n: Int, _ title: String, _ folder: String, _ request: String, _ reply: String, _ ago: TimeInterval) -> CodeRoom {
            CodeRoom(id: String(format: "00000000-0000-4000-8000-%012d", n), title: title, folder: "/demo/\(folder)",
                     lastRequest: request, lastReply: reply, modified: now.addingTimeInterval(-ago))
        }
        return [
            room(1, "Login fix", "sabai-app", "Fix the login button that does nothing on second tap", "The button now ignores taps while the first sign-in is running.", 1800),
            room(2, "Landing page", "sabai-site", "Make the hero text shorter", "I cut it to one line and checked the narrow layout.", 7200),
            room(3, "Test cleanup", "sabai-app", "Remove the tests that duplicate each other", "I removed 4 duplicates. All other tests still pass.", 86400),
            room(4, "Release notes", "docs", "Draft the notes for this week", "The draft is in RELEASE_NOTES.md.", 172800)]
    }

    public func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult {
        for step in ["Reading LoginView.swift", "Editing LoginView.swift"] {
            progress(step)
            try? await Task.sleep(nanoseconds: 400_000_000)
            if Task.isCancelled { return RunResult(text: "Stopped.", stopped: true) }
        }
        return RunResult(text: "Done. I made the change in LoginView.swift and the build still passes.", sessionID: request.sessionID, fromClaude: true)
    }
}
