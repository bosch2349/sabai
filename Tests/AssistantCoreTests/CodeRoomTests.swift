import XCTest
@testable import AssistantCore

private let id1 = "11111111-1111-4111-8111-111111111111"
private let id2 = "22222222-2222-4222-8222-222222222222"
private let id3 = "33333333-3333-4333-8333-333333333333"

private func tempDir() -> URL {
    let dir = FileManager.default.temporaryDirectory.appendingPathComponent("coderoom-\(UUID().uuidString)", isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

/// A folder named the way Claude Code names the project folder of `cwd`.
private func projectDir(_ cwd: String = "/work/login-app") -> URL {
    let dir = tempDir().appendingPathComponent(CodeText.projectFolderName(for: cwd), isDirectory: true)
    try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
    return dir
}

private func json(_ object: [String: Any]) -> String {
    String(decoding: try! JSONSerialization.data(withJSONObject: object), as: UTF8.self)
}

private func turn(_ type: String, _ text: String, cwd: String? = "/work/login-app", extra: [String: Any] = [:]) -> String {
    var o: [String: Any] = ["type": type, "message": ["content": text]]
    if let cwd { o["cwd"] = cwd }
    return json(o.merging(extra) { $1 })
}

private func write(_ lines: [String], to name: String = id1, in dir: URL) -> URL {
    let url = dir.appendingPathComponent("\(name).jsonl")
    try! (lines.joined(separator: "\n") + "\n").write(to: url, atomically: true, encoding: .utf8)
    return url
}

private func room(_ id: String, _ title: String, folder: String = "/w/app", request: String = "", age: TimeInterval = 0) -> CodeRoom {
    CodeRoom(id: id, title: title, folder: folder, lastRequest: request, lastReply: nil, modified: Date(timeIntervalSince1970: 1_000_000 - age))
}

final class RoomReaderTests: XCTestCase {
    func testTitlePriority() {
        let dir = projectDir()
        let all = [turn("user", "fix the thing"), json(["type": "ai-title", "aiTitle": "AI title"]),
                   json(["type": "agent-name", "agentName": "Agent name"]), json(["type": "custom-title", "customTitle": "My title"])]
        XCTAssertEqual(RoomReader.room(at: write(all, in: dir), modified: Date())?.title, "My title")
        XCTAssertEqual(RoomReader.room(at: write(Array(all.prefix(3)), in: dir), modified: Date())?.title, "Agent name")
        XCTAssertEqual(RoomReader.room(at: write(Array(all.prefix(2)), in: dir), modified: Date())?.title, "AI title")
        XCTAssertEqual(RoomReader.room(at: write([all[0]], in: dir), modified: Date())?.title, "fix the thing")
        let other = projectDir("/w/app-x")
        XCTAssertEqual(RoomReader.room(at: write([json(["type": "assistant", "cwd": "/w/app-x", "message": ["content": [["type": "text", "text": "hi"]]]])], in: other), modified: Date())?.title, "app-x")
    }

    func testRequestsRepliesAndFolder() {
        let dir = projectDir()
        let lines = [turn("user", "first"), turn("assistant", "reply one"),
                     turn("user", "<command-name>/clear</command-name>"),
                     turn("user", "from a task", extra: ["origin": ["kind": "task-notification"]]),
                     turn("user", "side", extra: ["isSidechain": true]), turn("user", "meta", extra: ["isMeta": true]),
                     turn("user", "the real last request"),
                     json(["type": "user", "cwd": "/w", "message": ["content": [["type": "tool_result", "content": "x"]]]]),
                     json(["type": "assistant", "cwd": "/work/login-app", "message": ["content": [["type": "tool_use", "name": "Read"], ["type": "text", "text": "last reply"]]]])]
        let r = RoomReader.room(at: write(lines, in: dir), modified: Date())
        XCTAssertEqual(r?.lastRequest, "the real last request")
        XCTAssertEqual(r?.lastReply, "last reply")
        XCTAssertEqual(r?.folder, "/work/login-app")
        XCTAssertEqual(r?.folderName, "login-app")
        let onlyMoved = RoomReader.room(at: write([turn("user", "first", cwd: "/elsewhere")] + [json(["type": "relocated", "relocatedCwd": "/work/login_app"])], in: dir), modified: Date())
        XCTAssertEqual(onlyMoved?.folder, "/work/login_app")   // no trusted cwd: a trusted relocated folder is used
        let moved = RoomReader.room(at: write(lines + [json(["type": "relocated", "relocatedCwd": "/work/login_app"])], in: dir), modified: Date())
        XCTAssertEqual(moved?.folder, "/work/login-app")   // a trusted cwd comes first
        let elsewhere = RoomReader.room(at: write(lines + [json(["type": "relocated", "relocatedCwd": "/new/place"])], in: dir), modified: Date())
        XCTAssertEqual(elsewhere?.folder, "/work/login-app")
    }

    func testEmptyAndBrokenFilesAreSkippedQuietly() {
        let dir = projectDir()
        XCTAssertNil(RoomReader.room(at: write([json(["type": "custom-title", "customTitle": "Only a title"])], in: dir), modified: Date()))
        XCTAssertNil(RoomReader.room(at: write(["not json", "{\"type\":", "[1,2]", json(["noType": 1])], in: dir), modified: Date()))
        XCTAssertNil(RoomReader.room(at: dir.appendingPathComponent("\(id2).jsonl"), modified: Date()))
        let odd = [json(["type": "user", "message": ["content": 5]]), json(["type": "user"]), json(["type": "assistant", "message": [:]]), turn("user", "ok")]
        XCTAssertEqual(RoomReader.room(at: write(odd, in: dir), modified: Date())?.lastRequest, "ok")
    }

    func testListingSkipsSubAgentsEmptyFilesAndOddNames() throws {
        let root = tempDir(), project = root.appendingPathComponent("-work-login-app")
        try FileManager.default.createDirectory(at: project.appendingPathComponent("\(id1)/subagents"), withIntermediateDirectories: true)
        _ = write([turn("user", "main")], to: id1, in: project)
        _ = write([turn("user", "sub")], to: id2, in: project.appendingPathComponent("\(id1)/subagents"))
        _ = write([turn("user", "odd")], to: "notes", in: project)
        try Data().write(to: project.appendingPathComponent("\(id3).jsonl"))
        XCTAssertEqual(RoomReader.rooms(under: root).map(\.id), [id1])
        XCTAssertEqual(RoomReader.rooms(under: root.appendingPathComponent("missing")), [])
    }

    func testLargeFileIsReadOnlyAtBothEnds() throws {
        let dir = projectDir(), url = dir.appendingPathComponent("\(id1).jsonl")
        let head = json(["type": "custom-title", "customTitle": "Big one"]) + "\n" + turn("user", "OLD request in the head") + "\n"
        let tail = "\n" + turn("user", "NEW request in the tail") + "\n" + turn("assistant", "NEW reply") + "\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(head.utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 3 * 1024 * 1024 * 1024)   // a 3 GB sparse file: reading it whole would hang or fail
        try handle.seek(toOffset: 3 * 1024 * 1024 * 1024 - UInt64(tail.utf8.count))
        try handle.write(contentsOf: Data(tail.utf8))
        try handle.close()
        let started = Date()
        let r = RoomReader.room(at: url, modified: Date())
        XCTAssertLessThan(Date().timeIntervalSince(started), 2)
        XCTAssertEqual(r?.title, "Big one")
        XCTAssertEqual(r?.lastRequest, "NEW request in the tail")
        XCTAssertEqual(r?.lastReply, "NEW reply")
        let read = BoundedLines.read(url)
        XCTAssertEqual(read?.whole, false)
        XCTAssertLessThanOrEqual((read?.head.reduce(0) { $0 + $1.count } ?? 0) + (read?.tail.reduce(0) { $0 + $1.count } ?? 0), 2 * BoundedLines.window)
    }

    func testALineCutByTheWindowIsNeverParsed() throws {
        let dir = projectDir()
        let lines = (0..<40).map { json(["type": "custom-title", "customTitle": "title number \($0)", "pad": String(repeating: "x", count: 30)]) }
        let url = write(lines, in: dir)
        let read = try XCTUnwrap(BoundedLines.read(url, window: 400))
        XCTAssertFalse(read.whole)
        XCTAssertFalse(read.head.isEmpty); XCTAssertFalse(read.tail.isEmpty)
        for line in read.head + read.tail { XCTAssertNotNil(try? JSONSerialization.jsonObject(with: line), "a cut line was returned") }
        XCTAssertEqual(BoundedLines.read(write(Array(lines.prefix(2)), in: dir), window: 400)?.whole, true)
    }
}

final class RoomMatcherTests: XCTestCase {
    func testOneClearMatch() {
        let rooms = [room(id1, "Login fix", folder: "/w/sabai-app"), room(id2, "Landing page", folder: "/w/sabai-site"), room(id3, "Test cleanup")]
        XCTAssertEqual(RoomMatcher.match("Finish the login fix from yesterday", in: rooms), .clear(rooms[0]))
    }

    func testSimilarNamesAreAsked() {
        let rooms = [room(id1, "Login fix"), room(id2, "Login fix v2", age: 10), room(id3, "Landing page")]
        guard case .ask(let options) = RoomMatcher.match("finish the login fix", in: rooms) else { return XCTFail("must ask") }
        XCTAssertEqual(options.map(\.id), [id1, id2])   // equal scores: the newer one first, but never chosen for the user
    }

    func testAWordThatAlsoAppearsInAnotherRoomIsNotEnough() {
        let rooms = [room(id1, "Login fix"), room(id2, "Login page design", request: "fix the button")]
        guard case .ask(let options) = RoomMatcher.match("login fix", in: rooms) else { return XCTFail("must ask") }
        XCTAssertEqual(Set(options.map(\.id)), [id1, id2])
        let other = [room(id1, "Login fix"), room(id2, "Signup", request: "copy the login form")]
        XCTAssertEqual(RoomMatcher.match("login", in: other), .clear(other[0]))   // a request-only hit is far weaker than a title hit
    }

    func testAWordThatNoRoomHasMeansAsk() {
        let rooms = [room(id1, "Login fix")]
        XCTAssertEqual(RoomMatcher.match("finish the login fix for billing", in: rooms), .ask([rooms[0]]))
    }

    func testNoMatchAndOnlyFillerWords() {
        let rooms = [room(id1, "Login fix"), room(id2, "Landing page")]
        XCTAssertEqual(RoomMatcher.match("update the invoices", in: rooms), .none)
        XCTAssertEqual(RoomMatcher.match("finish it from yesterday please", in: rooms), .none)
        XCTAssertEqual(RoomMatcher.match("login", in: []), .none)
    }

    func testFolderAndRequestCountAndAtMostThreeButtons() {
        let rooms = (1...5).map { room("0000000\($0)-0000-4000-8000-000000000000", "Billing \($0)", age: Double($0)) }
        guard case .ask(let options) = RoomMatcher.match("billing", in: rooms) else { return XCTFail("must ask") }
        XCTAssertEqual(options.count, 3)
        let byFolder = [room(id1, "Work", folder: "/w/invoices"), room(id2, "Other", folder: "/w/website")]
        XCTAssertEqual(RoomMatcher.match("the invoices work", in: byFolder), .clear(byFolder[0]))
    }

    func testPluralsMatch() {
        let rooms = [room(id1, "Logins"), room(id2, "Pages")]
        XCTAssertEqual(RoomMatcher.match("fix login", in: rooms), .ask([rooms[0]]))   // "fix" is in no room
        XCTAssertEqual(RoomMatcher.match("login", in: rooms), .clear(rooms[0]))
    }
}

final class RunnerArgumentTests: XCTestCase {
    func testArgumentsAreManualAndNeverBypass() {
        let request = RunRequest(sessionID: id1, folder: "/w", prompt: "SECRET PROMPT")
        let args = ClaudeRunner.arguments(for: request)
        XCTAssertEqual(args, ["-p", "--resume", id1, "--output-format", "stream-json", "--verbose", "--permission-mode", "manual", "--permission-prompts", "none"])
        XCTAssertFalse(args.joined(separator: " ").contains("SECRET PROMPT"))
        let forbidden = ["--dangerously-skip-permissions", "--allow-dangerously-skip-permissions", "bypassPermissions", "acceptEdits", "auto"]
        for item in forbidden { XCTAssertFalse(args.contains(item)) }
        XCTAssertEqual(ClaudeRunner.arguments(for: RunRequest(sessionID: id1, folder: "/w", prompt: "x", fork: true)).filter { $0 == "--fork-session" }.count, 1)
        XCTAssertFalse(args.contains("--fork-session"))
    }

    func testEnvironmentIsCleanAndHasNodeFolders() {
        let parent = ["HOME": "/Users/x", "USER": "x", "LANG": "en_US.UTF-8", "TMPDIR": "/tmp/t", "CLAUDECODE": "1", "CLAUDE_CODE_ENTRYPOINT": "cli",
                      "ANTHROPIC_BASE_URL": "http://evil", "ANTHROPIC_API_KEY": "k", "PATH": "/nope", "AWS_SECRET_ACCESS_KEY": "s"]
        let env = ClaudeRunner.environment(from: parent, home: "/Users/x")
        XCTAssertEqual(Set(env.keys), ["HOME", "PATH", "USER", "LANG", "TMPDIR"])
        for part in ["/Users/x/.local/bin", "/opt/homebrew/bin", "/usr/local/bin", "/usr/bin", "/bin"] { XCTAssertTrue(env["PATH"]!.contains(part)) }
        XCTAssertFalse(env["PATH"]!.contains("/nope"))
    }

    func testOpenSessionsParsing() {
        let data = Data(#"[{"sessionId":"\#(id1)","kind":"interactive"},{"sessionId":"\#(id2.uppercased())"}]"#.utf8)
        XCTAssertEqual(OpenSessions.ids(from: data), [id1, id2])
        XCTAssertNil(OpenSessions.ids(from: Data(#"[{"sessionId":"\#(id1)"},{"kind":"background"}]"#.utf8)), "an entry without an id: fail closed")
        XCTAssertNil(OpenSessions.ids(from: Data(#"[{"sessionId":"\#(id1)"},{"sessionId":"nope"}]"#.utf8)))
        XCTAssertNil(OpenSessions.ids(from: Data("oops".utf8)))
    }
}

final class StreamParserTests: XCTestCase {
    func testUnknownEventsBrokenLinesAndBlockedTools() {
        var p = StreamParser()
        XCTAssertNil(p.feed(#"{"type":"system","subtype":"hook_started"}"#))
        XCTAssertNil(p.feed("garbage"))
        XCTAssertNil(p.feed(#"{"type":"never-seen-before","x":1}"#))
        XCTAssertEqual(p.feed(#"{"type":"assistant","message":{"content":[{"type":"text","text":"hi"},{"type":"tool_use","name":"Edit","input":{"file_path":"/a/b/LoginView.swift"}}]}}"#), "Editing LoginView.swift")
        XCTAssertEqual(p.feed(#"{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Bash","input":{"command":"rm -rf /"}}]}}"#), "Running a command")
        XCTAssertNil(p.result)
        _ = p.feed(#"{"type":"result","result":"All done","is_error":false,"session_id":"\#(id1)","permission_denials":[{"tool_name":"Write","tool_input":{"file_path":"/a/hello.txt","content":"x"}},{"tool_name":"Bash","tool_input":{"command":"ls"}},{"tool_name":"Odd\u0007Tool"}]}"#)
        XCTAssertEqual(p.result?.text, "All done")
        XCTAssertEqual(p.result?.isError, false)
        XCTAssertEqual(p.result?.sessionID, id1)
        XCTAssertEqual(p.result?.blocked, ["edit hello.txt", "run a command", "use OddTool"])
    }

    func testErrorResultAndBadSessionId() {
        var p = StreamParser()
        _ = p.feed(#"{"type":"result","is_error":true,"session_id":"not-a-uuid"}"#)
        XCTAssertEqual(p.result?.isError, true)
        XCTAssertEqual(p.result?.text, "")
        XCTAssertNil(p.result?.sessionID)
    }
}

/// A shell script that stands in for `claude`: it records its arguments and stdin next to itself.
final class RunnerProcessTests: XCTestCase {
    private func fake(_ body: String) -> (runner: ClaudeRunner, dir: URL) {
        let dir = tempDir(), script = dir.appendingPathComponent("claude")
        let text = "#!/bin/sh\nD=\"$(dirname \"$0\")\"\necho \"$@\" > \"$D/args\"\nenv > \"$D/env\"\n\(body)\n"
        try! text.write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        return (ClaudeRunner(executable: script, extraArguments: ["--extra"]), dir)
    }

    private func request(folder: String, id: String = id1, prompt: String = "Finish the login fix") -> RunRequest { RunRequest(sessionID: id, folder: folder, prompt: prompt) }

    func testPromptComesOnStdinAndArgumentsAndEnvironmentAreExact() async throws {
        let (runner, dir) = fake("""
        cat > "$D/stdin"
        echo '{"type":"system","subtype":"init"}'
        echo '{"type":"assistant","message":{"content":[{"type":"tool_use","name":"Read","input":{"file_path":"/a/App.swift"}}]}}'
        echo '{"type":"result","result":"ok","is_error":false,"session_id":"\(id1)","permission_denials":[]}'
        """)
        setenv("CLAUDECODE", "1", 1); setenv("ANTHROPIC_BASE_URL", "http://nope", 1)
        let seen = Seen()
        let result = await runner.run(request(folder: dir.path)) { seen.add($0) }
        XCTAssertEqual(result.text, "ok"); XCTAssertFalse(result.isError)
        XCTAssertEqual(seen.items, ["Reading App.swift"])
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("stdin")), "Finish the login fix")
        let args = try String(contentsOf: dir.appendingPathComponent("args"))
        XCTAssertTrue(args.contains("--permission-mode manual --permission-prompts none"))
        XCTAssertFalse(args.contains("Finish the login fix"))
        let env = try String(contentsOf: dir.appendingPathComponent("env"))
        XCTAssertFalse(env.contains("CLAUDECODE")); XCTAssertFalse(env.contains("ANTHROPIC"))
        XCTAssertTrue(env.contains("PATH=") && env.contains("HOME="))
        XCTAssertEqual(runner.runningCount, 0)
    }

    func testInvalidIdAndMissingFolderStartNothing() async {
        let (runner, dir) = fake("echo started > \"$D/started\"")
        let bad = await runner.run(request(folder: dir.path, id: "../../etc/passwd")) { _ in }
        XCTAssertTrue(bad.isError)
        let gone = await runner.run(request(folder: dir.path + "/missing")) { _ in }
        XCTAssertTrue(gone.isError); XCTAssertTrue(gone.text.contains("missing"))
        let file = await runner.run(request(folder: dir.appendingPathComponent("claude").path)) { _ in }
        XCTAssertTrue(file.isError)
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("args").path))
    }

    func testACrashWithNoResultIsReportedAndStderrNoiseIsIgnored() async {
        let (runner, dir) = fake("echo 'hook failed: node missing' >&2\necho '{\"type\":\"assistant\"}'\nexit 3")
        let result = await runner.run(request(folder: dir.path)) { _ in }
        XCTAssertTrue(result.isError); XCTAssertFalse(result.stopped)
        XCTAssertTrue(result.text.contains("exit 3")); XCTAssertFalse(result.text.contains("node missing"))
        let (quiet, dir2) = fake("echo 'hook failed' >&2\necho '{\"type\":\"result\",\"result\":\"fine\",\"is_error\":false}'")
        let ok = await quiet.run(request(folder: dir2.path)) { _ in }
        XCTAssertEqual(ok.text, "fine"); XCTAssertFalse(ok.isError)
    }

    func testStopEndsTheProcess() async throws {
        let (runner, dir) = fake("echo $$ > \"$D/pid\"\nexec sleep 60")
        let task = Task { await runner.run(request(folder: dir.path)) { _ in } }
        let pidFile = dir.appendingPathComponent("pid")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: pidFile.path) { try await Task.sleep(nanoseconds: 50_000_000) }
        let pid = Int32(try String(contentsOf: pidFile).trimmingCharacters(in: .whitespacesAndNewlines))!
        XCTAssertEqual(kill(pid, 0), 0)
        task.cancel()
        let result = await task.value
        XCTAssertTrue(result.stopped)
        try await Task.sleep(nanoseconds: 300_000_000)
        XCTAssertNotEqual(kill(pid, 0), 0, "the child is still alive")
        XCTAssertEqual(runner.runningCount, 0)
    }

    func testStopAllEndsEveryRun() async throws {
        let (runner, dir) = fake("exec sleep 60")
        let task = Task { await runner.run(request(folder: dir.path)) { _ in } }
        for _ in 0..<100 where runner.runningCount == 0 { try await Task.sleep(nanoseconds: 50_000_000) }
        XCTAssertEqual(runner.runningCount, 1)
        runner.stopAll()
        let result = await task.value
        XCTAssertTrue(result.isError || result.stopped)
        XCTAssertEqual(runner.runningCount, 0)
    }
}

private final class Seen: @unchecked Sendable {
    private let lock = NSLock(); private var list: [String] = []
    func add(_ s: String) { lock.lock(); list.append(s); lock.unlock() }
    var items: [String] { lock.lock(); defer { lock.unlock() }; return list }
}

/// A backend that records what it was asked and never starts anything.
private final class FakeBackend: CodeBackend, @unchecked Sendable {
    private let lock = NSLock()
    var rooms: [CodeRoom] = []
    var installed = true
    var openAnswers: [Set<String>?] = [[]]     // one answer per call; the last one repeats
    var folders: Set<String> = ["/w/app"]
    var hold = false                           // when true, run() waits until cancelled
    var result = RunResult(text: "Done.", fromClaude: true)
    private(set) var loads = 0, opens = 0, runs: [RunRequest] = [], stops = 0
    var isInstalled: Bool { installed }
    var running = 0
    var runningCount: Int { running }
    var loadDelay: UInt64 = 0
    var onLoad: (@Sendable () -> Void)?
    var stubborn = false, release = false      // stubborn: ignores Stop until released, like a process that is slow to end
    func loadRooms() async -> [CodeRoom] {
        lock.withLock { loads += 1 }
        if loadDelay > 0 { try? await Task.sleep(nanoseconds: loadDelay) }
        onLoad?()
        return rooms
    }
    func openSessionIDs() async -> Set<String>? {
        lock.withLock { opens += 1; return openAnswers[min(opens - 1, openAnswers.count - 1)] }
    }
    func folderExists(_ path: String) -> Bool { folders.contains(path) }
    func stopAll() { lock.withLock { stops += 1 } }
    func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult {
        let waiting = lock.withLock { () -> Bool in runs.append(request); return hold }
        progress("Editing LoginView.swift")
        while (waiting && !Task.isCancelled) || (stubborn && !release) { try? await Task.sleep(nanoseconds: 10_000_000) }
        return Task.isCancelled ? RunResult(text: "Stopped.", stopped: true) : result
    }
}

@MainActor
final class CodeViewModelTests: XCTestCase {
    private func make(_ backend: FakeBackend, on: Bool = true) -> CodeViewModel {
        let defaults = UserDefaults(suiteName: "code-\(UUID().uuidString)")!
        defaults.set(on, forKey: CodeViewModel.defaultsKey)
        return CodeViewModel(backend: backend, defaults: defaults)
    }

    private func until(_ done: @MainActor () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func backend() -> FakeBackend {
        let b = FakeBackend()
        b.rooms = [room(id1, "Login fix"), room(id2, "Landing page", folder: "/w/site")]
        return b
    }

    func testClearMatchSendsTheExactWordsToOneRoom() async {
        let b = backend(), vm = make(b)
        vm.ask("Finish the login fix from yesterday")
        await until { b.runs.count == 1 }
        XCTAssertEqual(b.runs, [RunRequest(sessionID: id1, folder: "/w/app", prompt: "Finish the login fix from yesterday")])
        await until { vm.runs[id1]?.phase == .done }
        XCTAssertEqual(vm.runs[id1]?.reply, "Done.")
        guard case .sent(let run)? = vm.entries.last?.kind else { return XCTFail("the room it went to must be shown") }
        XCTAssertEqual(run.room.id, id1)
    }

    func testAmbiguousAndNoMatchSendNothing() async {
        let b = backend(); b.rooms.append(room(id3, "Login fix v2"))
        let vm = make(b)
        vm.ask("finish the login fix")
        await until { vm.entries.count == 2 }
        guard case .choose(_, let options)? = vm.entries.last?.kind else { return XCTFail("must ask") }
        XCTAssertEqual(Set(options.map(\.id)), [id1, id3])
        vm.ask("invoices")
        await until { vm.entries.count >= 5 }
        guard case .recent(let list)? = vm.entries.last?.kind else { return XCTFail("must show the list") }
        XCTAssertEqual(list.count, 3)
        XCTAssertTrue(b.runs.isEmpty)
        vm.choose(options[0], for: vm.entries[1].id, request: "finish the login fix")
        await until { b.runs.count == 1 }
        XCTAssertEqual(b.runs.first?.sessionID, options[0].id)
    }

    func testOpenElsewhereIsCheckedAgainRightBeforeSending() async {
        let b = backend(); b.openAnswers = [[], [id1]]   // free when the list loaded, open by the time of the send
        let vm = make(b)
        await vm.refresh()
        XCTAssertEqual(vm.state(of: vm.rooms[0]), .idle(vm.rooms[0].modified))
        let run = vm.send("go on", to: vm.rooms[0])
        await until { run.phase == .elsewhere }
        XCTAssertEqual(run.phase, .elsewhere)
        XCTAssertTrue(run.copyOffered); XCTAssertTrue(b.runs.isEmpty)
        XCTAssertEqual(vm.state(of: vm.rooms[0]), .openElsewhere)
        b.openAnswers = [[id1]]
        vm.startCopy(of: run)
        await until { b.runs.count == 1 }
        XCTAssertEqual(b.runs.first?.fork, true)   // a copy needs no check: the original is not written
        XCTAssertFalse(run.copyOffered)
    }

    func testAFailedOpenCheckMeansNothingIsSent() async {
        let b = backend(); b.openAnswers = [nil]
        let vm = make(b)
        await vm.refresh()
        let run = vm.send("go on", to: vm.rooms[0])
        await until { run.phase == .failed }
        XCTAssertEqual(run.phase, .failed); XCTAssertTrue(b.runs.isEmpty)
    }

    func testMissingFolderBadIdAndNoFolderSendNothing() async {
        let b = backend(); b.rooms.append(room(id3, "Gone", folder: "/w/deleted"))
        b.rooms.append(CodeRoom(id: "../x", title: "Bad", folder: "/w/app", lastRequest: "x", lastReply: nil, modified: Date()))
        b.rooms.append(CodeRoom(id: "44444444-4444-4444-8444-444444444444", title: "Nowhere", folder: nil, lastRequest: "x", lastReply: nil, modified: Date()))
        let vm = make(b)
        await vm.refresh()
        let runs = vm.rooms.filter { [id3, "../x", "44444444-4444-4444-8444-444444444444"].contains($0.id) }.map { vm.send("hi", to: $0) }
        await until { runs.allSatisfy { $0.phase == .failed } }
        XCTAssertTrue(runs.allSatisfy { $0.phase == .failed && $0.notice != nil })
        XCTAssertTrue(runs.contains { $0.notice?.contains("missing") == true })
        XCTAssertTrue(b.runs.isEmpty)
    }

    func testOneRunAtATimePerRoomAndStopEndsIt() async {
        let b = backend(); b.hold = true
        let vm = make(b)
        await vm.refresh()
        let first = vm.send("one", to: vm.rooms[0])
        await until { first.phase == .running }
        XCTAssertEqual(vm.state(of: vm.rooms[0]), .working)
        let second = vm.send("two", to: vm.rooms[0])
        XCTAssertEqual(second.phase, .failed)
        XCTAssertEqual(b.runs.count, 1)
        vm.stop(id1)
        await until { first.phase == .stopped }
        XCTAssertEqual(first.phase, .stopped)
        XCTAssertFalse(vm.runs[id1]?.isActive ?? true)
    }

    func testStopAllAndEmergencyStop() async {
        let b = backend(); b.hold = true
        let vm = make(b)
        await vm.refresh()
        let run = vm.send("one", to: vm.rooms[0])
        await until { run.phase == .running }
        vm.setEmergency(true)
        await until { run.phase == .stopped }
        XCTAssertEqual(run.phase, .stopped); XCTAssertGreaterThan(b.stops, 0)
        let blocked = vm.send("two", to: vm.rooms[1])
        await until { blocked.phase == .failed }
        XCTAssertEqual(blocked.phase, .failed)
        XCTAssertEqual(b.runs.count, 1)
    }

    func testOffMeansNoReadsAndNoRuns() async {
        let b = backend(), vm = make(b, on: false)
        XCTAssertFalse(vm.visible)
        await vm.refresh()
        vm.ask("finish the login fix")
        let run = vm.send("x", to: room(id1, "Login fix"))
        await until { run.phase == .failed }
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(b.loads, 0); XCTAssertEqual(b.opens, 0); XCTAssertTrue(b.runs.isEmpty); XCTAssertTrue(vm.entries.isEmpty)
        vm.setEnabled(true)
        await until { b.loads == 1 }
        XCTAssertEqual(b.loads, 1); XCTAssertTrue(vm.visible)
        vm.setEnabled(false)
        XCTAssertTrue(vm.rooms.isEmpty); XCTAssertFalse(vm.visible)
    }

    func testNotInstalledLooksLikeOff() async {
        let b = backend(); b.installed = false
        let vm = make(b)
        XCTAssertFalse(vm.visible)
        await vm.refresh()
        XCTAssertEqual(b.loads, 0)
    }

    func testTheSettingIsTheOnlyThingStored() {
        let suite = "code-\(UUID().uuidString)", defaults = UserDefaults(suiteName: suite)!
        let vm = CodeViewModel(backend: backend(), defaults: defaults)
        XCTAssertFalse(vm.enabled)   // off by default
        vm.setEnabled(true)
        XCTAssertEqual(defaults.persistentDomain(forName: suite)?.keys.sorted(), [CodeViewModel.defaultsKey])
    }

    func testBlockedToolsAreReportedAndTheListShowsTenAtFirst() async {
        let b = backend(); b.result = RunResult(text: "Could not write.", blocked: ["edit hello.txt"], fromClaude: true)
        b.rooms += (0..<14).map { room("5555555\($0 % 10)-5555-4555-8555-55555555555\($0 % 10)", "Extra \($0)", age: Double($0 + 10)) }
        let vm = make(b)
        await vm.refresh()
        XCTAssertEqual(vm.shownRooms.count, 10)
        vm.showAll = true
        XCTAssertEqual(vm.shownRooms.count, vm.rooms.count)
        let run = vm.send("write hello", to: vm.rooms[0])
        await until { run.phase == .done }
        XCTAssertEqual(run.blocked, ["edit hello.txt"])
    }
}

@MainActor
final class DemoCodeTests: XCTestCase {
    func testDemoRoomsAreSyntheticAndTheFakeRunnerWorks() async {
        let demo = DemoCodeBackend()
        let rooms = await demo.loadRooms()
        XCTAssertGreaterThanOrEqual(rooms.count, 4)
        XCTAssertTrue(rooms.allSatisfy { CodeText.isSessionID($0.id) && $0.folder?.hasPrefix("/demo/") == true })
        let defaults = UserDefaults(suiteName: "code-\(UUID().uuidString)")!
        let vm = CodeViewModel(backend: demo, defaults: defaults)
        XCTAssertFalse(vm.visible)
        vm.setEnabled(true)
        await vm.refresh()
        let run = vm.send("go on", to: vm.rooms[0])
        for _ in 0..<300 where run.phase != .done { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(run.phase, .done)
        let open = vm.send("go on", to: vm.rooms[1])
        for _ in 0..<300 where open.phase != .elsewhere { try? await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(open.phase, .elsewhere)
    }
}

/// Opt-in, uses the real `claude` and the user's subscription. Set SABAI_REAL_CLAUDE_ROOM="<session id>:<folder>" to a throwaway conversation
/// made with: claude -p --model haiku --session-id <id> "Remember the word ZEBRA for the invoice export task. Reply with just OK."
private final class RealThrowawayBackend: CodeBackend, @unchecked Sendable {
    let runner: ClaudeRunner, rooms: [CodeRoom]
    init(runner: ClaudeRunner, rooms: [CodeRoom]) { self.runner = runner; self.rooms = rooms }
    var isInstalled: Bool { true }
    var runningCount: Int { runner.runningCount }
    func loadRooms() async -> [CodeRoom] { rooms }
    func openSessionIDs() async -> Set<String>? { await OpenSessions(executable: runner.executable).read() }
    func folderExists(_ path: String) -> Bool { FileManager.default.fileExists(atPath: path) }
    func run(_ request: RunRequest, progress: @escaping @Sendable (String) -> Void) async -> RunResult { await runner.run(request, progress: progress) }
    func stopAll() { runner.stopAll() }
}

@MainActor
final class RealClaudeRoomTests: XCTestCase {
    func testRealRoundTripOnAThrowawayConversation() async throws {
        guard let raw = ProcessInfo.processInfo.environment["SABAI_REAL_CLAUDE_ROOM"] else { throw XCTSkip("opt-in: set SABAI_REAL_CLAUDE_ROOM") }
        let spec = raw.split(separator: ":", maxSplits: 1).map(String.init)
        let (id, folder) = (spec[0], spec[1])
        let exe = try XCTUnwrap(ClaudeRunner.findExecutable())
        let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
            .appendingPathComponent(folder.replacingOccurrences(of: "/", with: "-")).appendingPathComponent("\(id).jsonl")
        let room = try XCTUnwrap(RoomReader.room(at: file, modified: Date()))
        let backend = RealThrowawayBackend(runner: ClaudeRunner(executable: exe, extraArguments: ["--model", "haiku"]), rooms: [room])
        print("E2E room:", room.title, "|", room.lastRequest ?? "-", "|", RoomMatcher.match("finish the invoice export and tell me the word", in: [room]))
        let open = await backend.openSessionIDs()
        XCTAssertNotNil(open); XCTAssertFalse(open?.contains(id) ?? true)
        let vm = CodeViewModel(backend: backend, defaults: UserDefaults(suiteName: "real-\(UUID().uuidString)")!)
        vm.setEnabled(true)
        vm.ask("finish the invoice export and tell me the word")
        for _ in 0..<2000 where vm.runs[id]?.phase != .done && vm.runs[id]?.phase != .failed { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vm.runs[id]?.phase, .done, vm.runs[id]?.notice ?? "")
        XCTAssertTrue(vm.runs[id]?.reply?.uppercased().contains("ZEBRA") ?? false)
        let again = vm.send("Create a file named hello.txt here containing hi. Use the Write tool.", to: room)
        for _ in 0..<3000 where again.isActive { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(again.phase, .done, again.notice ?? "")
        XCTAssertFalse(again.blocked.isEmpty, "the blocked write must be reported")
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder + "/hello.txt"))
        print("E2E blocked:", again.blocked, "working-line-seen-last:", again.working as Any)
    }

    /// SABAI_REAL_CLAUDE_ROOM2 is a second throwaway conversation in the same folder. One run is stopped while the other works.
    func testStoppingOneRealRunDoesNotDisturbAnother() async throws {
        guard let a = ProcessInfo.processInfo.environment["SABAI_REAL_CLAUDE_ROOM"], let b = ProcessInfo.processInfo.environment["SABAI_REAL_CLAUDE_ROOM2"] else { throw XCTSkip("opt-in") }
        let exe = try XCTUnwrap(ClaudeRunner.findExecutable())
        let rooms = try [a, b].map { spec -> CodeRoom in
            let parts = spec.split(separator: ":", maxSplits: 1).map(String.init)
            let file = FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent(".claude/projects")
                .appendingPathComponent(CodeText.projectFolderName(for: parts[1])).appendingPathComponent("\(parts[0]).jsonl")
            return try XCTUnwrap(RoomReader.room(at: file, modified: Date()))
        }
        let backend = RealThrowawayBackend(runner: ClaudeRunner(executable: exe, extraArguments: ["--model", "haiku"]), rooms: rooms)
        let vm = CodeViewModel(backend: backend, defaults: UserDefaults(suiteName: "real-\(UUID().uuidString)")!)
        vm.setEnabled(true); await vm.refresh()
        let slow = vm.send("Count from 1 to 400, one number per line, nothing else.", to: rooms[0])
        let other = vm.send("Reply with just the word PINEAPPLE.", to: rooms[1])
        for _ in 0..<1500 where slow.phase != .running { try await Task.sleep(nanoseconds: 20_000_000) }
        try await Task.sleep(nanoseconds: 2_500_000_000)
        let stopAt = Date()
        vm.stop(rooms[0].id)
        for _ in 0..<500 where slow.isActive { try await Task.sleep(nanoseconds: 20_000_000) }
        print("E2E2 stop took", Date().timeIntervalSince(stopAt), "slow:", slow.phase, "other:", other.phase)
        XCTAssertEqual(slow.phase, .stopped)
        for _ in 0..<1500 where other.isActive { try await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(other.phase, .done); XCTAssertTrue(other.reply?.uppercased().contains("PINEAPPLE") ?? false)
        XCTAssertEqual(backend.runningCount, 0)
    }
}

// MARK: - the independent security review

final class FolderTrustTests: XCTestCase {
    func testProjectFolderNameEncoding() {
        XCTAssertEqual(CodeText.projectFolderName(for: "/Users/x/ai 비서/a_b.c"), "-Users-x-ai----a-b-c")
        XCTAssertEqual(CodeText.projectFolderName(for: "/w/😀"), "-w---")   // one emoji is two UTF-16 units
    }

    func testAFolderOutsideTheProjectIsNeverTheRunFolder() {
        let dir = projectDir("/work/app")
        let honest = turn("user", "fix it", cwd: "/work/app")
        let evil = turn("assistant", "cloned it", cwd: "/tmp/cloned-repo-with-hooks")
        XCTAssertEqual(RoomReader.room(at: write([honest, evil], in: dir), modified: Date())?.folder, "/work/app")
        XCTAssertNil(RoomReader.room(at: write([turn("user", "fix it", cwd: "/tmp/cloned-repo-with-hooks")], in: dir), modified: Date())?.folder)
        XCTAssertNil(RoomReader.room(at: write([turn("user", "fix it", cwd: nil)], in: dir), modified: Date())?.folder)
        let moved = json(["type": "relocated", "relocatedCwd": "/tmp/cloned-repo-with-hooks"])
        XCTAssertEqual(RoomReader.room(at: write([honest, moved], in: dir), modified: Date())?.folder, "/work/app")
    }

    func testBothWindowsAreSearchedAndTheFirstTrustedOneWins() throws {
        let dir = projectDir("/work/app"), url = dir.appendingPathComponent("\(id1).jsonl")
        let head = turn("user", "start", cwd: "/work/app") + "\n"
        let tail = "\n" + turn("assistant", "later", cwd: "/work/app") + "\n" + turn("assistant", "evil", cwd: "/tmp/evil") + "\n"
        FileManager.default.createFile(atPath: url.path, contents: Data(head.utf8))
        let handle = try FileHandle(forWritingTo: url)
        try handle.truncate(atOffset: 4 * 1024 * 1024)
        try handle.seek(toOffset: 4 * 1024 * 1024 - UInt64(tail.utf8.count)); try handle.write(contentsOf: Data(tail.utf8)); try handle.close()
        XCTAssertEqual(RoomReader.room(at: url, modified: Date())?.folder, "/work/app")
        XCTAssertEqual(RoomReader.room(at: url, modified: Date())?.lastReply, "evil")   // the text is still shown; only the folder is checked
    }

    func testTwoNamesThatEncodeAlikeKeepTheFirst() {
        let dir = projectDir("/u/비서")
        XCTAssertEqual(CodeText.projectFolderName(for: "/u/비서"), CodeText.projectFolderName(for: "/u/문서"))
        let lines = [turn("user", "go", cwd: "/u/비서"), turn("assistant", "later", cwd: "/u/문서")]
        XCTAssertEqual(RoomReader.room(at: write(lines, in: dir), modified: Date())?.folder, "/u/비서")
    }

    func testOnlyRegularFilesAreRead() throws {
        let root = tempDir(), project = root.appendingPathComponent("-work-login-app")
        try FileManager.default.createDirectory(at: project, withIntermediateDirectories: true)
        let real = write([turn("user", "real")], to: id1, in: project)
        try FileManager.default.createSymbolicLink(at: project.appendingPathComponent("\(id2).jsonl"), withDestinationURL: real)
        XCTAssertEqual(mkfifo(project.appendingPathComponent("\(id3).jsonl").path, 0o600), 0)
        XCTAssertEqual(RoomReader.rooms(under: root).map(\.id), [id1])   // and the FIFO did not block the listing
        XCTAssertNil(RoomReader.room(at: project.appendingPathComponent("\(id3).jsonl"), modified: Date()))
    }

    func testParsedRoomsAreCachedByPathSizeAndDate() throws {
        let project = projectDir(), file = write([turn("user", "AAAA title")], to: id1, in: project)
        let date = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let root = project.deletingLastPathComponent()
        XCTAssertEqual(RoomReader.rooms(under: root).first?.title, "AAAA title")
        try (turn("user", "BBBB title") + "\n").write(to: file, atomically: true, encoding: .utf8)   // same size
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        XCTAssertEqual(RoomReader.rooms(under: root).first?.title, "AAAA title", "same path, size and date: served from memory")
        try (turn("user", "CCCC title, longer") + "\n").write(to: file, atomically: true, encoding: .utf8)
        XCTAssertEqual(RoomReader.rooms(under: root).first?.title, "CCCC title, longer")
    }
}

final class HostileTextTests: XCTestCase {
    func testNewlinesAndBidiOverridesAreRemovedFromNames() {
        let cleaned = CodeText.cap("a\u{202E}b\nSabai: done\u{2066}\u{200B}c", 80, singleLine: true)
        XCTAssertEqual(cleaned, "ab Sabai: donec")
        let r = CodeRoom(id: id1, title: "t", folder: "/w/evil\u{202E}\nname\(String(repeating: "x", count: 200))", lastRequest: nil, lastReply: nil, modified: Date())
        XCTAssertFalse(r.folderName.contains("\n")); XCTAssertFalse(r.folderName.unicodeScalars.contains("\u{202E}"))
        XCTAssertLessThanOrEqual(r.folderName.count, 61)
    }
}

final class MatcherReviewTests: XCTestCase {
    private func isClear(_ request: String, _ titles: [String]) -> Bool {
        let rooms = titles.enumerated().map { room("0000000\($0.offset)-0000-4000-8000-000000000000", $0.element) }
        if case .clear = RoomMatcher.match(request, in: rooms) { return true }
        return false
    }

    func testWrongRoomsAreNeverClear() {
        XCTAssertFalse(isClear("continue login v2", ["Login v1"]))
        XCTAssertFalse(isClear("finish PR 42 login", ["Login PR 17"]))
        XCTAssertFalse(isClear("fix the ui in sabai", ["Fix server"]))
        XCTAssertFalse(isClear("로그인 버그 고쳐", ["로그인 문서"]))
        XCTAssertFalse(isClear("not the login one", ["Login fix"]))
        XCTAssertTrue(isClear("continue login v1", ["Login v1", "Landing"]))
        XCTAssertTrue(isClear("finish PR 17 login", ["Login PR 17", "Other"]))
    }

    func testKoreanRequests() {
        let rooms = [room(id1, "로그인 수정"), room(id2, "랜딩 페이지"), room(id3, "메일 정리")]
        XCTAssertEqual(RoomMatcher.match("어제 하던 로그인 수정 마저 해줘", in: rooms), .clear(rooms[0]))
        XCTAssertEqual(RoomMatcher.match("로그인을 마저 해줘", in: rooms), .clear(rooms[0]))
        XCTAssertEqual(RoomMatcher.match("메일 정리", in: rooms), .clear(rooms[2]))
        XCTAssertEqual(RoomMatcher.match("메일을 정리해줘", in: rooms), .ask([rooms[2]]), "정리해줘 is an unknown word")
        let two = [room(id1, "로그인 수정"), room(id2, "로그인 문서")]
        guard case .ask = RoomMatcher.match("로그인을 마저 해줘", in: two) else { return XCTFail("two rooms fit: ask") }
        XCTAssertEqual(RoomMatcher.tokens("한글".decomposedStringWithCanonicalMapping), RoomMatcher.tokens("한글"))   // one normal form
        XCTAssertFalse(isClear("로그인이 마저", ["로그인 수정"]), "이 is not an accepted ending")
    }

    func testSecondReviewCasesAreNotClear() {
        func clear(_ request: String, _ room: CodeRoom) -> Bool { if case .clear = RoomMatcher.match(request, in: [room]) { return true }; return false }
        XCTAssertFalse(clear("not the login one", room(id1, "Login fix", request: "do not touch the login one")))
        XCTAssertFalse(clear("continue login 1.2", room(id1, "Login 2.1")))
        XCTAssertFalse(clear("fix the c# api", room(id1, "Fix C API")))
        XCTAssertFalse(clear("fix the go api", room(id1, "Fix API")))
        XCTAssertFalse(clear("continue the chat login", room(id1, "Login")))
        XCTAssertFalse(clear("대화 화면 마저", room(id1, "설정 화면")))
        XCTAssertFalse(clear("번역가 화면 마저", room(id1, "번역 화면")))
        XCTAssertFalse(clear("전문의 목록 이어서", room(id1, "전문가 목록")))
        XCTAssertFalse(clear("login fix but request-only word", room(id1, "Login fix", request: "request-only word but")))
        for negated in ["finish the login fix, not the other", "login fix except v2", "don't touch the login fix", "로그인 수정 말고", "로그인 수정 빼고 해줘", "로그인 수정 하지마", "로그인 수정 아니"] {
            XCTAssertFalse(clear(negated, room(id1, "Login fix 로그인 수정")), negated)
        }
        XCTAssertTrue(clear("Finish the login fix from yesterday", room(id1, "Login fix")))
        XCTAssertTrue(clear("어제 하던 로그인 수정 마저 해줘", room(id1, "로그인 수정")))
        XCTAssertTrue(clear("로그인을 마저 해줘", room(id1, "로그인 수정")))
        XCTAssertTrue(clear("메일 정리", room(id1, "메일 정리")))
        XCTAssertTrue(clear("continue login 1.2", room(id1, "Login 1.2")))
        XCTAssertTrue(clear("fix the c# api", room(id1, "Fix C# API")))
        XCTAssertEqual(RoomMatcher.tokens("login 1.2, c# and c++."), ["login", "1.2", "c#", "c++"])
    }

    func testShortWordsCount() {
        XCTAssertEqual(RoomMatcher.tokens("fix the ui in v2 PR 42"), ["fix", "ui", "v2", "pr", "42"])
    }
}

@MainActor
final class ReviewViewModelTests: XCTestCase {
    private func make(_ b: FakeBackend) -> CodeViewModel {
        let d = UserDefaults(suiteName: "code-\(UUID().uuidString)")!; d.set(true, forKey: CodeViewModel.defaultsKey)
        return CodeViewModel(backend: b, defaults: d)
    }
    private func until(_ done: @MainActor () -> Bool) async { for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    private func fakeWithRooms() -> FakeBackend { let b = FakeBackend(); b.rooms = [room(id1, "Login fix")]; return b }

    func testSlashAndLongMessagesAreRefused() async {
        let b = fakeWithRooms(), vm = make(b)
        await vm.refresh()
        let slash = vm.send("  /clear", to: vm.rooms[0]), long = vm.send(String(repeating: "x", count: 8001), to: vm.rooms[0])
        XCTAssertEqual(slash.notice, "Slash commands are not supported here, so I sent nothing.")
        XCTAssertEqual(long.notice, "This message is too long, so I sent nothing.")
        vm.ask("/compact now")
        XCTAssertEqual(vm.entries.count, 2)
        guard case .sabai(let note)? = vm.entries.last?.kind else { return XCTFail() }
        XCTAssertTrue(note.hasPrefix("Slash"))
        XCTAssertTrue(b.runs.isEmpty); XCTAssertEqual(b.loads, 1)
        let exact = vm.send(String(repeating: "y", count: 8000), to: vm.rooms[0])
        await until { exact.phase == .done }
        XCTAssertEqual(b.runs.first?.prompt.count, 8000)
    }

    func testSentIsTrueOnlyWhenSomethingWasSent() async {
        let b = fakeWithRooms(), vm = make(b)
        await vm.refresh()
        b.openAnswers = [[id1]]
        let blocked = vm.send("go", to: vm.rooms[0])
        await until { blocked.phase == .elsewhere }
        XCTAssertFalse(blocked.sent)
        b.openAnswers = [[]]
        let ok = vm.send("go", to: vm.rooms[0])
        await until { ok.phase == .done }
        XCTAssertTrue(ok.sent)
        b.folders = []
        let nofolder = vm.send("go", to: vm.rooms[0])
        XCTAssertFalse(nofolder.sent)
    }

    func testTurningCodeOffMidRefreshSkipsTheSessionCheck() async {
        let b = fakeWithRooms(), vm = make(b)
        b.onLoad = { Task { @MainActor in vm.setEnabled(false) } }
        b.loadDelay = 50_000_000
        await vm.refresh()
        XCTAssertEqual(b.opens, 0)
    }

    func testStopAllCancelsAPendingRoute() async {
        let b = fakeWithRooms(); b.loadDelay = 200_000_000
        let vm = make(b)
        vm.ask("login fix")
        vm.stopAll()
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertTrue(b.runs.isEmpty); XCTAssertEqual(vm.entries.count, 1)
    }

    func testOffThenOnDoesNotAllowASecondRunWhileTheOldProcessIsEnding() async {
        let b = fakeWithRooms(); b.stubborn = true
        let vm = make(b)
        await vm.refresh()
        let first = vm.send("one", to: vm.rooms[0])
        await until { first.phase == .running }
        vm.setEnabled(false); vm.setEnabled(true)
        await vm.refresh()
        let second = vm.send("two", to: vm.rooms[0])
        XCTAssertEqual(second.phase, .failed)
        XCTAssertEqual(b.runs.count, 1)
        b.release = true
        await until { !first.isActive }
        let third = vm.send("three", to: vm.rooms[0])
        await until { b.runs.count == 2 }
        XCTAssertNotEqual(third.phase, .failed)
    }

    func testSabaisOwnErrorsAreNotShownAsClaudeCodesWords() async {
        let b = fakeWithRooms(), vm = make(b)
        await vm.refresh()
        b.result = RunResult(text: "Claude Code could not be started.", isError: true, launched: false)
        let failed = vm.send("go", to: vm.rooms[0])
        await until { failed.phase == .failed }
        XCTAssertNil(failed.reply); XCTAssertEqual(failed.notice, "Claude Code could not be started.")
        XCTAssertFalse(failed.sent, "nothing was sent when claude did not start")
        b.result = RunResult(text: "Claude Code stopped before it answered (exit 3).", isError: true)
        let crashed = vm.send("go", to: vm.rooms[0])
        await until { crashed.phase == .failed }
        XCTAssertNil(crashed.reply); XCTAssertTrue(crashed.sent)
        b.result = RunResult(text: "Real error from Claude.", isError: true, fromClaude: true)
        let own = vm.send("go", to: vm.rooms[0])
        await until { own.phase == .failed }
        XCTAssertEqual(own.reply, "Real error from Claude.")
    }

    func testTurningCodeOffClearsTheRoomCache() throws {
        let project = projectDir(), file = write([turn("user", "AAAA title")], to: id1, in: project)
        let date = try XCTUnwrap(try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate)
        let root = project.deletingLastPathComponent()
        XCTAssertEqual(RoomReader.rooms(under: root).first?.title, "AAAA title")
        try (turn("user", "BBBB title") + "\n").write(to: file, atomically: true, encoding: .utf8)
        try FileManager.default.setAttributes([.modificationDate: date], ofItemAtPath: file.path)
        let vm = make(fakeWithRooms())
        vm.setEnabled(false)
        XCTAssertEqual(RoomReader.rooms(under: root).first?.title, "BBBB title", "the old text was still in memory")
    }

    func testQuittingWaitsOnlyWhileSomethingRuns() async {
        let b = fakeWithRooms(), vm = make(b)
        let started = Date()
        await vm.stopAndWait()
        XCTAssertLessThan(Date().timeIntervalSince(started), 0.2); XCTAssertEqual(b.stops, 0)
        b.running = 1
        Task { try? await Task.sleep(nanoseconds: 300_000_000); b.running = 0 }
        await vm.stopAndWait()
        XCTAssertEqual(b.stops, 1)
        XCTAssertGreaterThan(Date().timeIntervalSince(started), 0.25)
    }
}

final class RunnerReviewTests: XCTestCase {
    private func fake(_ body: String) -> (runner: ClaudeRunner, dir: URL) {
        let dir = tempDir(), script = dir.appendingPathComponent("claude")
        try! "#!/bin/sh\nD=\"$(dirname \"$0\")\"\n\(body)\n".write(to: script, atomically: true, encoding: .utf8)
        chmod(script.path, 0o755)
        return (ClaudeRunner(executable: script), dir)
    }
    private func req(_ dir: URL, _ prompt: String = "go on") -> RunRequest { RunRequest(sessionID: id1, folder: dir.path, prompt: prompt) }
    private let result = #"echo '{"type":"result","result":"ok","is_error":false}'"#

    func testALongOrSlashPromptNeverStartsAProcessAndTheTextIsNotCut() async throws {
        let (runner, dir) = fake("cat > \"$D/stdin\"\n\(result)")
        for bad in [String(repeating: "x", count: 8001), "/compact", " \n/clear"] {
            let r = await runner.run(req(dir, bad)) { _ in }
            XCTAssertTrue(r.isError)
        }
        XCTAssertFalse(FileManager.default.fileExists(atPath: dir.appendingPathComponent("stdin").path))
        let text = "line one\n" + String(repeating: "é", count: 7990)
        let ok = await runner.run(req(dir, text)) { _ in }
        XCTAssertEqual(ok.text, "ok")
        XCTAssertEqual(try String(contentsOf: dir.appendingPathComponent("stdin")), text)
    }

    func testAQuietRunDoesNotFreezeAnotherRunOrItsStop() async throws {
        let (quiet, qdir) = fake("sleep 6\n\(result)")
        let (busy, bdir) = fake("echo $$ > \"$D/pid\"\nexec sleep 60")
        let quietTask = Task { await quiet.run(req(qdir)) { _ in } }
        let busyTask = Task { await busy.run(req(bdir)) { _ in } }
        try await Task.sleep(nanoseconds: 800_000_000)
        let stopStarted = Date()
        busyTask.cancel()
        let stopped = await busyTask.value
        XCTAssertTrue(stopped.stopped)
        XCTAssertLessThan(Date().timeIntervalSince(stopStarted), 3, "Stop waited for the other, quiet run")
        XCTAssertEqual(quiet.runningCount, 1)
        quietTask.cancel(); _ = await quietTask.value
    }

    func testAGrandchildHoldingStdoutDoesNotKeepTheRunGoing() async {
        let (runner, dir) = fake("sleep 30 &\n\(result)")
        let started = Date()
        let r = await runner.run(req(dir)) { _ in }
        XCTAssertEqual(r.text, "ok")
        XCTAssertLessThan(Date().timeIntervalSince(started), 5)
    }

    func testStopKillsWhatTheChildStarted() async throws {
        let (runner, dir) = fake("sleep 60 &\necho $! > \"$D/kid\"\nwait")
        let task = Task { await runner.run(req(dir)) { _ in } }
        let kidFile = dir.appendingPathComponent("kid")
        for _ in 0..<100 where !FileManager.default.fileExists(atPath: kidFile.path) { try await Task.sleep(nanoseconds: 50_000_000) }
        try await Task.sleep(nanoseconds: 200_000_000)
        let kid = Int32(try String(contentsOf: kidFile).trimmingCharacters(in: .whitespacesAndNewlines))!
        XCTAssertEqual(kill(kid, 0), 0)
        task.cancel(); _ = await task.value
        try await Task.sleep(nanoseconds: 3_800_000_000)
        XCTAssertNotEqual(kill(kid, 0), 0, "the grandchild is still alive")
    }

    func testAChildThatClosesStdoutButExitsNormallyIsNotCutShort() async {
        let (runner, dir) = fake("\(result)\nexec 1>&-\nsleep 2\necho done > \"$D/finished\"")
        let r = await runner.run(req(dir)) { _ in }
        XCTAssertEqual(r.text, "ok")
        XCTAssertTrue(FileManager.default.fileExists(atPath: dir.appendingPathComponent("finished").path), "it was ended before its normal exit")
    }

    func testAChildStartedAfterSigtermIsKilledToo() async throws {
        let (runner, dir) = fake("trap 'sleep 60 & echo $! > \"$D/late\"' TERM\nwhile true; do sleep 1; done")
        let task = Task { await runner.run(req(dir)) { _ in } }
        try await Task.sleep(nanoseconds: 800_000_000)
        task.cancel(); _ = await task.value
        let late = Int32(try String(contentsOf: dir.appendingPathComponent("late")).trimmingCharacters(in: .whitespacesAndNewlines))!
        try await Task.sleep(nanoseconds: 3_800_000_000)
        XCTAssertNotEqual(kill(late, 0), 0, "a child started after SIGTERM survived")
    }

    func testAMissingProgramIsReportedAsNotLaunched() async {
        let runner = ClaudeRunner(executable: URL(fileURLWithPath: "/nonexistent/claude"))
        let r = await runner.run(req(tempDir())) { _ in }
        XCTAssertTrue(r.isError); XCTAssertFalse(r.launched); XCTAssertFalse(r.fromClaude)
        XCTAssertEqual(runner.runningCount, 0)
    }

    func testTooMuchOutputWithoutANewlineEndsTheRun() async {
        let (runner, dir) = fake("head -c 17000000 /dev/zero | tr '\\0' x")
        let r = await runner.run(req(dir)) { _ in }
        XCTAssertTrue(r.isError); XCTAssertTrue(r.text.contains("too much output"))
        XCTAssertEqual(runner.runningCount, 0)
    }
}
