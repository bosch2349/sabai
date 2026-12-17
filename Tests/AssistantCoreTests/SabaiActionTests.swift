import XCTest
@testable import AssistantCore

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func at(_ d: Int, _ hour: Int = 9, _ minute: Int = 0) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: d, hour: hour, minute: minute))! }

private func sampleSource(address: String = "mina@example.com", name: String = "Mina Park", replyTo: String = "", subject: String = "Plans this week?",
                    id: String = "<abc@mail.example.com>", references: String = "", thread: String = "t1") -> ReplySource {
    ReplySource(address: address, name: name, replyTo: replyTo, subject: subject, messageID: id, references: references, threadID: thread)
}

// MARK: pure pieces

final class ReplyMessageTests: XCTestCase {
    private func text(_ data: Data) -> String { String(decoding: data, as: UTF8.self) }

    func testAThreadedReplyWithUTF8SubjectAndBody() throws {
        let raw = text(try ReplyMessage.build(sampleSource(subject: "점심 약속?", references: "<old@x.example>"), body: "네, 좋아요.\n감사합니다"))
        XCTAssertTrue(raw.contains("To: mina@example.com\r\n"))
        XCTAssertTrue(raw.contains("In-Reply-To: <abc@mail.example.com>\r\n"))
        XCTAssertTrue(raw.contains("References: <old@x.example>\r\n <abc@mail.example.com>\r\n"))
        XCTAssertTrue(raw.contains("Content-Type: text/plain; charset=UTF-8\r\n"))
        XCTAssertTrue(raw.contains("Subject: =?UTF-8?B?"))
        let subject = raw.components(separatedBy: "\r\n").first { $0.hasPrefix("Subject:") }!
        let b64 = subject.dropFirst("Subject: =?UTF-8?B?".count).dropLast(2)
        XCTAssertEqual(String(decoding: Data(base64Encoded: String(b64))!, as: UTF8.self), "Re: 점심 약속?")
        let body = raw.components(separatedBy: "\r\n\r\n")[1].replacingOccurrences(of: "\r\n", with: "")
        XCTAssertEqual(String(decoding: Data(base64Encoded: body)!, as: UTF8.self), "네, 좋아요.\n감사합니다")
    }

    func testReOnlyOnceAndTheAddressIsOnlyTheSource() throws {
        XCTAssertEqual(ReplyMessage.subject(for: "RE: Hello"), "RE: Hello")
        XCTAssertEqual(ReplyMessage.subject(for: "Hello"), "Re: Hello")
        let raw = text(try ReplyMessage.build(sampleSource(), body: "Hi"))
        XCTAssertEqual(raw.components(separatedBy: "\r\n").filter { $0.hasPrefix("To:") }, ["To: mina@example.com"])
    }

    func testNoHeaderInjection() throws {
        let evil = sampleSource(subject: "Hi\r\nBcc: spy@example.com", id: "<a@b>\r\nBcc: spy@example.com", references: "<x@y> \r\nBcc: z@example.com")
        let raw = text(try ReplyMessage.build(evil, body: "Hi"))
        XCTAssertFalse(raw.contains("\r\nBcc:"))
        XCTAssertFalse(raw.contains("In-Reply-To"), "an unsafe Message-ID is left out")
        for bad in ["a@b.example\r\nBcc: x@y.example", "a b@example.com", "a@b.example>", "\"a\"@example.com", "ü@example.com", ""] {
            XCTAssertThrowsError(try ReplyMessage.build(sampleSource(address: bad), body: "Hi"), bad)
        }
        XCTAssertThrowsError(try ReplyMessage.build(sampleSource(), body: "   \n "))
    }

    func testStartingTextHasGreetingAndName() {
        XCTAssertEqual(ReplyMessage.starting(.yes, to: "Mina Park", from: "Tae"), "Hi Mina Park,\n\nYes, that works.\n\nThanks,\nTae")
        XCTAssertEqual(ReplyMessage.starting(.no, to: "", from: ""), "Hi,\n\nSorry, I can't.\n\nThanks,")
        XCTAssertEqual(ReplyMessage.starting(.own, to: "billing@x.example", from: "Tae"), "Hi,\n\n\n\nThanks,\nTae")
        XCTAssertEqual(ReplyChoice.allCases.map(\.label), ["Yes, that works", "Sorry, I can't", "Write my own"])
    }
}

final class RefundRequestTests: XCTestCase {
    private func item(_ category: String = "receipt", amount: String? = "$9.99", day: Int = 8, id: String = "m1") -> MailItem {
        MailItem(category: category, date: at(day), sender: "billing@shop.example", name: "Shop", subject: "Your receipt", amount: amount, snippet: "", id: id)
    }

    func testOnlyRecentPaymentsReadFromGmailGetTheButton() {
        let now = at(31)
        XCTAssertTrue(item().canAskRefund(now: now))
        XCTAssertTrue(item("subscription").canAskRefund(now: now))
        for other in ["trial_ending", "price_change", "refund", "points_expiring", "none"] { XCTAssertFalse(item(other).canAskRefund(now: now), other) }
        XCTAssertFalse(item(id: "").canAskRefund(now: now))
        XCTAssertFalse(item(day: 1).canAskRefund(now: now.addingTimeInterval(86400)))
    }

    func testTheAddressIsOneThatTakesReplies() {
        func pick(_ from: String, _ replyTo: String = "") -> (address: String, note: String?)? { RefundRequest.address(sampleSource(address: from, replyTo: replyTo)) }
        XCTAssertEqual(pick("billing@shop.example")?.address, "billing@shop.example")
        XCTAssertEqual(pick("no-reply@mail.shop.example", "help@shop.example")?.address, "help@shop.example")
        XCTAssertNil(pick("no-reply@mail.shop.example", "help@shop.example")?.note)
        XCTAssertEqual(pick("invoice@pay.example", "help@shop.example")?.address, "help@shop.example")
        XCTAssertTrue(pick("invoice@pay.example", "help@shop.example")?.note?.contains("invoice@pay.example") == true, "another site is pointed out")
        XCTAssertEqual(pick("billing@shop.example", "noreply@shop.example")?.address, "billing@shop.example")
        for refused in ["no-reply@a.example", "noreply@a.example", "NoReply-Billing@a.example", "do_not_reply@a.example", "donotreply@a.example", "mailer-daemon@a.example", "bounce@a.example"] {
            XCTAssertNil(pick(refused), refused)
        }
        XCTAssertNil(pick("noreply@a.example", "an address I could not read"))
    }

    func testTheTextUsesOnlyWhatTheMailSaysAndClaimsNothing() {
        let utcZone = TimeZone(identifier: "UTC")!
        XCTAssertEqual(RefundRequest.body(item(), to: "Shop", from: "Tae", timeZone: utcZone),
                       "Hi Shop,\n\nI am writing about the payment of $9.99 in your mail of December 8, 2026. I would like to ask for a refund.\n\nPlease tell me if this is possible and what you need from me.\n\nThanks,\nTae")
        XCTAssertTrue(RefundRequest.body(item(amount: nil), to: "Shop", from: "", timeZone: utcZone).contains("about the payment in your mail of"))
    }
}

final class EventGuessTests: XCTestCase {
    func testExactlyOneDateAndOneTimeIsPrefilled() {
        let now = at(10, 9)
        XCTAssertEqual(EventGuess.find(in: "Dinner on 2026-12-20 at 7:30 PM, see you", now: now, calendar: utc), at(20, 19, 30))
        XCTAssertEqual(EventGuess.find(in: "Dec 20, 2026 at 14:00", now: now, calendar: utc), at(20, 14))
    }

    func testAnythingUnclearGivesNothing() {
        let now = at(10, 9)
        for text in ["Thursday at 3 PM", "Dec 20 at 3 PM or Dec 21 at 3 PM", "Dec 20 at 3 PM or 4 PM", "Dec 20, no time given", "at 3 PM", "Dec 1, 2026 at 3 PM"] {
            XCTAssertNil(EventGuess.find(in: text, now: now, calendar: utc), text)
        }
    }

    func testNextFullHourAndTitle() {
        XCTAssertEqual(EventGuess.nextHour(after: at(10, 9, 5), calendar: utc), at(10, 10))
        XCTAssertEqual(EventGuess.nextHour(after: at(10, 9, 0), calendar: utc), at(10, 10))
        XCTAssertEqual(EventGuess.title(from: "Re: FW: Lunch\u{202E}\non Friday"), "Lunch on Friday")
        XCTAssertEqual(EventGuess.title(from: "Re:"), "New event")
    }
}

final class ActionLogTests: XCTestCase {
    func testOnlyWhatSabaiMadeAndNotUndoneAndNothingPrivate() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("log-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let log = ActionLog(dir: dir)
        try log.append(.draft, id: "r1", account: "me@example.com", at: at(10))
        try log.append(.event, id: "e1", account: "me@example.com", at: at(10))
        try log.append(.draft, id: "r2", account: "other@example.com", at: at(10))
        XCTAssertTrue(log.canUndo(.draft, id: "r1", account: "me@example.com"))
        XCTAssertFalse(log.canUndo(.draft, id: "r2", account: "me@example.com"))
        XCTAssertFalse(log.canUndo(.event, id: "r1", account: "me@example.com"), "the kind must match")
        XCTAssertFalse(log.canUndo(.draft, id: "made-by-the-user", account: "me@example.com"))
        try log.markUndone(.draft, id: "r1", account: "me@example.com", at: at(11))
        XCTAssertFalse(log.canUndo(.draft, id: "r1", account: "me@example.com"))
        XCTAssertTrue(log.canUndo(.event, id: "e1", account: "me@example.com"))
        let file = dir.appendingPathComponent("app_actions.jsonl")
        let mode = try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
        let lines = try String(contentsOf: file).split(separator: "\n")
        XCTAssertEqual(lines.count, 4)
        let keys = Set(try lines.flatMap { try (JSONSerialization.jsonObject(with: Data($0.utf8)) as! [String: Any]).keys })
        XCTAssertEqual(keys, ["at", "kind", "id", "account", "undo"])
    }
}

// MARK: Google requests

final class GoogleActionsRequestTests: XCTestCase {
    final class Recorder: @unchecked Sendable { var requests: [(method: String, url: URL, body: Data?)] = [] }

    private func actions(_ rec: Recorder, answer: @escaping (URLRequest) throws -> (Int, Any) = { _ in (200, ["id": "x1", "status": "confirmed"]) }) -> GoogleMailActions {
        GoogleMailActions(readToken: { "read" }, actToken: { "act" }, transport: { request in
            rec.requests.append((request.httpMethod ?? "GET", request.url!, request.httpBody))
            let (status, json) = try answer(request)
            return (try JSONSerialization.data(withJSONObject: json), response(request.url!, status))
        })
    }

    func testNoRequestEverReachesASendEndpoint() async throws {
        let rec = Recorder()
        let acts = actions(rec) { request in
            if request.url!.path.contains("/messages/m1") {
                return (200, ["id": "m1", "threadId": "t1", "snippet": "hi", "raw": "U3ViamVjdDogeA0KDQpoaQ", "payload": ["headers": [["name": "From", "value": "Mina <mina@example.com>"], ["name": "Subject", "value": "Hello"],
                                                                                                    ["name": "Message-ID", "value": "<a@b.example>"]]]])
            }
            return (200, ["id": "x1", "status": "confirmed", "items": []])
        }
        _ = try await acts.replySource("m1")
        _ = try await acts.mailText("m1")
        let draft = try await acts.createDraft(raw: Data("x".utf8), threadID: "t1")
        _ = await acts.exists(.draft, id: draft)
        try await acts.delete(.draft, id: draft)
        let event = try await acts.createEvent(EventRequest(title: "Lunch", start: at(20, 12), end: at(20, 13), timeZone: "UTC"))
        _ = await acts.exists(.event, id: event)
        _ = try await acts.events(from: at(20, 12), to: at(20, 13))
        try await acts.delete(.event, id: event)
        XCTAssertGreaterThan(rec.requests.count, 8)
        for r in rec.requests {
            XCTAssertFalse(r.url.path.lowercased().contains("send"), r.url.absoluteString)
            XCTAssertTrue(["GET", "POST", "DELETE"].contains(r.method))
            XCTAssertEqual(r.url.host == "gmail.googleapis.com" || r.url.host == "www.googleapis.com", true)
        }
    }

    func testEventsHaveNoGuestsAndNoInvitations() async throws {
        let rec = Recorder()
        _ = try await actions(rec).createEvent(EventRequest(title: "Lunch", start: at(20, 12), end: at(20, 13), timeZone: "UTC"))
        let post = rec.requests[0]
        XCTAssertEqual(MailHTTP.parseQuery(post.url.query ?? "")["sendUpdates"], "none")
        let body = String(decoding: post.body ?? Data(), as: UTF8.self)
        XCTAssertFalse(body.contains("attendees"))
        XCTAssertTrue(body.contains("2026-12-20T12:00:00"))
        try await actions(rec).delete(.event, id: "x1")
        XCTAssertEqual(MailHTTP.parseQuery(rec.requests[1].url.query ?? "")["sendUpdates"], "none")
    }

    func testALostAnswerIsNeverRetriedAndIsReportedAsUnsure() async {
        let rec = Recorder()
        let acts = actions(rec) { _ in throw URLError(.timedOut) }
        do { _ = try await acts.createDraft(raw: Data("x".utf8), threadID: "t1"); XCTFail() } catch { XCTAssertTrue(error is ActionUnsure) }
        do { _ = try await acts.createEvent(EventRequest(title: "x", start: at(20, 12), end: at(20, 13), timeZone: "UTC")); XCTFail() } catch { XCTAssertTrue(error is ActionUnsure) }
        XCTAssertEqual(rec.requests.count, 2)
    }

    func testAnAnswerThatIsAnErrorIsNotUnsureAndAPermissionErrorAsksAgain() async {
        let acts = actions(Recorder()) { _ in (400, ["error": "bad"]) }
        do { _ = try await acts.createDraft(raw: Data("x".utf8), threadID: "t1"); XCTFail() } catch { XCTAssertFalse(error is ActionUnsure) }
        let denied = actions(Recorder()) { _ in (403, ["error": "insufficientPermissions"]) }
        do { _ = try await denied.createEvent(EventRequest(title: "x", start: at(20, 12), end: at(20, 13), timeZone: "UTC")); XCTFail() } catch {
            XCTAssertEqual((error as? MailError)?.kind, .noSavedLogin)
        }
    }

    func testReplySourceReadsFromAndReplyToAndRefusesUnreadableIds() async throws {
        let acts = actions(Recorder()) { _ in
            (200, ["id": "m1", "threadId": "t9", "payload": ["headers": [["name": "From", "value": "Mina <mina@example.com>"], ["name": "Reply-To", "value": "boss@other.example"],
                                                                         ["name": "Subject", "value": "=?UTF-8?B?7KCQ66y4?="], ["name": "Message-ID", "value": "<a@b.example>"]]]])
        }
        let s = try await acts.replySource("m1")
        XCTAssertEqual([s.address, s.name, s.replyTo, s.threadID, s.messageID], ["mina@example.com", "Mina", "boss@other.example", "t9", "<a@b.example>"])
        XCTAssertEqual(s.subject, "점문")
        XCTAssertNotNil(s.replyToWarning)
        do { _ = try await acts.replySource("../x"); XCTFail() } catch {}
        do { try await acts.delete(.draft, id: "a/../b"); XCTFail() } catch {}
    }
}

// MARK: the card flow

private final class FakeActions: MailActions {
    var source = sampleSource()
    var mailBody = "Let's meet on 2026-12-20 at 3:00 PM."
    var createdDrafts: [(raw: Data, thread: String)] = []
    var createdEvents: [EventRequest] = []
    var deleted: [(ActionKind, String)] = []
    var calendar: [CalendarEvent] = []
    var createError: Error?
    var existsAnswer: Bool? = true
    var sourceReads = 0
    func replySource(_ id: String) async throws -> ReplySource { sourceReads += 1; return source }
    func mailText(_ id: String) async throws -> String { mailBody }
    func createDraft(raw: Data, threadID: String) async throws -> String {
        if let createError { throw createError }
        createdDrafts.append((raw, threadID)); return "d\(createdDrafts.count)"
    }
    func createEvent(_ event: EventRequest) async throws -> String {
        if let createError { throw createError }
        createdEvents.append(event); return "e\(createdEvents.count)"
    }
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { calendar.filter { $0.start < to && $0.end > from } }
    func delete(_ kind: ActionKind, id: String) async throws { deleted.append((kind, id)) }
    func exists(_ kind: ActionKind, id: String) async -> Bool? { deleted.contains { $0.1 == id } ? false : existsAnswer }
    var stamp = "s1"
    var readable = true
    var edited: SavedItem?   // what Google holds instead, when the user changed it there
    func readBack(_ kind: ActionKind, id: String) async -> SavedItem? {
        guard readable, !deleted.contains(where: { $0.1 == id }), existsAnswer == true else { return nil }
        if let edited { return edited }
        if kind == .draft, let d = createdDrafts.last {
            let m = MimeParser.parse(d.raw)
            return SavedItem(stamp: stamp, to: m.header("to") ?? "", subject: HeaderDecoding.decode(m.header("subject")), body: MailItem.bodyText(m))
        }
        if kind == .event, let e = createdEvents.last { return SavedItem(stamp: stamp, title: e.title, start: e.start, end: e.end) }
        return nil
    }
}

private final class ActBackend: MailBackend {
    let isDemo = false
    var granted = false
    var grantError: Error?
    var allowCalls = 0
    let acts = FakeActions()
    var hits = [MailHit(sender: "Mina", address: "mina@example.com", date: at(9), subject: "Plans this week?", snippet: "Are you free?", id: "m1")]
    func account() -> String? { "me@example.com" }
    func connect() async throws -> String { "me@example.com" }
    func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] { [] }
    func search(_ query: String) async throws -> [MailHit] { hits }
    func actions() throws -> MailActions {
        guard granted else { throw MailError("No saved sign-in.", kind: .noSavedLogin) }
        return acts
    }
    func allowActions() async throws -> String {
        allowCalls += 1
        if let grantError { throw grantError }
        granted = true
        return "me@example.com"
    }
}

private final class FakeSuggester: ReplySuggester {
    var reply = "Hi Mina,\n\nSure, Thursday works.\n\nThanks,\nTae"
    var calls: [(instructions: String, prompt: String)] = []
    func suggest(instructions: String, prompt: String) async throws -> String { calls.append((instructions, prompt)); return reply }
}

private final class ActNotifier: AlertNotifier {
    var available = true
    func requestPermission() async -> Bool { true }
    func post(_ text: String) async {}
}

@MainActor
final class ActionFlowTests: XCTestCase {
    var dir: URL!
    var clock = at(10, 9, 5)
    fileprivate let backend = ActBackend()
    fileprivate let suggester = FakeSuggester()
    var defaults: UserDefaults!
    var useSuggester = true

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("act-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "act-\(UUID().uuidString)")
        defaults.set("Tae", forKey: "replyName")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func model() -> MailViewModel {
        MailViewModel(backend: backend, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), notifier: ActNotifier(), defaults: defaults,
                      calendar: utc, makeEngine: { _ in nil }, makeSuggester: { self.useSuggester ? self.suggester : nil })
    }

    private func until(_ done: @escaping () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func ready() async -> MailViewModel {
        let vm = model()
        vm.start()
        await until { vm.phase == .ready && !vm.scanning }
        return vm
    }

    private var hit: MailHit { backend.hits[0] }

    private func openReply(_ vm: MailViewModel) async {
        backend.granted = true
        vm.replyTo(hit)
        await until { vm.action?.reply != nil }
    }

    private func saved(_ vm: MailViewModel) async {
        await until { if case .saved? = vm.action?.reply?.status { return true }; return false }
    }

    func testThePermissionIsAskedOnlyWhenAButtonNeedsItAndTheReadSideKeepsWorking() async {
        let vm = await ready()
        XCTAssertNil(vm.action)
        XCTAssertEqual(backend.allowCalls, 0)
        vm.replyTo(hit)
        XCTAssertEqual(vm.action, .permission(.reply(hit), notice: nil, waiting: false))
        XCTAssertEqual(backend.allowCalls, 0, "nothing opens until the user presses Allow")
        vm.allowActions()
        await until { vm.action?.reply != nil }
        XCTAssertEqual(backend.allowCalls, 1)
        XCTAssertEqual(vm.phase, .ready)
        XCTAssertEqual(vm.action?.reply?.source.address, "mina@example.com")
    }

    private let payment = MailItem(category: "receipt", date: at(8), sender: "billing@shop.example", name: "Shop", subject: "Your receipt", amount: "$9.99", snippet: "",
                                   link: "https://shop.example/account", id: "m1")

    func testARefundRequestIsADraftSavedOnlyByTheSecondClick() async throws {
        let vm = await ready()
        backend.acts.source = sampleSource(address: "no-reply@shop.example", name: "Shop", replyTo: "help@shop.example", subject: "Your receipt")
        vm.askRefund(payment)
        XCTAssertEqual(vm.action, .permission(.refund(payment), notice: nil, waiting: false))
        vm.allowActions()
        await until { vm.action?.reply != nil }
        XCTAssertTrue(vm.action?.reply?.canSave == true)
        XCTAssertTrue(backend.acts.createdDrafts.isEmpty)
        let text = vm.action?.reply?.body
        vm.chooseReply(.yes)
        XCTAssertEqual(vm.action?.reply?.body, text, "the reply choices do not touch a refund request")
        vm.saveDraft()
        await saved(vm)
        XCTAssertNil(vm.action?.reply?.note, "the saved draft is what the card showed")
        let raw = try XCTUnwrap(backend.acts.createdDrafts.first?.raw)
        XCTAssertEqual(MimeParser.parse(raw).header("to"), "help@shop.example")
        XCTAssertEqual(backend.acts.createdDrafts.count, 1)
    }

    func testACancellationRequestIsADraftThatClaimsNothing() async throws {
        let vm = await ready()
        backend.granted = true
        let request = CancelRequest(name: "Shop", start: URL(string: "https://shop.example/")!, mails: [payment])
        backend.acts.source = sampleSource(address: "help@shop.example", name: "Shop", subject: "Your receipt")
        vm.askToCancel(request)
        await until { vm.action?.reply != nil }
        let card = try XCTUnwrap(vm.action?.reply)
        XCTAssertEqual(card.written, .cancel)
        XCTAssertTrue(card.body.contains("I would like to cancel it. Please do not renew it or charge me again."), card.body)
        XCTAssertTrue(backend.acts.createdDrafts.isEmpty, "only the button on the card saves it")
        vm.saveDraft(); await saved(vm)
        XCTAssertEqual(backend.acts.createdDrafts.count, 1)
        vm.dismissAction()
        backend.acts.source = sampleSource(address: "no-reply@shop.example", name: "Shop")
        vm.askToCancel(request)
        await until { if case .problem? = vm.action { return true }; return false }
        guard case .problem(let text, _)? = vm.action else { return XCTFail() }
        XCTAssertTrue(text.contains("Nothing is cancelled"), text)
    }

    func testAnEndedPermissionKeepsTheRefundText() async {
        let vm = await ready()
        backend.granted = true
        vm.askRefund(payment)
        await until { vm.action?.reply != nil }
        vm.setReplyBody("My own words")
        backend.acts.createError = MailError("ended", kind: .noSavedLogin)
        vm.saveDraft()
        await until { if case .permission? = vm.action { return true }; return false }
        vm.allowActions()
        await until { vm.action?.reply != nil }
        XCTAssertEqual(vm.action?.reply?.body, "My own words")
        XCTAssertTrue(vm.action?.reply?.written == .refund)
    }

    func testNoAddressThatTakesRepliesMeansNoDraftButThePage() async {
        let vm = await ready()
        backend.granted = true
        backend.acts.source = sampleSource(address: "no-reply@shop.example", name: "Shop")
        vm.askRefund(payment)
        await until { if case .problem? = vm.action { return true }; return false }
        guard case .problem(let text, let link)? = vm.action else { return XCTFail("\(String(describing: vm.action))") }
        XCTAssertTrue(text.contains("does not take replies"), text)
        XCTAssertEqual(link, "https://shop.example/account")
    }

    func testNotNowClosesTheCard() async {
        let vm = await ready()
        vm.addToCalendar(hit)
        vm.dismissAction()
        XCTAssertNil(vm.action)
    }

    func testAnotherAccountOrAFailedSignInKeepsTheCardWithAReason() async {
        let vm = await ready()
        vm.replyTo(hit)
        backend.grantError = MailError("That sign-in was for another account.")
        vm.allowActions()
        await until { if case .permission(_, _?, false)? = vm.action { return true }; return false }
        XCTAssertEqual(vm.action, .permission(.reply(hit), notice: "That sign-in was for another account.", waiting: false))
        XCTAssertEqual(vm.phase, .ready)
    }

    func testAnEndedPermissionOffersTheCardAgainWithoutSigningOutOfMail() async {
        let vm = await ready()
        await openReply(vm)
        backend.acts.createError = MailError("ended", kind: .noSavedLogin)
        vm.chooseReply(.yes)
        vm.saveDraft()
        await until { if case .permission? = vm.action { return true }; return false }
        guard case .permission(_, let notice?, false)? = vm.action else { return XCTFail("\(String(describing: vm.action))") }
        XCTAssertTrue(notice.contains("ended"), notice)
        XCTAssertEqual(vm.phase, .ready)
    }

    func testTheReplyCardShowsTheSendersOwnAddressAndWarnsAboutADifferentReplyTo() async {
        backend.acts.source = sampleSource(replyTo: "boss@other.example")
        let vm = await ready()
        await openReply(vm)
        let card = vm.action!.reply!
        XCTAssertEqual(card.source.address, "mina@example.com")
        XCTAssertEqual(card.subject, "Re: Plans this week?")
        XCTAssertNotNil(card.source.replyToWarning)
        XCTAssertEqual(card.body, "Hi Mina Park,\n\n\n\nThanks,\nTae")
        XCTAssertFalse(card.canSave, "an empty answer cannot be saved")
        XCTAssertEqual(backend.acts.sourceReads, 1, "the headers are re-read when the card opens")
    }

    func testTheNameInRepliesIsASettingWithTheMacNameAsDefault() {
        defaults.removeObject(forKey: "replyName")
        XCTAssertEqual(model().replyName, NSFullUserName())
        let vm = model()
        vm.replyName = "  Tae\nKim "
        XCTAssertEqual(defaults.string(forKey: "replyName"), "Tae Kim")
    }

    func testAChoiceFillsTheBoxAndOnlyTheClickSavesOneDraft() async throws {
        let vm = await ready()
        await openReply(vm)
        vm.chooseReply(.yes)
        XCTAssertEqual(vm.action?.reply?.body, "Hi Mina Park,\n\nYes, that works.\n\nThanks,\nTae")
        XCTAssertTrue(backend.acts.createdDrafts.isEmpty)
        vm.saveDraft(); vm.saveDraft()
        XCTAssertEqual(vm.action?.reply?.status, .saving)
        await saved(vm)
        XCTAssertEqual(backend.acts.createdDrafts.count, 1)
        XCTAssertEqual(vm.action?.reply?.status, .saved(id: "d1", checked: true))
        XCTAssertEqual(vm.action?.reply?.message, "Saved to your Gmail drafts. Not sent.")
        XCTAssertEqual(backend.acts.createdDrafts[0].thread, "t1")
        XCTAssertTrue(String(decoding: backend.acts.createdDrafts[0].raw, as: UTF8.self).contains("To: mina@example.com"))
        vm.saveDraft()
        XCTAssertEqual(backend.acts.createdDrafts.count, 1, "a saved draft is not saved again")
    }

    func testAnAnswerThatCannotBeReReadIsSaidSo() async {
        backend.acts.existsAnswer = nil
        let vm = await ready()
        await openReply(vm)
        vm.chooseReply(.yes); vm.saveDraft()
        await saved(vm)
        XCTAssertEqual(vm.action?.reply?.message, "Saved, but I could not check it. Look in your Gmail drafts. Not sent.")
    }

    func testALostAnswerIsNeverRetried() async {
        let vm = await ready()
        await openReply(vm)
        backend.acts.createError = ActionUnsure()
        vm.chooseReply(.yes); vm.saveDraft()
        await until { vm.action?.reply?.status == .unsure }
        XCTAssertEqual(vm.action?.reply?.status, .unsure)
        XCTAssertEqual(vm.action?.reply?.message, "I did not get an answer from Gmail. The draft may have been saved. Look in your Gmail drafts before trying again.")
        backend.acts.createError = nil
        vm.saveDraft()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(backend.acts.createdDrafts.isEmpty)
    }

    func testUndoDeletesOnlyWhatSabaiMadeAndChecks() async throws {
        let vm = await ready()
        await openReply(vm)
        vm.chooseReply(.yes); vm.saveDraft()
        await saved(vm)
        vm.undoAction()
        await until { if case .undone? = vm.action?.reply?.status { return true }; return false }
        XCTAssertEqual(backend.acts.deleted.map(\.1), ["d1"])
        XCTAssertEqual(vm.action?.reply?.message, "Removed from your Gmail drafts.")
        let log = try String(contentsOf: dir.appendingPathComponent("app_actions.jsonl"))
        XCTAssertFalse(log.contains("mina"))
        XCTAssertFalse(log.contains("Plans"))
    }

    func testUndoRefusesAnItemThatIsNotInTheLog() async throws {
        let vm = await ready()
        await openReply(vm)
        vm.chooseReply(.yes); vm.saveDraft()
        await saved(vm)
        try FileManager.default.removeItem(at: dir.appendingPathComponent("app_actions.jsonl"))
        vm.undoAction()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertTrue(backend.acts.deleted.isEmpty)
    }

    func testAskingSabaiRewritesOnlyTheBoxAndNeverSeesAmounts() async {
        backend.hits[0] = MailHit(sender: "Mina", address: "mina@example.com", date: at(9), subject: "Deposit of $50", snippet: "Please pay $50 by Friday", id: "m1")
        let vm = await ready()
        await openReply(vm)
        let before = vm.action!.reply!.source
        vm.suggestReply("say Thursday works")
        await until { vm.action?.reply?.body.contains("Thursday works") == true }
        XCTAssertEqual(vm.action?.reply?.body, suggester.reply)
        XCTAssertEqual(vm.action?.reply?.source, before)
        let heard = suggester.calls[0].prompt
        XCTAssertFalse(heard.contains("$50"), heard)
        XCTAssertTrue(heard.contains("say Thursday works"))
        XCTAssertEqual(backend.acts.createdDrafts.count, 0)
        XCTAssertEqual(vm.action?.reply?.status, .editing)
    }

    func testASuggestionWithTheMaskPhraseOrANewAmountIsNotUsed() async {
        let vm = await ready()
        await openReply(vm)
        let start = vm.action!.reply!.body
        for bad in ["Sure, I will send an amount shown below.", "I paid the amount below.", "Fine, I owe you $40."] {
            suggester.reply = bad
            suggester.calls = []
            vm.suggestReply("say yes")
            await until { !self.suggester.calls.isEmpty && vm.action?.reply?.suggesting == false && vm.action?.reply?.note != nil }
            XCTAssertEqual(vm.action?.reply?.body, start, bad)
            XCTAssertNotNil(vm.action?.reply?.note)
        }
    }

    func testTheTellFieldNeedsTheBuiltInAI() async {
        useSuggester = false
        let vm = await ready()
        await openReply(vm)
        XCTAssertFalse(vm.action!.reply!.canTell)
    }

    func testTheCalendarCardPrefillsOnlyOneClearDateAndTimeAndShowsOverlaps() async {
        backend.acts.calendar = [CalendarEvent(title: "Dentist", start: at(20, 14, 30), end: at(20, 15, 30), allDay: false), CalendarEvent(title: "Other day", start: at(21, 15), end: at(21, 16), allDay: false)]
        let vm = await ready()
        backend.granted = true
        vm.addToCalendar(hit)
        await until { vm.action?.event != nil }
        let card = vm.action!.event!
        XCTAssertEqual(card.title, "Plans this week?")
        XCTAssertEqual(card.start, at(20, 15))
        XCTAssertEqual(card.end, at(20, 16))
        XCTAssertTrue(card.guessed)
        XCTAssertEqual(card.overlaps.map(\.title), ["Dentist"])
    }

    func testWithoutAClearDateTheCardSaysCheckAndUsesTheNextFullHour() async {
        backend.acts.mailBody = "Sometime next week at 3 PM?"
        let vm = await ready()
        backend.granted = true
        vm.addToCalendar(hit)
        await until { vm.action?.event != nil }
        let card = vm.action!.event!
        XCTAssertFalse(card.guessed)
        XCTAssertEqual(card.start, at(10, 10))
        XCTAssertEqual(card.end, at(10, 11))
    }

    func testChangingTheTimeRechecksOverlapsAndSavingMakesOneEventWithUndo() async {
        backend.acts.mailBody = "no date"
        backend.acts.calendar = [CalendarEvent(title: "Dentist", start: at(12, 14), end: at(12, 15), allDay: false)]
        let vm = await ready()
        backend.granted = true
        vm.addToCalendar(hit)
        await until { vm.action?.event != nil }
        XCTAssertEqual(vm.action?.event?.overlaps, [])
        vm.setEvent(day: at(12, 0), start: at(12, 14, 30))
        await until { vm.action?.event?.overlaps.count == 1 }
        XCTAssertEqual(vm.action?.event?.start, at(12, 14, 30))
        vm.setEvent(title: "Coffee")
        vm.saveEvent(); vm.saveEvent()
        await until { if case .saved? = vm.action?.event?.status { return true }; return false }
        XCTAssertEqual(backend.acts.createdEvents.count, 1)
        XCTAssertEqual(backend.acts.createdEvents[0].title, "Coffee")
        XCTAssertEqual(vm.action?.event?.message, "Saved to your calendar. No invitations were sent.")
        vm.undoAction()
        await until { if case .undone? = vm.action?.event?.status { return true }; return false }
        XCTAssertEqual(backend.acts.deleted.map(\.0), [.event])
        XCTAssertEqual(vm.action?.event?.message, "Removed from your calendar.")
    }

    func testAnEventEndingBeforeItStartsCannotBeSaved() async {
        let vm = await ready()
        backend.granted = true
        vm.addToCalendar(hit)
        await until { vm.action?.event != nil }
        vm.setEvent(end: at(20, 14))
        XCTAssertFalse(vm.action!.event!.canSave)
        vm.saveEvent()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(backend.acts.createdEvents.isEmpty)
    }

    func testAScheduledTaskNeverSavesAnything() async {
        let vm = await ready()
        backend.granted = true
        vm.addTask(TaskSubject.sender(name: "Mina", address: "mina@example.com"), .daily)
        clock = at(11, 9)
        vm.runDueTasks()
        try? await Task.sleep(nanoseconds: 200_000_000)
        XCTAssertTrue(backend.acts.createdDrafts.isEmpty && backend.acts.createdEvents.isEmpty && backend.acts.deleted.isEmpty)
        XCTAssertNil(vm.action)
    }
}

// MARK: briefing and words

final class BriefingEventsTests: XCTestCase {
    func testTheBriefingListsTodaysEventsAtMostFive() {
        let events = (0..<7).map { CalendarEvent(title: "Meeting \($0)\u{202E}", start: at(10, 9 + $0), end: at(10, 10 + $0), allDay: false) }
        let with = MailWatch.eventsText(events, calendar: utc)
        XCTAssertEqual(with.split(separator: "\n").count, 6)
        XCTAssertTrue(with.hasPrefix("Today:\n- 9:00 AM Meeting 0"))
        XCTAssertFalse(with.contains("\u{202E}"))
        XCTAssertEqual(MailWatch.eventsText([], calendar: utc), "Today:\nNo events today.")
        XCTAssertEqual(MailWatch.eventsText([CalendarEvent(title: "Holiday", start: at(10, 0), end: at(11, 0), allDay: true)], calendar: utc), "Today:\n- All day Holiday")
    }

    func testAFailingPartNeverStopsTheOthers() async throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("brief-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: dir) }
        let watch = MailWatch(dataDir: dir, calendar: utc)
        let box = EmptyMailbox()
        _ = try await watch.check(account: "me@example.com", mailbox: { box }, now: at(9, 7), seed: [])
        let ok = try await watch.check(account: "me@example.com", mailbox: { box }, now: at(10, 9), todayEvents: { [CalendarEvent(title: "Dentist", start: at(10, 14), end: at(10, 15), allDay: false)] })
        XCTAssertTrue(ok.briefing?.text.contains("Today:\n- 2:00 PM Dentist") == true)
        let failing = try await watch.check(account: "me@example.com", mailbox: { box }, now: at(11, 9), todayEvents: { throw MailError("down") })
        XCTAssertTrue(failing.briefing?.text.contains("I could not check your calendar.") == true)
        XCTAssertTrue(failing.briefing?.text.contains("No trials ending") == true)
        let third = try await watch.check(account: "me@example.com", mailbox: { box }, now: at(12, 9), todayEvents: { nil })
        XCTAssertFalse(third.briefing?.text.contains("Today") == true, "without the permission the briefing says nothing about the calendar")
    }
}

private final class EmptyMailbox: WatchMailbox {
    func profileHistoryId() async throws -> String { "1" }
    func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage { WatchHistoryPage(ids: [], next: nil, historyId: since) }
    func rawMessage(_ id: String) async throws -> Data? { nil }
    func importantMails() async throws -> [MailHit] { [] }
}

final class ReplyWordsTests: XCTestCase {
    func testWhatSabaiSaysItCanDoStaysTrue() {
        for text in [FixedAnswers.readOnly, FixedAnswers.abilities] {
            XCTAssertTrue(text.contains("draft"), text)
            XCTAssertTrue(text.contains("calendar"), text)
            XCTAssertTrue(text.contains("can't send, delete or change mail"), text)
            XCTAssertTrue(text.contains("cancel a subscription on its website after you sign in"), text)
        }
    }

    func testWriteAReplyToANameFindsTheirMail() {
        XCTAssertEqual(FollowUp.replyTarget("Write a reply to Alex"), "Alex")
        XCTAssertEqual(FollowUp.replyTarget("Can you draft a response to Alex Kim, please?"), "Alex Kim")
        XCTAssertEqual(FollowUp.replyTarget("reply to Mina"), "Mina")
        XCTAssertNil(FollowUp.replyTarget("Send Alex an email"))
        XCTAssertNil(FollowUp.replyTarget("Delete my mail"))
        XCTAssertEqual(FollowUp.replyAnswer(count: 1, name: "Alex"), "Here is the newest mail from Alex. Press Reply under it and I will help you write a draft. I save it to your Gmail drafts and never send it.")
        XCTAssertEqual(FollowUp.replyAnswer(count: 0, name: "Alex"), "I found no mail from Alex.")
    }
}
