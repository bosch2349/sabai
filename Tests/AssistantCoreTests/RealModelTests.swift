import XCTest
@testable import AssistantCore

/// Needs Apple Intelligence on this Mac: run with SABAI_REAL_MODEL=1 swift test --filter RealModelTests.
final class RealModelTests: XCTestCase {
    let longText = String(repeating: "Please let me know when you are free to talk about the plan for the trip, the hotel and the dinner. ", count: 4)

    func hits(_ i: Int) -> [MailHit] {
        (0..<5).map { n in
            MailHit(sender: "Person \(n)", address: "p\(n)@example.com", date: Date(), subject: "Plan number \(i) \(longText.prefix(120))", snippet: String(longText.prefix(200)))
        }
    }

    func testTwelveMailQuestionsInARowNeverFail() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        let calls = Counter()
        let tools = MailChatTools(search: { _ in calls.add(); return self.hits(calls.value) })
        let engine = try XCTUnwrap(SystemMailChat.make(tools), "built-in model not available")
        let questions = ["Any mail from Person 1?", "What did Person 2 ask?", "Is there mail about the hotel?", "Who wrote about dinner?", "Anything from Person 3?",
                         "What does Person 4 want?", "Any mail about the trip?", "Did Person 0 write?", "What was the last plan about?", "Who asked about talking?",
                         "Any mail from Person 2 about dinner?", "What did Person 1 say about the hotel?", "Any other mail about the trip?", "Who wrote most recently?"]
        for (i, q) in questions.enumerated() {
            let reply = try await engine.reply(to: q)
            print("Q\(i + 1) ok: \(reply.prefix(70))")
            XCTAssertFalse(reply.isEmpty)
        }
    }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
extension RealModelTests {
    /// The app's own chat, again and again: the answer about one sender may not be the answer about the sender before. It was in 4 of 25 rounds.
    @MainActor func testAnAnswerIsNotRepeatedForAnotherSender() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        for _ in 0..<(Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") ?? 10) {
            let vm = MailViewModel(backend: DemoMailBackend(signedIn: true), defaults: UserDefaults(suiteName: UUID().uuidString)!)
            func idle() async { for _ in 0..<1200 where vm.phase != .ready || vm.replying { try? await Task.sleep(nanoseconds: 25_000_000) } }
            func ask(_ question: String) async -> String { vm.send(question); await idle(); return vm.entries.last?.text ?? "" }
            vm.start(); await idle()
            _ = await ask("Anything I should deal with today?")
            let mina = await ask("Any mail from Mina?"), when = await ask("When does she want to meet?"), netflix = await ask("Any mail from Netflix?")
            print("ROUND \(mina) | \(when) | \(netflix)")
            XCTAssertNotNil(mina.range(of: "thursday|meet", options: [.regularExpression, .caseInsensitive]), mina)
            XCTAssertNotNil(when.range(of: "thursday", options: .caseInsensitive), when)
            XCTAssertNil(netflix.range(of: "thursday|3 pm|meet", options: [.regularExpression, .caseInsensitive]), netflix)
        }
    }

    /// Each question alone fits the window, three together cannot: only a renewed session can answer them all.
    func testAFullConversationStartsOverAndStillAnswers() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        let chat = SystemChat(tools: MailChatTools(search: { _ in [] }))
        let filler = String(repeating: "The trip plan has a hotel, a dinner and a walk by the river. ", count: 130)
        for i in 1...4 {
            _ = try await chat.reply(to: "Reply with one short word. Do not search. \(filler)")
            print("long question \(i), renewals so far \(chat.renewals)")
        }
        XCTAssertGreaterThan(chat.renewals, 0)
    }
}
#endif

final class Counter: @unchecked Sendable {
    private let lock = NSLock(); private var n = 0
    func add() { lock.lock(); n += 1; lock.unlock() }
    var value: Int { lock.lock(); defer { lock.unlock() }; return n }
}

#if canImport(FoundationModels)
@available(macOS 26, *)
extension RealModelTests {
    /// Memories change nothing in what the AI says about mail. It once said 3 PM does not fit "only in the afternoon".
    @MainActor func testMemoriesDoNotChangeWhatIsSaidAboutMail() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        for _ in 0..<(Int(ProcessInfo.processInfo.environment["ROUNDS"] ?? "") ?? 10) {
            let vm = MailViewModel(backend: DemoMailBackend(signedIn: true), defaults: UserDefaults(suiteName: UUID().uuidString)!)
            vm.memory = try Store(path: ":memory:")
            func idle() async { for _ in 0..<1200 where vm.phase != .ready || vm.replying { try? await Task.sleep(nanoseconds: 25_000_000) } }
            func ask(_ question: String) async -> String { vm.send(question); await idle(); return vm.entries.last?.text ?? "" }
            vm.start(); await idle()
            _ = await ask("Remember that Mina is my sister"); _ = await ask("Remember that I only take meetings in the afternoon")
            let mail = await ask("What does Mina ask me?"), fits = await ask("Does the meeting with Mina fit the hours I like?"), netflix = await ask("What did Netflix write?")
            print("ROUND \(mail) | \(fits) | \(netflix)")
            XCTAssertNotNil(mail.range(of: "thursday|meet", options: [.regularExpression, .caseInsensitive]), mail)
            XCTAssertNil(fits.range(of: "sister|afternoon|not fit|can't", options: [.regularExpression, .caseInsensitive]), fits)
            XCTAssertNil(netflix.range(of: "sister|afternoon|thursday", options: [.regularExpression, .caseInsensitive]), netflix)
        }
    }

    /// A draft may use a fact the user asked for, and leaves out the ones it was not asked about.
    @MainActor func testADraftUsesAFactTheUserAskedFor() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["SABAI_REAL_MODEL"] == "1")
        for words in ["say yes and give my phone number", "ask for another time, my meetings are only in the afternoon", "say yes"] {
            var used = 0   // the model leaves the number out now and then (1 of 4); it may never add it unasked
            for _ in 0..<4 {
                let vm = MailViewModel(backend: DemoMailBackend(signedIn: true), defaults: UserDefaults(suiteName: UUID().uuidString)!)
                let store = try Store(path: ":memory:"); vm.memory = store
                for fact in ["My phone number is +1 415 555 0134", "I only take meetings in the afternoon"] { try store.addMemory(fact, source: "t", status: .approved) }
                func until(_ done: () -> Bool) async { for _ in 0..<800 where !done() { try? await Task.sleep(nanoseconds: 25_000_000) } }
                vm.start(); await until { vm.phase == .ready && !vm.scanning }
                let hits = try await vm.searchMail("mina"); vm.replyTo(hits[0]); await until { vm.action != nil }
                if vm.action?.reply == nil { vm.allowActions(); await until { vm.action?.reply != nil } }
                vm.suggestReply(words); await until { vm.action?.reply?.suggesting == false }
                let body = vm.action?.reply?.body ?? ""
                print("DRAFT [\(words)] \(body.replacingOccurrences(of: "\n", with: " / ")) | note: \(vm.action?.reply?.note ?? "-")")
                if body.contains("0134") { used += 1 }
            }
            if words.contains("phone") { XCTAssertGreaterThan(used, 0) } else { XCTAssertEqual(used, 0, words) }
        }
    }
}
#endif
