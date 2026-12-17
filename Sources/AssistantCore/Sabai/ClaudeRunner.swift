import Foundation

/// Runs the user's own `claude` command. No shell, the prompt on stdin, a clean environment, never a bypass flag.
public final class ClaudeRunner: @unchecked Sendable {
    let executable: URL
    let extraArguments: [String]
    private let lock = NSLock()
    private var live: [ObjectIdentifier: Process] = [:]
    private var epoch = 0     // counts stopAll() calls, so a run that was launching during one still gets ended

    public init(executable: URL, extraArguments: [String] = []) {
        self.executable = executable; self.extraArguments = extraArguments
    }

    public static func findExecutable(home: URL = FileManager.default.homeDirectoryForCurrentUser) -> URL? {
        let candidates = [home.appendingPathComponent(".local/bin/claude").path, "/opt/homebrew/bin/claude", "/usr/local/bin/claude"]
        return candidates.first { FileManager.default.isExecutableFile(atPath: $0) }.map { URL(fileURLWithPath: $0) }
    }

    /// Always manual mode with no prompts: what Claude Code would ask about is refused and reported back.
    static func arguments(for request: RunRequest, extra: [String] = []) -> [String] {
        ["-p", "--resume", request.sessionID] + (request.fork ? ["--fork-session"] : [])
            + ["--output-format", "stream-json", "--verbose", "--permission-mode", "manual", "--permission-prompts", "none"] + extra
    }

    /// Only what Claude Code and its hooks need. The caller's CLAUDE_* and ANTHROPIC_* variables never reach the child.
    static func environment(from parent: [String: String], home: String) -> [String: String] {
        var env = ["HOME": home, "PATH": "\(home)/.local/bin:/opt/homebrew/bin:/usr/local/bin:/usr/bin:/bin:/usr/sbin:/sbin"]
        for key in ["USER", "LANG", "TMPDIR"] { env[key] = parent[key] }
        return env
    }

    public func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult {
        if let problem = Self.problem(with: request) { return RunResult(text: problem, isError: true, launched: false) }
        signal(SIGPIPE, SIG_IGN)   // a child that exits early must not take Sabai down with it
        let process = makeProcess(request)
        let input = Pipe(), output = Pipe(), reader = StreamReader(progress: progress)
        process.standardInput = input; process.standardOutput = output; process.standardError = FileHandle.nullDevice
        reader.onOverflow = { Self.end(process) }
        output.fileHandleForReading.readabilityHandler = { reader.receive($0.availableData, from: $0) }
        process.terminationHandler = { _ in DispatchQueue.global().asyncAfter(deadline: .now() + 0.4) { reader.finish() } }   // a grandchild holding the pipe must not keep us waiting
        let startEpoch = track(process)     // registered before it launches, so a quit in between cannot miss it
        do { try process.run() } catch { untrack(process); return RunResult(text: "Claude Code could not be started.", isError: true, launched: false) }
        if lock.withLock({ epoch }) != startEpoch { Self.end(process) }
        let prompt = Data(request.prompt.utf8)
        Task.detached { try? input.fileHandleForWriting.write(contentsOf: prompt); try? input.fileHandleForWriting.close() }
        await withTaskCancellationHandler { await reader.wait() } onCancel: { Self.end(process) }
        output.fileHandleForReading.readabilityHandler = nil
        for _ in 0..<50 where process.isRunning && !Task.isCancelled { try? await Task.sleep(nanoseconds: 100_000_000) }   // a normal exit gets about 5 seconds
        if process.isRunning { Self.end(process) }
        process.waitUntilExit()
        untrack(process)
        if Task.isCancelled { return RunResult(text: "Stopped.", stopped: true) }
        if reader.overflow { return RunResult(text: "Claude Code sent too much output at once, so the run was ended.", isError: true) }
        return reader.result ?? RunResult(text: "Claude Code stopped before it answered (exit \(process.terminationStatus)).", isError: true)
    }

    static func problem(with request: RunRequest) -> String? {
        if !CodeText.isSessionID(request.sessionID) { return "That is not a valid conversation id." }
        if let refusal = CodeText.refusal(for: request.prompt) { return refusal }
        var isFolder: ObjCBool = false
        let exists = FileManager.default.fileExists(atPath: request.folder, isDirectory: &isFolder)
        return exists && isFolder.boolValue ? nil : "The folder for this conversation is missing, so nothing was sent."
    }

    private func makeProcess(_ request: RunRequest) -> Process {
        let process = Process()
        process.executableURL = executable
        process.arguments = Self.arguments(for: request, extra: extraArguments)
        process.currentDirectoryURL = URL(fileURLWithPath: request.folder, isDirectory: true)
        process.environment = Self.environment(from: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
        return process
    }

    /// SIGTERM, then 3 seconds later SIGKILL for it and for everything it started. Those are looked up twice with `ps`
    /// (before SIGTERM, and again right before SIGKILL, for ones started in between), always off the caller's thread.
    static func end(_ process: Process) {
        DispatchQueue.global().async {
            guard process.isRunning else { return }
            let pid = process.processIdentifier
            let early = descendants(of: pid)
            process.terminate()
            DispatchQueue.global().asyncAfter(deadline: .now() + 3) {
                let late = process.isRunning ? descendants(of: pid) : []
                if process.isRunning { kill(pid, SIGKILL) }
                for kid in Set(early + late) where kill(kid, 0) == 0 { kill(kid, SIGKILL) }
            }
        }
    }

    /// Children, grandchildren and so on, from `ps`.
    static func descendants(of root: Int32) -> [Int32] {
        let ps = Process(), out = Pipe()
        ps.executableURL = URL(fileURLWithPath: "/bin/ps"); ps.arguments = ["-A", "-o", "pid=,ppid="]
        ps.standardOutput = out; ps.standardError = FileHandle.nullDevice
        guard (try? ps.run()) != nil else { return [] }
        let table = String(decoding: out.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
        let pairs = table.split(separator: "\n").compactMap { line -> (Int32, Int32)? in
            let f = line.split(separator: " "); return f.count == 2 ? (Int32(f[0]) ?? 0, Int32(f[1]) ?? 0) : nil }
        var found: [Int32] = [], queue = [root]
        while let next = queue.popLast() { for (pid, parent) in pairs where parent == next && !found.contains(pid) { found.append(pid); queue.append(pid) } }
        return found
    }

    public func stopAll() {
        let all = lock.withLock { () -> [Process] in epoch += 1; return Array(live.values) }
        all.forEach(Self.end)
    }

    public var runningCount: Int { lock.withLock { live.count } }

    private func track(_ p: Process) -> Int { lock.withLock { live[ObjectIdentifier(p)] = p; return epoch } }
    private func untrack(_ p: Process) { lock.withLock { live[ObjectIdentifier(p)] = nil } }
}

/// Reads one child's stdout on its own, so a quiet run never holds up another. Lines are split here and capped.
final class StreamReader: @unchecked Sendable {
    static let maxBuffer = 16 * 1024 * 1024
    private let lock = NSLock()
    private let progress: @Sendable (String) -> Void
    private var buffer = Data(), parser = StreamParser(), done = false, waiter: CheckedContinuation<Void, Never>?
    private(set) var overflow = false
    var onOverflow: () -> Void = {}

    init(progress: @escaping @Sendable (String) -> Void) { self.progress = progress }

    var result: RunResult? { lock.withLock { parser.result } }

    func receive(_ data: Data, from handle: FileHandle) {
        if data.isEmpty { handle.readabilityHandler = nil; return finish() }
        var doing: [String] = [], tooMuch = false
        lock.withLock {
            guard !done else { return }
            buffer.append(data)
            while data.contains(10), let nl = buffer.firstIndex(of: 10) {   // only look when this chunk has a newline: no rescanning a long partial line
                let line = String(decoding: buffer[buffer.startIndex..<nl], as: UTF8.self)
                buffer.removeSubrange(buffer.startIndex...nl)
                if let d = parser.feed(line) { doing.append(d) }
            }
            if buffer.count > Self.maxBuffer { overflow = true; tooMuch = true; buffer = Data() }
        }
        doing.forEach(progress)
        if tooMuch { onOverflow(); finish() }
    }

    func finish() {
        let waiting: CheckedContinuation<Void, Never>? = lock.withLock {
            guard !done else { return nil }
            done = true
            if !buffer.isEmpty { _ = parser.feed(String(decoding: buffer, as: UTF8.self)) }
            defer { waiter = nil }
            return waiter
        }
        waiting?.resume()
    }

    func wait() async {
        await withCheckedContinuation { (c: CheckedContinuation<Void, Never>) in
            let ready = lock.withLock { () -> Bool in if done { return true }; waiter = c; return false }
            if ready { c.resume() }
        }
    }
}

/// The conversations open in a Claude Code window or background right now (`claude agents --json`).
struct OpenSessions {
    let executable: URL

    static func ids(from data: Data) -> Set<String>? {
        guard let list = (try? JSONSerialization.jsonObject(with: data)) as? [[String: Any]] else { return nil }
        let ids = list.compactMap { ($0["sessionId"] as? String).flatMap { CodeText.isSessionID($0) ? $0.lowercased() : nil } }
        return ids.count == list.count ? Set(ids) : nil   // an entry we cannot read might be the room we are about to write to
    }

    func read(timeout: TimeInterval = 15) async -> Set<String>? {
        await Task.detached { () -> Set<String>? in
            let process = Process(), output = Pipe()
            process.executableURL = executable
            process.arguments = ["agents", "--json"]
            process.environment = ClaudeRunner.environment(from: ProcessInfo.processInfo.environment, home: NSHomeDirectory())
            process.currentDirectoryURL = FileManager.default.temporaryDirectory
            process.standardOutput = output; process.standardError = FileHandle.nullDevice; process.standardInput = FileHandle.nullDevice
            guard (try? process.run()) != nil else { return nil }
            DispatchQueue.global().asyncAfter(deadline: .now() + timeout) { ClaudeRunner.end(process) }
            let data = output.fileHandleForReading.readDataToEndOfFile()
            process.waitUntilExit()
            return process.terminationStatus == 0 ? OpenSessions.ids(from: data) : nil
        }.value
    }
}

/// The real thing: ~/.claude/projects for the list, `claude` for the rest.
public final class ClaudeCodeBackend: CodeBackend, @unchecked Sendable {
    private let runner: ClaudeRunner?
    private let projects: URL

    public init(executable: URL? = ClaudeRunner.findExecutable(),
                projects: URL = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")) {
        runner = executable.map { ClaudeRunner(executable: $0) }; self.projects = projects
    }

    public var isInstalled: Bool { runner != nil }
    public func loadRooms() async -> [CodeRoom] { await Task.detached { [projects] in RoomReader.rooms(under: projects) }.value }
    public func openSessionIDs() async -> Set<String>? { await runner.map { OpenSessions(executable: $0.executable) }?.read() ?? nil }
    public func folderExists(_ path: String) -> Bool { var d: ObjCBool = false; return FileManager.default.fileExists(atPath: path, isDirectory: &d) && d.boolValue }
    public func stopAll() { runner?.stopAll() }
    public var runningCount: Int { runner?.runningCount ?? 0 }

    public func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult {
        guard let runner else { return RunResult(text: "Claude Code is not installed.", isError: true, launched: false) }
        return await runner.run(request, progress: progress)
    }
}
