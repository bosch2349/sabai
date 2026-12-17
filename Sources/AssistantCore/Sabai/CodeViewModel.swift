import Combine
import Foundation

public enum RoomState: Equatable { case working, openElsewhere, idle(Date) }

/// One message sent to one conversation, from the first check to the reply.
@MainActor
public final class RunState: ObservableObject, Identifiable {
    public enum Phase { case checking, running, done, stopped, failed, elsewhere }
    public let id = UUID()
    public let room: CodeRoom
    public let text: String
    public let fork: Bool
    @Published public internal(set) var phase = Phase.checking
    @Published public internal(set) var working: String?
    @Published public internal(set) var reply: String?
    @Published public internal(set) var blocked: [String] = []
    @Published public internal(set) var notice: String?
    @Published public internal(set) var copyOffered = false
    @Published public internal(set) var sent = false      // true only once the message went to Claude Code
    var task: Task<Void, Never>?

    init(room: CodeRoom, text: String, fork: Bool) { self.room = room; self.text = text; self.fork = fork }

    public var isActive: Bool { phase == .checking || phase == .running }

    func end(_ phase: Phase, notice: String? = nil, reply: String? = nil) {
        self.phase = phase; self.notice = notice; self.reply = reply; working = nil
    }
}

public struct CodeEntry: Identifiable {
    public enum Kind { case you(String), sabai(String), choose(request: String, rooms: [CodeRoom]), recent([CodeRoom]), sent(RunState) }
    public let id = UUID()
    public var kind: Kind
}

@MainActor
public final class CodeViewModel: ObservableObject {
    public static let defaultsKey = "codeRoomsOn"
    @Published public private(set) var enabled: Bool
    @Published public private(set) var rooms: [CodeRoom] = []
    @Published public private(set) var openIDs: Set<String> = []
    @Published public private(set) var entries: [CodeEntry] = []
    @Published public private(set) var runs: [String: RunState] = [:]   // the latest message per conversation
    @Published public private(set) var emergency = false
    @Published public var showAll = false
    public let backend: CodeBackend
    private let defaults: UserDefaults
    private var routing: [Task<Void, Never>] = []

    public init(backend: CodeBackend, defaults: UserDefaults) {
        self.backend = backend; self.defaults = defaults
        enabled = defaults.bool(forKey: Self.defaultsKey)
    }

    public var installed: Bool { backend.isInstalled }
    /// False means the app looks as if Code did not exist.
    public var visible: Bool { enabled && installed }
    public var shownRooms: [CodeRoom] { showAll ? rooms : Array(rooms.prefix(10)) }
    public func room(_ id: String) -> CodeRoom? { rooms.first { $0.id == id } }

    public func state(of room: CodeRoom) -> RoomState {
        if runs[room.id]?.isActive == true { return .working }
        return openIDs.contains(room.id) ? .openElsewhere : .idle(room.modified)
    }

    // MARK: on, off, stop

    public func setEnabled(_ on: Bool) {
        defaults.set(on, forKey: Self.defaultsKey)
        enabled = on
        if on { Task { await refresh() } } else { stopAll(); RoomReader.clearCache(); rooms = []; openIDs = []; entries = []; runs = runs.filter { $0.value.isActive } }   // a run that is still ending keeps its room busy
    }

    public func setEmergency(_ on: Bool) { emergency = on; if on { stopAll() } }

    public func stop(_ roomID: String) { runs[roomID]?.task?.cancel() }

    /// The emergency stop, and quitting the app.
    public func stopAll() {
        routing.forEach { $0.cancel() }; routing = []
        runs.values.forEach { $0.task?.cancel() }
        backend.stopAll()
    }

    /// Quitting: end everything and give the processes up to 3.5 seconds (3 for SIGTERM, then SIGKILL) to be gone.
    public func stopAndWait() async {
        guard backend.runningCount > 0 else { return }
        stopAll()
        for _ in 0..<35 where backend.runningCount > 0 { try? await Task.sleep(nanoseconds: 100_000_000) }
    }

    public func refresh() async {
        guard visible else { return }
        let found = await backend.loadRooms()
        guard visible else { return }
        let open = await backend.openSessionIDs()
        guard visible else { return }
        rooms = found
        openIDs = open ?? openIDs
    }

    // MARK: the Code screen

    public func ask(_ request: String) {
        let text = request.trimmingCharacters(in: .whitespacesAndNewlines)
        guard visible, !text.isEmpty else { return }
        entries.append(CodeEntry(kind: .you(CodeText.cap(text, 2000))))
        if let refusal = CodeText.refusal(for: text) { return entries.append(CodeEntry(kind: .sabai(refusal))) }
        routing.append(Task { await route(text) })
    }

    private func route(_ text: String) async {
        await refresh()
        guard !Task.isCancelled, visible else { return }
        switch RoomMatcher.match(text, in: rooms) {
        case .clear(let room): entries.append(CodeEntry(kind: .sent(start(room, text, fork: false))))
        case .ask(let options): entries.append(CodeEntry(kind: .choose(request: text, rooms: options)))
        case .none:
            entries.append(CodeEntry(kind: .sabai("I could not tell which conversation you mean, so I sent nothing. Pick one below or use other words.")))
            entries.append(CodeEntry(kind: .recent(Array(rooms.prefix(10)))))
        }
    }

    public func choose(_ room: CodeRoom, for entry: CodeEntry.ID, request: String) {
        guard let i = entries.firstIndex(where: { $0.id == entry }) else { return }
        entries[i].kind = .sent(start(room, request, fork: false))
    }

    // MARK: sending

    @discardableResult
    public func send(_ text: String, to room: CodeRoom) -> RunState {
        start(room, text.trimmingCharacters(in: .whitespacesAndNewlines), fork: false)
    }

    public func startCopy(of run: RunState) {
        run.copyOffered = false
        let copy = start(run.room, run.text, fork: true)
        entries.append(CodeEntry(kind: .sent(copy)))
    }

    private func start(_ room: CodeRoom, _ text: String, fork: Bool) -> RunState {
        let run = RunState(room: room, text: text, fork: fork)
        if let refusal = CodeText.refusal(for: text) { run.end(.failed, notice: refusal); return run }
        if runs[room.id]?.isActive == true {
            run.end(.failed, notice: "This conversation is still working. Wait for it, or press Stop.")
            return run
        }
        runs[room.id] = run
        run.task = Task { await execute(run) }
        return run
    }

    private func execute(_ run: RunState) async {
        if let problem = problem(with: run) { return run.end(.failed, notice: problem) }
        if !run.fork {
            guard let open = await backend.openSessionIDs() else {
                return run.end(.failed, notice: "I could not check whether this conversation is open in another window, so I sent nothing.")
            }
            openIDs = open
            if open.contains(run.room.id) { return openElsewhere(run) }
        }
        guard !Task.isCancelled else { return run.end(.stopped, notice: "Stopped. Nothing was sent.") }
        run.phase = .running; run.sent = true
        let request = RunRequest(sessionID: run.room.id, folder: run.room.folder ?? "", prompt: run.text, fork: run.fork)
        let result = await backend.run(request) { [weak run] doing in Task { @MainActor in if run?.phase == .running { run?.working = doing } } }
        finish(run, result)
        await refresh()
    }

    private func problem(with run: RunState) -> String? {
        if !visible { return "Code is turned off." }
        if emergency { return "Emergency stop is on. Nothing was sent." }
        guard CodeText.isSessionID(run.room.id) else { return "That is not a valid conversation, so I sent nothing." }
        guard let folder = run.room.folder else { return "Claude Code did not record a folder for this conversation, so I sent nothing." }
        if !backend.folderExists(folder) { return "The folder \"\(CodeText.cap(run.room.folderName, 60, singleLine: true))\" is missing, so I sent nothing." }
        return nil
    }

    private func openElsewhere(_ run: RunState) {
        run.end(.elsewhere, notice: "This conversation is open in another Claude Code window, so I sent nothing. Open it there instead, or start a copy.")
        run.copyOffered = true
    }

    /// Only Claude Code's own words go in `reply`. Anything Sabai says (a crash, a refusal) goes in `notice`.
    private func finish(_ run: RunState, _ result: RunResult) {
        run.blocked = result.blocked
        if !result.launched { run.sent = false }
        if result.stopped { return run.end(.stopped, notice: "Stopped.") }
        let copyNote = run.fork && result.launched ? "Started a copy. The original conversation was not changed." : nil
        guard result.fromClaude else { return run.end(.failed, notice: result.text.isEmpty ? "Something went wrong." : result.text) }
        run.end(result.isError ? .failed : .done, notice: copyNote, reply: result.text.isEmpty ? nil : result.text)
        if result.isError, result.text.isEmpty { run.notice = "Claude Code returned an error." }
    }
}
