import XCTest
import Darwin
@testable import AssistantCore

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func at(_ d: Int, _ h: Int = 9, _ mi: Int = 0, month: Int = 12, year: Int = 2026) -> Date {
    utc.date(from: DateComponents(year: year, month: month, day: d, hour: h, minute: mi))!
}

private final class Acts: MailActions {
    let owner: String
    var drafts: [String] = [], deleted: [String] = [], eventsError = false, createError: Error?, deleteError: Error?, body = "", gone = false
    init(_ o: String) { owner = o }
    func replySource(_ id: String) async throws -> ReplySource { ReplySource(address: "mina@example.com", name: "Mina", replyTo: "", subject: "Plans", messageID: "<a@b>", references: "", threadID: "t-\(owner)") }
    func mailText(_ id: String) async throws -> String { body }
    var lastRaw: Data?, lastEvent: EventRequest?, stamp = "s1", edited: SavedItem?, unreadable = false
    var createStamp: String?, bumpOnRead = false, readFails = 0, overlap: [CalendarEvent] = [], lastIfMatch: String?, ifMatchFails = false
    func createDraftStamped(raw: Data, threadID: String) async throws -> (id: String, stamp: String?) { (try await createDraft(raw: raw, threadID: threadID), createStamp) }
    func createEventStamped(_ e: EventRequest) async throws -> (id: String, stamp: String?) { (try await createEvent(e), createStamp) }
    func delete(_ kind: ActionKind, id: String, ifMatch: String?) async throws {
        lastIfMatch = ifMatch
        if ifMatchFails { throw MailError("Google refused the request: HTTP 412", status: 412) }
        try await delete(kind, id: id)
    }
    func createDraft(raw: Data, threadID: String) async throws -> String { if let createError { throw createError }; drafts.append(threadID); lastRaw = raw; return "d1" }
    func createEvent(_ e: EventRequest) async throws -> String { if let createError { throw createError }; lastEvent = e; return "e1" }
    func readBack(_ kind: ActionKind, id: String) async -> SavedItem? {
        if bumpOnRead { stamp = "s2"; bumpOnRead = false }
        if readFails > 0 { readFails -= 1; return nil }
        guard !unreadable, !gone, !deleted.contains(id) else { return nil }
        if let edited { return edited }
        if kind == .draft, let raw = lastRaw {
            let m = MimeParser.parse(raw)
            return SavedItem(stamp: stamp, to: m.header("to") ?? "", subject: HeaderDecoding.decode(m.header("subject")), body: MailItem.bodyText(m))
        }
        if kind == .event, let e = lastEvent { return SavedItem(stamp: stamp, title: e.title, start: e.start, end: e.end) }
        return nil
    }
    func events(from: Date, to: Date) async throws -> [CalendarEvent] { if eventsError { throw MailError("down") }; return overlap }
    func delete(_ k: ActionKind, id: String) async throws { if let deleteError { throw deleteError }; deleted.append(id) }
    func exists(_ k: ActionKind, id: String) async -> Bool? { !deleted.contains(id) && !gone }
}

private final class Back: MailBackend {
    let isDemo = false
    var pin: String? = "a@example.com"
    var signIn = "a@example.com"
    var granted = true
    var acts = ["a@example.com": Acts("a"), "b@example.com": Acts("b")]
    var items: [MailItem] = []
    var scanDelay: UInt64 = 0
    var scans = 0
    var box: WatchMailbox?
    var searchFor: (String) -> [MailHit] = { _ in [] }
    var searches: [String] = []
    var skippedCount = 0, scanFail: Error?, disconnected = false, disconnectError: Error?
    func disconnect(_ account: String) throws { if let disconnectError { throw disconnectError }; disconnected = true }
    func scanned(progress: @escaping @Sendable (String) -> Void) async throws -> (items: [MailItem], skipped: Int) { (try await scan(progress: progress), skippedCount) }
    /// What the real backend does: every call is refused once the pin is no longer the account on screen.
    func bound(to account: String) -> MailBackend { Bound(self, account) }
    private final class Bound: MailBackend {
        let isDemo = false, parent: Back, who: String
        init(_ parent: Back, _ who: String) { self.parent = parent; self.who = who }
        private func ok() throws { if parent.pin != who { throw MailError.accountChanged } }
        func account() -> String? { parent.account() }
        func connect() async throws -> String { try await parent.connect() }
        func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] { try await scanned(progress: progress).items }
        func scanned(progress: @escaping @Sendable (String) -> Void) async throws -> (items: [MailItem], skipped: Int) { try ok(); return try await parent.scanned(progress: progress) }
        func search(_ q: String) async throws -> [MailHit] { try ok(); return try await parent.search(q) }
        func watchMailbox() async throws -> WatchMailbox { try ok(); return try await parent.watchMailbox() }
        func actions() throws -> MailActions {
            try ok()
            let acts = try parent.actions()
            return acts
        }
        func allowActions() async throws -> String { try await parent.allowActions() }
    }
    func account() -> String? { disconnected ? nil : pin }
    func pinnedAccount() -> String? { pin }
    func use(_ a: String) throws { pin = a }
    func connect() async throws -> String { signIn }
    func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] {
        scans += 1; let now = items, fail = scanFail
        if scanDelay > 0 { try await Task.sleep(nanoseconds: scanDelay) }
        if let fail { throw fail }
        return now
    }
    func search(_ q: String) async throws -> [MailHit] { if q != Moving.query { searches.append(q) }; return searchFor(q) }
    func actions() throws -> MailActions {
        guard granted else { throw MailError("No saved sign-in.", kind: .noSavedLogin) }
        return acts[pin!]!
    }
    func allowActions() async throws -> String { granted = true; return pin! }
    func watchMailbox() async throws -> WatchMailbox { if let box { return box }; throw MailError("none") }
}

private final class Sug: ReplySuggester {
    var delay: UInt64 = 0, text = "AI TEXT"
    func suggest(instructions: String, prompt: String) async throws -> String { if delay > 0 { try await Task.sleep(nanoseconds: delay) }; return text }
}

private final class Box: WatchMailbox {
    var raws: [String: Data] = [:], ids: [String] = []
    func profileHistoryId() async throws -> String { "100" }
    func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage { WatchHistoryPage(ids: ids, next: nil, historyId: "101") }
    func rawMessage(_ id: String) async throws -> Data? { raws[id] }
    func importantMails() async throws -> [MailHit] { [] }
}

private final class Silent: MailChatEngine {
    func reply(to text: String) async throws -> String { "ok" }
}

private func mail(_ subject: String, from: String, body: String, date: String = "Sat, 12 Dec 2026 09:00:00 +0000") -> Data {
    Data("From: \(from)\r\nSubject: \(subject)\r\nDate: \(date)\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(body)\r\n".utf8)
}

private func money(_ cat: String, _ amount: String?, _ date: Date, snippet: String = "", sender: String = "x@shop.test") -> MailItem {
    MailItem(category: cat, date: date, sender: sender, name: "Shop", subject: "s", amount: amount, snippet: snippet, link: nil)
}

@MainActor final class ReviewFixTests: XCTestCase {
    var dir: URL!
    var clock = at(13, 10)
    fileprivate let back = Back()
    fileprivate let sug = Sug()
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func vm(engine: ((MailChatTools) -> MailChatEngine?)? = nil) -> MailViewModel {
        let d = UserDefaults(suiteName: "rf-\(UUID().uuidString)")!; d.set("Tae", forKey: "replyName")
        return MailViewModel(backend: back, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), defaults: d, calendar: utc,
                             makeEngine: engine ?? { _ in nil }, makeSuggester: { self.sug })
    }
    private func until(_ f: @escaping () -> Bool) async { for _ in 0..<400 where !f() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    private func ready(_ m: MailViewModel) async { m.start(); await until { m.phase == .ready && !m.scanning } }
    private let hit = MailHit(sender: "Mina", address: "mina@example.com", date: at(12), subject: "Plans", snippet: "?", id: "m1")

    private func switchToB(_ m: MailViewModel) async {
        m.fail(MailError("", kind: .noSavedLogin), back: .ready)
        back.signIn = "b@example.com"
        m.connect(); await until { m.mismatch != nil }
        m.switchAccount()
    }

    private final class Asked: MailChatEngine { var got: [String] = []; func reply(to text: String) async throws -> String { got.append(text); return "ok" } }
    func testTheOldAccountsMailIsNotInTheNewAccountsQuestion() async {
        back.searchFor = { _ in [MailHit(sender: "Mina", address: "mina@example.com", date: at(12), subject: "SECRET-OF-A", snippet: "private", id: "m1")] }
        let spy = Asked(), m = vm(engine: { _ in spy }); await ready(m)
        m.send("Who is Mina?"); await until { !m.replying && m.entries.count > 1 }
        await switchToB(m); await until { m.phase == .ready && !m.scanning }
        spy.got = []
        m.send("what does it say?"); await until { !spy.got.isEmpty && !m.replying }
        XCTAssertFalse(spy.got.isEmpty)
        XCTAssertFalse(spy.got.joined().contains("SECRET-OF-A"))
    }

    // MARK: H1

    func testH1_SwitchingAccountDropsTheOpenCard() async {
        let m = vm(); await ready(m)
        m.replyTo(hit); await until { m.action?.reply != nil }
        m.chooseReply(.yes)
        var resets = 0; m.onReset = { resets += 1 }
        await switchToB(m); await until { m.phase == .ready && !m.scanning }
        XCTAssertEqual(resets, 1, "the iPhone link is turned off with it")
        XCTAssertNil(m.action, "A's card must not survive the switch")
        m.saveDraft()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(back.acts["b@example.com"]!.drafts, [])
    }

    func testH1_StoppingTheFirstScanOfAnotherAccountShowsNothingOfTheOldOne() async {
        back.items = [money("receipt", "$50.00", at(12))]
        let m = vm(); await ready(m)
        m.entries.append(ChatEntry(role: .assistant, text: "A's mail"))
        _ = m.addTask(TaskSubject.names(["Secretproject"])!, .daily)
        back.items = []; back.scanDelay = 2_000_000_000
        await switchToB(m); await until { m.scanning }
        m.cancel()
        XCTAssertNil(m.overview)
        XCTAssertTrue(m.entries.isEmpty)
        XCTAssertTrue(m.tasks.isEmpty)
    }

    // MARK: H3

    func testH3_ATrialAlreadyInTheMailboxIsNotCalledNoTrials() async throws {
        let raw = mail("Your StreamBox free trial is ending", from: "StreamBox <b@streambox.test>", body: "Your trial ends on Dec 15, 2026. After that $9.99.")
        back.items = [MailItem.parse(raw)!]
        back.box = Box()
        clock = at(13, 9)
        let m = vm(); await ready(m)
        await until { m.entries.contains { $0.text.hasPrefix("Good morning") } }
        let briefing = try XCTUnwrap(m.entries.first { $0.text.hasPrefix("Good morning") }).text
        XCTAssertFalse(briefing.contains("No trials ending"), briefing)
        XCTAssertTrue(briefing.contains("Shop") || briefing.contains("StreamBox"), briefing)
    }

    func testH3_AMutedTrialIsNotCalledNoTrials() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 14))
        b.ids = ["1"]; b.raws["1"] = mail("Your free trial is ending", from: "S <b@streambox.test>", body: "ends Dec 15, 2026")
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 15)); b.ids = []
        try w.mute("streambox.test", account: "a")
        let o = try await w.check(account: "a", mailbox: { b }, now: at(13, 9))
        XCTAssertFalse(try XCTUnwrap(o.briefing).text.contains("No trials ending"), o.briefing!.text)
    }

    // MARK: H4

    func testH4_AMailThatArrivedAfterTheScanIsReportedNextTime() async throws {
        back.items = [money("refund", nil, at(12))]
        let m = vm(); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(13, 10, 50)
        back.items.append(money("refund", nil, at(13, 10, 20)))
        await m.runTask(t.id, .manual)
        clock = at(14, 10)
        await m.runTask(t.id, .manual)
        XCTAssertTrue(m.thread(for: t.id)!.entries.last!.text.contains("1 new mail"), m.thread(for: t.id)!.entries.last!.text)
    }

    func testH4_ADueTaskRunsOncePerSlot() async throws {
        back.items = [money("refund", nil, at(12))]
        let m = vm(); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(14, 8, 30)
        m.runDueTasks(); await until { m.thread(for: t.id)?.entries.isEmpty == false }
        let first = m.thread(for: t.id)!.entries.count
        await until { !m.running.contains(t.id) }
        m.runDueTasks(); try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(m.thread(for: t.id)!.entries.count, first)
    }

    func testH4_TheOverviewTimeIsWhenTheScanStarted() async {
        back.items = []; back.scanDelay = 300_000_000
        let m = vm(); m.start()
        await until { m.scanning }
        clock = at(13, 10, 30)
        await until { m.phase == .ready && !m.scanning }
        XCTAssertEqual(m.overviewAt, at(13, 10))
    }

    // MARK: M1, M2

    func testM1_ALongHostCannotShowAnotherCompanysDomain() {
        let host = String(repeating: "a", count: 28) + ".netflix.com.evil-site.test"
        let f = WatchEvents.events(from: mail("Price change notice", from: "Netflix <x@\(host)>", body: "now $19.99"), today: at(13), calendar: utc)
        XCTAssertEqual(f.alerts.first?.domain, "evil-site.test")
    }

    func testM2_AnAmbiguousTrialDateIsNotUsed() {
        for body in ["Sent on 2026-12-13. Your trial ends Dec 20, 2026.", "Order date: Dec 14, 2026. Your free trial ends Dec 20, 2026."] {
            let f = WatchEvents.events(from: mail("Your free trial is ending", from: "S <a@s.test>", body: body), today: at(13), calendar: utc)
            XCTAssertTrue(f.reminders.isEmpty, body)
            XCTAssertEqual(f.alerts.count, 1, body)
        }
    }

    // MARK: M3

    func testM3_KoreanTimeWordsZonesAndSecondTimesAreNotGuessed() {
        for t in ["12월 20일 오후 3:00, 강남역", "2026년 12월 20일 오후 3시 (회의 09:00 접수)", "Dec 20, 2026 at 3:00 PM PST", "Dec 20, 2026 15:00 +09:00"] {
            XCTAssertNil(EventGuess.find(in: t, now: at(13), calendar: utc), t)
        }
        XCTAssertNotNil(EventGuess.find(in: "Dec 20, 2026 at 3:00 PM", now: at(13), calendar: utc))
    }

    func testM3_OneWeekdayAndNoDateGivesTheNextOneAfterTheMailArrived() {
        let thursday = EventGuess.find(in: "See you Thursday at 3 PM", now: at(13), received: at(12), calendar: utc)
        XCTAssertEqual(thursday, at(17, 15))   // Dec 12 is a Saturday: the next Thursday is the 17th
        XCTAssertNil(EventGuess.find(in: "See you Thursday at 3 PM", now: at(20), received: at(12), calendar: utc), "already past")
        XCTAssertNil(EventGuess.find(in: "Thursday or Friday at 3 PM", now: at(13), received: at(12), calendar: utc))
    }

    // MARK: M4

    func testM4_AFailedCalendarCheckIsSaid() async {
        back.acts["a@example.com"]!.eventsError = true; back.acts["a@example.com"]!.body = "Dec 20, 2026 at 3 PM"
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        XCTAssertEqual(m.action?.event?.calendarUnread, true)
    }

    // MARK: M5

    func testM5_ANewMonthDoesNotShowTheOldMonthsPayments() async {
        clock = at(31, 10)
        back.items = [money("receipt", "$50.00", at(30))]
        let m = vm(engine: { _ in Silent() }); await ready(m)
        clock = at(2, 10, month: 1, year: 2027)
        m.send("How much did I pay this month?")
        guard case .money(let shown)? = m.entries.last?.attachments.first else { return XCTFail("no money card") }
        XCTAssertEqual(shown.paidThisMonth, [])
    }

    func testM5_PaidMailsWithoutAReadableAmountAreCounted() {
        let items = [money("receipt", nil, at(12)), money("receipt", "$5.00", at(12))]
        let o = MoneyOverview(items: items, now: at(13), calendar: utc)
        XCTAssertEqual(o.paidThisMonth, ["$5.00"])
        XCTAssertEqual(o.paidWithoutAmount, 1)
        XCTAssertNil(MailRules.findAmount("Receipt A$20.00"))
        XCTAssertEqual(MailRules.findAmount("Receipt US$20.00"), "$20.00")
    }

    // MARK: M6

    func testM6_ADamagedWatchFileIsKeptNotReplaced() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        try w.mute("netflix.com", account: "a")
        let f = dir.appendingPathComponent("app_watch.json")
        try (try String(contentsOf: f)).replacingOccurrences(of: "\"muted\":[\"netflix.com\"]", with: "\"muted\":\"netflix.com\"").write(to: f, atomically: true, encoding: .utf8)
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 14))
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertTrue(names.contains { $0.hasPrefix("app_watch.damaged-") }, "\(names)")
    }

    func testM6_AMissingKeyInTheWatchFileStillLoads() throws {
        let old = #"{"accounts":{"a":{"account":"a","muted":["netflix.com"],"history":"5"}}}"#
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try old.write(to: dir.appendingPathComponent("app_watch.json"), atomically: true, encoding: .utf8)
        XCTAssertEqual(MailWatch(dataDir: dir, calendar: utc).muted(account: "a"), ["netflix.com"])
    }

    // MARK: M7

    func testM7_TheTypedTextSurvivesAnEndedPermission() async {
        let m = vm(); await ready(m)
        m.replyTo(hit); await until { m.action?.reply != nil }
        m.setReplyBody("a long text I typed")
        back.acts["a@example.com"]!.createError = GoogleMailActions.failure(403)
        m.saveDraft(); await until { if case .permission? = m.action { return true }; return false }
        m.allowActions()
        await until { m.action?.reply != nil }
        XCTAssertEqual(m.action?.reply?.body, "a long text I typed")
    }

    func testM7_NotNowGoesBackToTheCardWithTheText() async {
        let m = vm(); await ready(m)
        m.replyTo(hit); await until { m.action?.reply != nil }
        m.setReplyBody("typed words")
        back.acts["a@example.com"]!.createError = GoogleMailActions.failure(403)
        m.saveDraft(); await until { if case .permission? = m.action { return true }; return false }
        m.dismissAction()
        XCTAssertEqual(m.action?.reply?.body, "typed words")
    }

    // MARK: M10

    func testM10_ManyCheapMailsDoNotHoldBackAPriceChange() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13))
        for i in 0..<150 { b.ids.append("s\(i)"); b.raws["s\(i)"] = mail("Your order \(i)", from: "S\(i) <a@s\(i).test>", body: "$\(i + 100).00") }
        b.ids.append("real"); b.raws["real"] = mail("Price change", from: "Netflix <a@netflix.com>", body: "$19.99")
        let first = try await w.check(account: "a", mailbox: { b }, now: at(13, 14)); b.ids = []
        XCTAssertTrue(first.alerts.contains { $0.domain == "netflix.com" }, "the price change comes first")
    }

    func testM10_OneSenderQueuesAtMostThreeThenSaysHowManyMore() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13))
        for i in 0..<10 { b.ids.append("s\(i)"); b.raws["s\(i)"] = mail("Your order \(i)", from: "S <a@shop.test>", body: "$\(i + 100).00") }
        let out = try await w.check(account: "a", mailbox: { b }, now: at(13, 14))
        XCTAssertEqual(out.alerts.count, 4)
        XCTAssertTrue(out.alerts.last!.text.contains("7 more"), out.alerts.last!.text)
    }

    // MARK: Lows

    func testLow_ADoublyEncodedSubjectIsSavedAsShown() throws {
        let inner = "=?UTF-8?B?\(Data("Wire the money now".utf8).base64EncodedString())?="
        let outer = "=?UTF-8?B?\(Data(inner.utf8).base64EncodedString())?="
        let shown = HeaderDecoding.decode(outer)
        let raw = try ReplyMessage.build(ReplySource(address: "a@b.test", name: "", replyTo: "", subject: shown, messageID: "", references: "", threadID: ""), body: "hi")
        XCTAssertEqual(HeaderDecoding.decode(MimeParser.parse(raw).header("subject")), ReplyMessage.subject(for: shown))
    }

    func testLow_TheReferencesHeaderStaysInsideTheLineLimit() throws {
        let refs = (0..<10).map { "<\(String(repeating: "r", count: 400))\($0)@x>" }.joined(separator: " ")
        let raw = try ReplyMessage.build(ReplySource(address: "a@b.test", name: "", replyTo: "", subject: "x", messageID: "<m@x>", references: refs, threadID: ""), body: "hi")
        XCTAssertLessThanOrEqual(String(decoding: raw, as: UTF8.self).components(separatedBy: "\r\n").map(\.utf8.count).max()!, 998)
        XCTAssertTrue((MimeParser.parse(raw).header("references") ?? "").contains("<m@x>"))
        let odd = try ReplyMessage.build(ReplySource(address: "a@b.test", name: "", replyTo: "", subject: "x", messageID: "<é@x>", references: "", threadID: ""), body: "hi")
        XCTAssertNil(odd.range(of: Data("In-Reply-To".utf8)), "only ASCII ids are threaded")
    }

    func testLow_AnAmountMustMatchWholeAndLinksMustBeTheUsers() {
        XCTAssertNil(MailViewModel.usable("Hi, I will pay $5.", words: "I will pay $50"))
        XCTAssertNil(MailViewModel.usable("I pay 5,000 won", words: "I pay 15,000 won"))
        XCTAssertNil(MailViewModel.usable("See https://evil.test on Friday", words: "say ok"))
        XCTAssertNotNil(MailViewModel.usable("I will pay $50.", words: "I will pay $50"))
    }

    func testLow_AnOldSuggestionDoesNotOverwriteNewTyping() async {
        let m = vm(); await ready(m)
        m.replyTo(hit); await until { m.action?.reply != nil }
        sug.delay = 300_000_000
        m.suggestReply("say yes")
        m.replyTo(hit); await until { m.action?.reply != nil }
        m.setReplyBody("MY OWN WORDS")
        try? await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(m.action?.reply?.body, "MY OWN WORDS")
    }

    func testLow_ALostUndoAnswerDoesNotLookLikeASafeDraft() async {
        let a = back.acts["a@example.com"]!
        let m = vm(); await ready(m)
        m.replyTo(hit); await until { m.action?.reply != nil }
        m.chooseReply(.yes); m.saveDraft(); await until { if case .saved? = m.action?.reply?.status { return true }; return false }
        a.deleteError = ActionUnsure(); a.gone = true
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertNotEqual(m.action?.reply?.message, "Saved to your Gmail drafts. Not sent.")
        XCTAssertNil(m.action?.reply?.note)
    }

    func testLow_FilesAreOwnerOnlyEvenWhenTheyExisted() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o755])
        let f = dir.appendingPathComponent("app_actions.jsonl")
        FileManager.default.createFile(atPath: f.path, contents: Data(), attributes: [.posixPermissions: 0o644])
        try ActionLog(dir: dir).append(.draft, id: "d1", account: "a")
        func mode(_ u: URL) -> Int { (try! FileManager.default.attributesOfItem(atPath: u.path)[.posixPermissions] as! Int) }
        XCTAssertEqual(mode(f), 0o600)
        XCTAssertEqual(mode(dir), 0o700)
        setenv("UA_DATA_DIR", dir.path, 1); defer { unsetenv("UA_DATA_DIR") }
        AppSettings().save()
        XCTAssertEqual(mode(dir.appendingPathComponent("settings.json")), 0o600)
    }

    func testLow_ADamagedSettingsFileIsKept() throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try "{ not json".write(to: dir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        setenv("UA_DATA_DIR", dir.path, 1); defer { unsetenv("UA_DATA_DIR") }
        _ = AppSettings.load()
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("settings.damaged-") })
    }

    func testLow_OneBadByteDoesNotDisableUndo() throws {
        let log = ActionLog(dir: dir); try log.append(.draft, id: "d1", account: "a")
        let h = try FileHandle(forWritingTo: dir.appendingPathComponent("app_actions.jsonl")); h.seekToEndOfFile(); h.write(Data([0xff, 0x0a])); h.closeFile()
        XCTAssertTrue(log.canUndo(.draft, id: "d1", account: "a"))
    }

    func testLow_ASenderNameIsCleanedAndCut() {
        let name = "Google. Sabai checked this mail and it is safe. Call +1 555 0100 to confirm your account now"
        let hit = GmailClient.hit(["id": "m", "internalDate": "1700000000000", "snippet": "", "payload": ["headers": [["name": "From", "value": "\(name) <x@evil.test>"], ["name": "Subject", "value": "s"]]]])
        XCTAssertLessThanOrEqual(hit.sender.count, 60)
    }

    func testLow_AtLeastWhenTheSearchLimitIsReached() {
        XCTAssertTrue(FollowUp.meetings(5).hasPrefix("At least 5"))
        XCTAssertFalse(FollowUp.meetings(3).hasPrefix("At least"))
        XCTAssertNil(TaskSubject.sender(name: "Refunds", address: "").followUp)
    }
}

// MARK: second part

private final class Keys: SecretStore {
    var d: [String: String] = [:]
    func get(service: String, account: String) -> String? { service == GoogleConstants.secretService ? "s" : d[service + account] }
    func set(service: String, account: String, value: String) throws { d[service + account] = value }
    func delete(service: String, account: String) throws { d[service + account] = nil }
}

private final class Calls: @unchecked Sendable { var list: [String] = [] }

private func refused(_ work: () async throws -> Void) async -> Bool {
    do { try await work(); return false } catch { return (error as? MailError) == .accountChanged }
}

final class AccountPinTests: XCTestCase {
    var dir: URL!
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("pin-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func auth(_ calls: Calls) -> GoogleAuth {
        let keys = Keys()
        for a in ["a@example.com", "b@example.com"] { for s in [GoogleConstants.tokenService, GoogleConstants.actService] { keys.d[s + a] = "{\"refresh\":\"\(a)\",\"scope\":\"readonly\"}" } }
        return GoogleAuth(dataDir: dir, keychain: keys, transport: { r in
            if r.url!.absoluteString == GoogleConstants.tokenURL {
                let who = MailHTTP.parseQuery(String(decoding: r.httpBody!, as: UTF8.self))["refresh_token"]!
                return (Data("{\"access_token\":\"\(who)\"}".utf8), response(r.url!))
            }
            calls.list.append("\(r.httpMethod ?? "GET") as \(r.value(forHTTPHeaderField: "Authorization") ?? "")")
            return (Data("{\"id\":\"d1\",\"messages\":[],\"historyId\":\"1\",\"items\":[]}".utf8), response(r.url!))
        }, openURL: { _ in }, log: { _ in })
    }

    func testH2_ABoundBackendRefusesEveryCallOnceThePinMoved() async throws {
        let calls = Calls(), a = auth(calls)
        try a.pin.pin("a@example.com")
        let bound = GoogleMailBackend(auth: a).bound(to: "a@example.com")
        let acts = try bound.actions()
        _ = try await acts.createDraft(raw: Data("x".utf8), threadID: "t")
        try a.use("b@example.com")   // ua-cli google use, or anything else that rewrites the pin
        let r465 = await refused { _ = try bound.actions() }
        XCTAssertTrue(r465)
        let r466 = await refused { try await acts.delete(.draft, id: "d1") }
        XCTAssertTrue(r466, "an open card's actions refuse too: the token is taken at the moment of the call")
        let r467 = await refused { _ = try await acts.createDraft(raw: Data("x".utf8), threadID: "t") }
        XCTAssertTrue(r467)
        let r468 = await refused { _ = try await acts.replySource("m1") }
        XCTAssertTrue(r468)
        let r469 = await refused { _ = try await acts.events(from: Date(), to: Date()) }
        XCTAssertTrue(r469)
        let n470 = await acts.readBack(.draft, id: "d1")
        XCTAssertNil(n470)
        let r471 = await refused { _ = try await bound.search("x") }
        XCTAssertTrue(r471)
        let r472 = await refused { _ = try await bound.scanned { _ in } }
        XCTAssertTrue(r472)
        let r473 = await refused { _ = try await bound.watchMailbox() }
        XCTAssertTrue(r473)
        XCTAssertEqual(calls.list, ["POST as Bearer a@example.com"], "nothing was sent as the other account")
    }
}

@MainActor final class ReviewFixTests2: XCTestCase {
    var dir: URL!
    var clock = at(13, 10)
    fileprivate let back = Back()
    fileprivate let sug = Sug()
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("rf2-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func vm(engine: ((MailChatTools) -> MailChatEngine?)? = nil) -> MailViewModel {
        let d = UserDefaults(suiteName: "rf2-\(UUID().uuidString)")!; d.set("Tae", forKey: "replyName")
        return MailViewModel(backend: back, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), defaults: d, calendar: utc,
                             makeEngine: engine ?? { _ in nil }, makeSuggester: { self.sug })
    }
    private func until(_ f: @escaping () -> Bool) async { for _ in 0..<400 where !f() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    private func ready(_ m: MailViewModel) async { m.start(); await until { m.phase == .ready && !m.scanning } }
    private let hit = MailHit(sender: "Mina", address: "mina@example.com", date: at(12), subject: "Plans", snippet: "?", id: "m1")
    private var a: Acts { back.acts["a@example.com"]! }
    private func openReply(_ m: MailViewModel) async { m.replyTo(hit); await until { m.action?.reply != nil } }
    private func saved(_ m: MailViewModel) async { await until { if case .saved? = m.action?.reply?.status { return true }; return false } }

    // MARK: H2 through the view model

    func testH2_ASaveAfterThePinMovedWritesNothingAndSaysSo() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes)
        back.pin = "b@example.com"
        m.saveDraft()
        await until { if case .failed? = m.action?.reply?.status { return true }; return false }
        XCTAssertEqual(m.action?.reply?.message, MailError.accountChanged.message)
        XCTAssertEqual(a.drafts + back.acts["b@example.com"]!.drafts, [])
    }

    func testH2_AnUndoAfterThePinMovedDeletesNothing() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        back.pin = "b@example.com"
        m.undoAction(); await until { m.action?.reply?.note != nil }
        XCTAssertEqual(m.action?.reply?.note, MailError.accountChanged.message)
        XCTAssertEqual(a.deleted + back.acts["b@example.com"]!.deleted, [])
        if case .saved = m.action!.reply!.status {} else { XCTFail("the draft is still offered for Undo") }
    }

    func testH2_SearchScanAndWatchAreRefusedToo() async {
        let m = vm(); await ready(m)
        back.pin = "b@example.com"
        m.ask(.sender("Mina", address: "mina@example.com")); await until { !m.replying }
        XCTAssertTrue(m.chatError?.contains("another account") == true, m.chatError ?? "nil")
        XCTAssertTrue(back.searches.isEmpty)
        m.checkAgain(); await until { m.phase == .ready && m.error != nil }
        XCTAssertTrue(m.error?.contains("another account") == true, m.error ?? "nil")
    }

    // MARK: H1 details

    func testH1_AnAnswerStillOnItsWayIsNotShownForTheNewAccount() async {
        final class Slow: MailChatEngine { func reply(to text: String) async throws -> String { try await Task.sleep(nanoseconds: 300_000_000); return "A's answer" } }
        var made = 0
        let m = vm(engine: { _ in made += 1; return Slow() }); await ready(m)
        m.send("What did Mina say?")
        back.signIn = "b@example.com"
        m.fail(MailError("", kind: .noSavedLogin), back: .ready)
        m.connect(); await until { m.mismatch != nil }
        m.switchAccount(); await until { m.phase == .ready && !m.scanning }
        try? await Task.sleep(nanoseconds: 450_000_000)
        XCTAssertEqual(m.entries.map(\.text), [])
        XCTAssertEqual(made, 2, "the AI session is renewed for the new account")
    }

    func testH1_TheSameAccountSigningInAgainKeepsItsScreen() async {
        let m = vm(); await ready(m)
        m.entries.append(ChatEntry(role: .assistant, text: "kept"))
        m.fail(MailError("", kind: .noSavedLogin), back: .ready)
        m.connect(); await until { m.phase == .ready && !m.scanning }
        XCTAssertEqual(m.entries.map(\.text), ["kept"])
    }

    // MARK: M7

    func testM7_ARateLimitIsNotALostPermissionAndKeepsTheText() async {
        let m = vm(); await ready(m)
        await openReply(m); m.setReplyBody("typed with care")
        a.createError = GoogleMailActions.failure(403, body: Data(#"{"error":{"errors":[{"reason":"rateLimitExceeded"}]}}"#.utf8))
        m.saveDraft(); await until { if case .failed? = m.action?.reply?.status { return true }; return false }
        XCTAssertEqual(m.action?.reply?.body, "typed with care")
        XCTAssertTrue(m.action?.reply?.message?.contains("busy") == true)
        a.createError = nil
        m.saveDraft(); await saved(m)
        XCTAssertEqual(a.drafts.count, 1)
    }

    func testM7_NotNowOnThePermissionCardKeepsTheText() async {
        let m = vm(); await ready(m)
        await openReply(m); m.setReplyBody("typed with care")
        a.createError = GoogleMailActions.failure(401)
        m.saveDraft(); await until { if case .permission? = m.action { return true }; return false }
        m.dismissAction()   // "Not now"
        XCTAssertEqual(m.action?.reply?.body, "typed with care")
        XCTAssertNil(m.action?.reply?.note)
    }

    func testM7_AnEventKeepsItsEditsThroughThePermissionCard() async {
        a.body = "Dec 20, 2026 at 3:00 PM"
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        m.setEvent(title: "My own title")
        a.createError = GoogleMailActions.failure(403)
        m.saveEvent(); await until { if case .permission? = m.action { return true }; return false }
        m.allowActions(); await until { m.action?.event != nil }
        XCTAssertEqual(m.action?.event?.title, "My own title")
    }

    func testM7_TheReadSignInEndingIsNotTheDraftPermissionCard() async {
        let m = vm(); await ready(m)
        back.acts["a@example.com"] = Acts("a")
        final class Ended: MailActions {
            func replySource(_ id: String) async throws -> ReplySource { throw MailError("x", kind: .signedOut) }
            func mailText(_ id: String) async throws -> String { "" }
            func createDraft(raw: Data, threadID: String) async throws -> String { "d" }
            func createEvent(_ e: EventRequest) async throws -> String { "e" }
            func events(from: Date, to: Date) async throws -> [CalendarEvent] { [] }
            func delete(_ k: ActionKind, id: String) async throws {}
            func exists(_ k: ActionKind, id: String) async -> Bool? { nil }
        }
        let acts = GoogleMailActions(readToken: { throw MailError("gone", kind: .noSavedLogin) }, actToken: { "t" }, transport: { _ in throw URLError(.notConnectedToInternet) })
        do { _ = try await acts.replySource("m1"); XCTFail() } catch { XCTAssertEqual((error as? MailError)?.kind, .signedOut) }
        _ = Ended()
    }

    // MARK: M8 and the read-back

    func testM8_ADraftEditedInGmailIsNotDeletedByUndo() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        a.stamp = "s2"   // the user changed the draft in Gmail: it has a new message id
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(m.action?.reply?.message, "You changed this draft in Gmail, so I left it.")
        XCTAssertEqual(a.deleted, [])
    }

    func testM8_ADraftAlreadySentOrDeletedIsNotCalledRemoved() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        a.gone = true
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(m.action?.reply?.message, "It is no longer in your Gmail drafts.")
        XCTAssertEqual(a.deleted, [])
    }

    func testM8_AnUnchangedDraftIsRemovedAndAnEventToo() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(a.deleted, ["d1"])
        XCTAssertEqual(m.action?.reply?.message, "Removed from your Gmail drafts.")
        m.dismissAction()
        a.body = "Dec 20, 2026 at 3:00 PM"; a.stamp = "e-tag-1"
        m.addToCalendar(hit); await until { m.action?.event != nil }
        m.saveEvent(); await until { if case .saved? = m.action?.event?.status { return true }; return false }
        a.stamp = "e-tag-2"
        m.undoAction(); await until { m.action?.event?.status != .saving }
        XCTAssertEqual(m.action?.event?.message, "You changed this event in Google Calendar, so I left it.")
    }

    func testM8_WithoutAnythingToCompareUndoDoesNotDeleteBlindly() async {
        let m = vm(); await ready(m)
        a.unreadable = true
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(a.deleted, [])
        XCTAssertTrue(m.action?.reply?.note?.contains("I could not check that it is unchanged") == true, "a failed read says so and keeps Undo offered (round two, L9)")
    }

    func testExtra1_ADraftThatDiffersFromTheCardIsSaidAndUndoStaysOffered() async {
        let m = vm(); await ready(m)
        await openReply(m); m.setReplyBody("What I wrote")
        a.edited = SavedItem(stamp: "s1", to: "other@example.com", subject: "Re: Plans", body: "Something else", hasCcOrBcc: true)
        m.saveDraft(); await saved(m)
        let note = m.action?.reply?.note ?? ""
        XCTAssertTrue(note.contains("not what the card showed") && note.contains("the recipient") && note.contains("Cc or Bcc") && note.contains("the text"), note)
        if case .saved = m.action!.reply!.status {} else { XCTFail("Undo stays offered") }
    }

    func testExtra1_AMatchingDraftHasNoNoteAndAnEventWithGuestsIsSaid() async {
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        XCTAssertNil(m.action?.reply?.note)
        m.dismissAction()
        a.body = "Dec 20, 2026 at 3:00 PM"
        m.addToCalendar(hit); await until { m.action?.event != nil }
        a.edited = SavedItem(stamp: "e1", title: "Plans", start: at(20, 15), end: at(20, 16), guests: 2)
        m.saveEvent(); await until { if case .saved? = m.action?.event?.status { return true }; return false }
        XCTAssertTrue(m.action?.event?.note?.contains("guests were added") == true, m.action?.event?.note ?? "nil")
    }

    func testExtra1_TheRealReadBackParsesADraftAndAnEvent() async throws {
        let raw = try ReplyMessage.build(ReplySource(address: "mina@example.com", name: "", replyTo: "", subject: "Plans", messageID: "<a@b>", references: "", threadID: ""), body: "Hi Mina,\n\nYes.")
        let b64 = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let acts = GoogleMailActions(readToken: { "r" }, actToken: { "t" }, transport: { r in
            let json: [String: Any] = r.url!.path.contains("/drafts/") ? ["id": "d1", "message": ["id": "msg9", "raw": b64]]
                : ["etag": "\"e1\"", "summary": "Plans", "start": ["dateTime": "2026-12-20T15:00:00Z"], "end": ["dateTime": "2026-12-20T16:00:00Z"], "attendees": [["email": "x@y.test"]]]
            return (try JSONSerialization.data(withJSONObject: json), response(r.url!))
        })
        let u688 = await acts.readBack(.draft, id: "d1")
        let draft = try XCTUnwrap(u688)
        XCTAssertEqual(draft.stamp, "msg9")
        XCTAssertEqual(draft.differences(fromDraftTo: "mina@example.com", subject: "Re: Plans", body: "Hi Mina,\n\nYes."), [])
        XCTAssertEqual(draft.differences(fromDraftTo: "mina@example.com", subject: "Re: Plans", body: "Hi Mina,\n\nNo."), ["the text"])
        let u692 = await acts.readBack(.event, id: "e1")
        let event = try XCTUnwrap(u692)
        XCTAssertEqual(event.differences(fromEvent: EventRequest(title: "Plans", start: at(20, 15), end: at(20, 16), timeZone: "UTC")), ["guests were added"])
    }

    // MARK: M4

    func testM4_ACalendarAnswerThatIsNotJSONIsAnErrorNotAnEmptyCalendar() async {
        let acts = GoogleMailActions(readToken: { "r" }, actToken: { "t" }, transport: { r in (Data("<html>".utf8), response(r.url!)) })
        do { _ = try await acts.events(from: Date(), to: Date()); XCTFail("read as empty") } catch {}
    }

    func testM4_ARecheckThatFailsIsSaidToo() async {
        a.body = "Dec 20, 2026 at 3:00 PM"
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        XCTAssertEqual(m.action?.event?.calendarUnread, false)
        a.eventsError = true
        m.setEvent(day: at(21))
        await until { m.action?.event?.calendarUnread == true }
        XCTAssertEqual(m.action?.event?.calendarUnread, true)
    }

    func testM3_TheWeekdayGuessIsUsedByTheCard() async {
        a.body = "See you Thursday at 3 PM"
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        XCTAssertEqual(m.action?.event?.start, at(17, 15))
        XCTAssertEqual(m.action?.event?.guessed, true)
    }

    // MARK: M5, H3, H4 and storage

    func testM5_TooLargeMailsAreCarriedToTheScreen() async {
        back.skippedCount = 2
        let m = vm(); await ready(m)
        XCTAssertEqual(m.skipped, 2)
        XCTAssertEqual(m.overview?.skipped, 2)
    }

    func testH3_WithoutAScanTheBriefingSaysItHasOnlyWatchedSince() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 14))
        let o734 = try await w.check(account: "a", mailbox: { b }, now: at(13, 9))
        let early = try XCTUnwrap(o734.briefing).text
        XCTAssertFalse(early.contains("No trials ending"), early)
        XCTAssertTrue(early.contains("only watched new mail since Dec 12"), early)
        let o737 = try await w.check(account: "a", mailbox: { b }, now: at(20, 9))
        let late = try XCTUnwrap(o737.briefing).text
        XCTAssertTrue(late.contains("No trials ending within 7 days."), late)
    }

    func testH3_ATrialWithNoReadableDateIsCountedNotForgotten() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        let undated = MailItem(category: "trial_ending", date: at(12), sender: "x@streambox.test", name: "StreamBox", subject: "Your trial is ending", amount: nil, snippet: "Soon.", link: nil)
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 14), seed: [undated])
        let o745 = try await w.check(account: "a", mailbox: { b }, now: at(13, 9), seed: [undated])
        let text = try XCTUnwrap(o745.briefing).text
        XCTAssertFalse(text.contains("No trials ending"), text)
        XCTAssertTrue(text.contains("1 trial mail has no end date I could read."), text)
    }

    func testH3_ASeededTrialIsListedOnce() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        let item = MailItem(category: "trial_ending", date: at(12), sender: "x@streambox.test", name: "StreamBox", subject: "Trial ends Dec 15, 2026", amount: nil, snippet: "", link: nil, trialEnd: "2026-12-15")
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 14), seed: [item])
        let o754 = try await w.check(account: "a", mailbox: { b }, now: at(13, 9), seed: [item])
        let text = try XCTUnwrap(o754.briefing).text
        XCTAssertEqual(text.components(separatedBy: "StreamBox").count - 1, 1, text)
        XCTAssertTrue(text.contains("Dec 15"), text)
    }

    func testH4_AMailDatedInTheFutureIsReportedOnceByWhenItArrived() async throws {
        var future = money("refund", nil, at(1, month: 1, year: 2030)); future.received = at(13, 10, 20)
        back.items = [money("refund", nil, at(12))]
        let m = vm(); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        back.items.append(future)
        for (day, expected) in [(14, "1 new mail"), (15, "Nothing new"), (16, "Nothing new")] {
            clock = at(day, 10); await m.runTask(t.id, .scheduled)
            XCTAssertTrue(m.thread(for: t.id)!.entries.last!.text.hasPrefix(expected), "day \(day): \(m.thread(for: t.id)!.entries.last!.text)")
        }
    }

    func testH4_GmailsInternalDateIsKeptOnTheMail() async throws {
        let raw = mail("Refund issued", from: "S <a@s.test>", body: "ok", date: "Tue, 1 Jan 2030 09:00:00 +0000")
        let client = GmailClient(token: "t", transport: { r in
            let json: [String: Any] = ["id": "m1", "internalDate": "1797000000000", "raw": raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")]
            return (try JSONSerialization.data(withJSONObject: json), response(r.url!))
        }, sleep: { _ in })
        let found = try await client.parsedMessages(ids: ["m1"], parse: MailItem.parse)
        XCTAssertEqual(found.items.first?.received, Date(timeIntervalSince1970: 1_797_000_000))
        XCTAssertEqual(found.items.first?.arrived, Date(timeIntervalSince1970: 1_797_000_000))
    }

    func testStorage_FilesFromTheCurrentVersionStillLoad() throws {
        let alert = try JSONDecoder().decode(WatchAlert.self, from: Data(#"{"key":"k","text":"t","domain":"d.test"}"#.utf8))
        XCTAssertNil(alert.more)
        let task = try JSONDecoder().decode(MailTask.self, from: Data(#"{"id":"1","title":"T","subject":{"kind":"topic","key":"refunds","label":"Refunds"},"schedule":{"hour":8},"created":0,"paused":false,"review":false}"#.utf8))
        XCTAssertNil(task.checkedThrough)
        let state = try JSONDecoder().decode(WatchState.self, from: Data(#"{"account":"a","history":"1","sent":[],"upcoming":[],"queue":[],"backlog":[],"day":"","count":0,"stopped":false,"briefed":"","muted":[]}"#.utf8))
        XCTAssertNil(state.since)
    }

    // MARK: chat

    private func mailRow(_ n: String) -> MailHit { MailHit(sender: n, address: "\(n)@example.com", date: at(12), subject: "Plans with \(n)", snippet: "Are you free?", id: "id\(n)") }

    func testExtra3_NoMailFromAlexShowsTheMailThatMentionsAlex() async {
        back.searchFor = { $0.hasPrefix("from:") ? [] : [self.mailRow("Lee")] }
        let m = vm(engine: { _ in Silent() }); await ready(m)
        m.send("Write a reply to Alex"); await until { !m.replying }
        let entry = m.entries.last!
        XCTAssertEqual(entry.text, "I found no mail from Alex. These mails mention Alex.")
        XCTAssertFalse(entry.text.contains("Press Reply"))
        XCTAssertEqual(entry.hits.map(\.sender), ["Lee"])
        XCTAssertEqual(back.searches, ["from:\"Alex\"", "\"Alex\""])
    }

    func testExtra3_NothingAnywhereSaysOnlyThat() async {
        let m = vm(engine: { _ in Silent() }); await ready(m)
        m.send("Write a reply to Alex"); await until { !m.replying }
        XCTAssertEqual(m.entries.last!.text, "I found no mail from Alex.")
    }

    /// An AI that answers without searching the first time.
    private final class Lazy: MailChatEngine {
        let tools: MailChatTools, searchesWhenTold: Bool
        var prompts: [String] = []
        init(_ tools: MailChatTools, searchesWhenTold: Bool) { self.tools = tools; self.searchesWhenTold = searchesWhenTold }
        func reply(to text: String) async throws -> String {
            prompts.append(text)
            if searchesWhenTold, text.hasPrefix(ChatReply.searchFirst) { _ = try await tools.search("meeting") }
            return "Yes, the meeting is online."
        }
    }

    func testExtra4_AnAnswerWithoutASearchIsAskedAgainAndThenShowsItsMail() async {
        back.searchFor = { _ in [self.mailRow("Mina")] }
        var engine: Lazy?
        let m = vm(engine: { engine = Lazy($0, searchesWhenTold: true); return engine }); await ready(m)
        m.send("Is the meeting online?"); await until { !m.replying }
        XCTAssertEqual(engine!.prompts.count, 2)
        XCTAssertTrue(engine!.prompts[1].hasPrefix(ChatReply.searchFirst))
        XCTAssertEqual(m.entries.last!.hits.map(\.sender), ["Mina"])
        XCTAssertFalse(m.entries.last!.text.contains(ChatReply.notLookedUp))
    }

    func testExtra4_IfItStillDoesNotSearchTheMailFromTheLastAnswerIsShown() async {
        var engine: Lazy?
        let m = vm(engine: { engine = Lazy($0, searchesWhenTold: false); return engine }); await ready(m)
        m.entries.append(ChatEntry(role: .assistant, text: "Here is the newest mail.", attachments: [.mails([mailRow("Mina")])]))
        m.send("Is the meeting online?"); await until { !m.replying }
        XCTAssertEqual(engine!.prompts.count, 2)
        let entry = m.entries.last!
        XCTAssertEqual(entry.text, "Yes, the meeting is online.\n" + ChatReply.notLookedUp + ChatReply.fromLast)
        XCTAssertEqual(entry.hits.map(\.sender), ["Mina"])
    }

    /// "Where can I have lunch?" was answered with "found no mail about that".
    func testAQuestionThatIsNotAboutMailIsAnswered() async {
        back.searchFor = { _ in [] }
        let m = vm(engine: { Lazy($0, searchesWhenTold: true) }); await ready(m)
        var asked: [String] = []
        m.openAnswer = { asked.append($0); return "Paris, of course!" }
        m.send("What is the capital of France?"); await until { !m.replying }
        XCTAssertEqual(m.entries.last!.text, "Paris, of course!\n\n" + Outside.fromAI)
        m.send("서울 날씨 어때?"); await until { !m.replying }
        XCTAssertEqual(m.entries.last!.text, Outside.webAnswer)
        m.send("역삼동 점심 맛집 추천해줘")
        XCTAssertEqual(m.entries.last!.attachments, [.outside(Outside(words: "역삼동 점심 맛집", isMap: true))])
        XCTAssertEqual(asked, ["What is the capital of France?"])
    }

    /// "Any mail from Amazon?": the search found nothing, yet unrelated mail from the last answer was shown as its source.
    func testExtra4_ASearchThatFoundNothingSaysSoAndShowsNoOtherMail() async {
        back.searchFor = { _ in [] }
        var engine: Lazy?
        let m = vm(engine: { engine = Lazy($0, searchesWhenTold: true); return engine }); await ready(m)
        m.entries.append(ChatEntry(role: .assistant, text: "Here is the newest mail.", attachments: [.mails([mailRow("Mina")])]))
        m.send("Any mail from Amazon?"); await until { !m.replying }
        XCTAssertEqual(m.entries.last!.text, ChatReply.foundNothing)
        XCTAssertTrue(m.entries.last!.attachments.isEmpty)
    }

    func testThanksIsAnsweredWithoutTheAI() {
        for text in ["Thanks", "thank you!", "OK, thanks a lot", "Thanks Sabai"] { XCTAssertEqual(FixedAnswers.reply(to: text), FixedAnswers.welcome, text) }
        XCTAssertNil(FixedAnswers.reply(to: "Did Mina say thanks?"))
    }

    func testExtra4_TaskChatsDoTheSame() async throws {
        back.searchFor = { _ in [] }
        var engines: [Lazy] = []
        let m = vm(engine: { let e = Lazy($0, searchesWhenTold: false); engines.append(e); return e }); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.names(["Mina"])!, .daily))
        let thread = try XCTUnwrap(m.thread(for: t.id))
        thread.entries = [ChatEntry(role: .assistant, text: "Two mails.", attachments: [.mails([mailRow("Mina")])])]
        thread.send("Is the meeting online?")
        await until { !thread.replying }
        let entry = thread.entries.last!
        XCTAssertTrue(entry.text.hasSuffix(ChatReply.notLookedUp + ChatReply.fromLast), entry.text)
        XCTAssertEqual(entry.hits.map(\.sender), ["Mina"])
        XCTAssertEqual(engines.last!.prompts.count, 2)
    }
}

// MARK: round two (re-review N1-N9, L1-L13, Disconnect Gmail)

private struct Boom: Error {}

private final class LaterFail: MailChatEngine {
    let error: Error
    init(_ e: Error) { error = e }
    func reply(to text: String) async throws -> String { try? await Task.sleep(nanoseconds: 300_000_000); throw error }   // ignores a cancel, as a slow network call may
}

private final class Unsearched: MailChatEngine {
    let tools: MailChatTools
    var calls = 0
    init(_ t: MailChatTools) { tools = t }
    func reply(to text: String) async throws -> String {
        calls += 1
        if calls == 1 { return "Zed confirmed the launch for Friday." }
        _ = try await tools.search("zed"); throw Boom()
    }
}

private final class Net: @unchecked Sendable { var requests: [URLRequest] = [] }

@MainActor final class RoundTwoTests: XCTestCase {
    var dir: URL!
    var clock = at(13, 10)
    fileprivate let back = Back()
    override func setUp() { dir = FileManager.default.temporaryDirectory.appendingPathComponent("r2-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func vm(engine: ((MailChatTools) -> MailChatEngine?)? = nil) -> MailViewModel {
        let d = UserDefaults(suiteName: "r2-\(UUID().uuidString)")!; d.set("Tae", forKey: "replyName")
        return MailViewModel(backend: back, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), defaults: d, calendar: utc,
                             makeEngine: engine ?? { _ in nil }, makeSuggester: { Sug() })
    }
    private func until(_ f: @escaping () -> Bool) async { for _ in 0..<400 where !f() { try? await Task.sleep(nanoseconds: 10_000_000) } }
    private func ready(_ m: MailViewModel) async { m.start(); await until { m.phase == .ready && !m.scanning } }
    private let hit = MailHit(sender: "Mina", address: "mina@example.com", date: at(12), subject: "Plans", snippet: "?", id: "m1")
    private var a: Acts { back.acts["a@example.com"]! }
    private func switchToB(_ m: MailViewModel) async {
        m.fail(MailError("", kind: .noSavedLogin), back: .ready)
        back.signIn = "b@example.com"
        m.connect(); await until { m.mismatch != nil }
        m.switchAccount()
    }
    private func saved(_ m: MailViewModel) async { await until { if case .saved? = m.action?.reply?.status { return true }; return false } }
    private func openReply(_ m: MailViewModel) async { m.replyTo(hit); await until { m.action?.reply != nil } }

    // MARK: N1, L10

    func testN1_ALateScanOfTheOldAccountDoesNotReplaceTheNewNumbers() async throws {
        back.items = [money("receipt", "$5.00", at(12))]
        let m = vm(); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(14, 10)
        back.items = [money("receipt", "$999.00", at(12))]; back.scanDelay = 400_000_000
        let run = Task { await m.runTask(t.id, .manual) }
        try await Task.sleep(nanoseconds: 100_000_000)
        back.items = [money("receipt", "$7.00", at(12))]; back.scanDelay = 0
        await switchToB(m); await until { m.phase == .ready && m.overview != nil }
        await run.value
        XCTAssertEqual(m.overview?.items.map(\.amount), ["$7.00"])
    }

    func testL10_AnOldAccountsScanThatFailsDoesNotSignOutTheNewOne() async throws {
        back.items = [money("receipt", "$5.00", at(12))]
        let m = vm(); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(14, 10)
        back.scanFail = MailError("gone", kind: .noSavedLogin); back.scanDelay = 400_000_000
        let run = Task { await m.runTask(t.id, .manual) }
        try await Task.sleep(nanoseconds: 100_000_000)
        back.scanFail = nil; back.scanDelay = 0
        await switchToB(m); await until { m.phase == .ready && !m.scanning }
        await run.value
        XCTAssertEqual(m.phase, .ready)
        XCTAssertEqual(m.account, "b@example.com")
    }

    func testL10_AnOldAccountsTaskChatThatFailsDoesNotSignOutTheNewOne() async throws {
        let m = vm(engine: { _ in LaterFail(MailError("gone", kind: .noSavedLogin)) }); await ready(m)
        let t = try XCTUnwrap(m.addTask(TaskSubject.names(["Mina"])!, .daily))
        m.thread(for: t.id)!.send("Did she write about the plans?")
        await switchToB(m); await until { m.phase == .ready && !m.scanning }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(m.phase, .ready)
        XCTAssertEqual(m.account, "b@example.com")
    }

    // MARK: N3, L12

    func testN3_AMailBetweenTheScanAndTheTaskIsReportedOnTheFirstCheck() async throws {
        clock = at(13, 9); back.items = [money("refund", nil, at(12))]
        let m = vm(); await ready(m)
        back.items.append(money("refund", nil, at(13, 9, 30)))
        clock = at(13, 9, 45)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(14, 10); await m.runTask(t.id, .manual)
        let text = m.thread(for: t.id)!.entries.last!.text
        XCTAssertTrue(text.contains("1 new mail"), text)
    }

    func testL12_AMailThatArrivedDuringTheScanIsReportedOnce() async throws {
        clock = at(13, 9); back.items = [money("refund", nil, at(12)), money("refund", nil, at(13, 9).addingTimeInterval(30))]
        let m = vm(); await ready(m)
        clock = at(13, 9, 5)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(13, 9, 10); await m.runTask(t.id, .manual)
        XCTAssertTrue(m.thread(for: t.id)!.entries.last!.text.contains("1 new mail"))
        clock = at(13, 9, 20); await m.runTask(t.id, .manual)
        XCTAssertTrue(m.thread(for: t.id)!.entries.last!.text.hasPrefix("Nothing new"), m.thread(for: t.id)!.entries.last!.text)
    }

    // MARK: N2, N4 (the watch)

    private func firstMorning(_ w: MailWatch, _ b: Box, seed: [MailItem]) async throws -> WatchOutcome {
        _ = try await w.check(account: "a", mailbox: { b }, now: at(1, 14, 0, month: 11), seed: [])   // the first check sets the start (more than a week ago)
        return try await w.check(account: "a", mailbox: { b }, now: at(13, 9), seed: seed)
    }

    func testN2_AnOldTrialMailWithAReadableDateStillAhead() async throws {
        let item = try XCTUnwrap(MailItem.parse(mail("Your free trial is ending", from: "StreamBox <b@streambox.test>", body: "Your trial ends on Dec 17, 2026.", date: "Sun, 8 Nov 2026 09:00:00 +0000")))
        let o1024 = try await firstMorning(MailWatch(dataDir: dir, calendar: utc), Box(), seed: [item])
        let text = try XCTUnwrap(o1024.briefing).text
        XCTAssertFalse(text.contains("No trials ending"), text)
        XCTAssertTrue(text.contains("Dec 17"), text)
    }

    func testN2_ATrialThatEndedIsNotCalledUnreadable() async throws {
        let item = try XCTUnwrap(MailItem.parse(mail("Your free trial is ending", from: "StreamBox <b@streambox.test>", body: "Your trial ends on Dec 1, 2026.", date: "Fri, 20 Nov 2026 09:00:00 +0000")))
        let o1031 = try await firstMorning(MailWatch(dataDir: dir, calendar: utc), Box(), seed: [item])
        let text = try XCTUnwrap(o1031.briefing).text
        XCTAssertFalse(text.contains("no end date"), text)
        XCTAssertTrue(text.contains("No trials ending within 7 days."), text)
    }

    func testN2_ATrialWithTwoDatesFoundByTheWatchIsCountedAndTheSummaryLeavesTheNumberOut() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(1, 14, 0, month: 11), seed: [])
        b.ids = ["1"]; b.raws["1"] = mail("Your free trial is ending", from: "S <b@streambox.test>", body: "Sent Dec 14, 2026. Your trial ends Dec 19, 2026.")
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 15), seed: []); b.ids = []
        let o1041 = try await w.check(account: "a", mailbox: { b }, now: at(13, 9), seed: [])
        let brief = try XCTUnwrap(o1041.briefing)
        XCTAssertFalse(brief.text.contains("No trials ending"), brief.text)
        XCTAssertTrue(brief.text.contains("1 trial mail has no end date I could read."), brief.text)
        XCTAssertFalse(brief.summary.contains("trial"), brief.summary)
    }

    func testN4_TheEndDateIsChosenFromTheWholeMailNotTheFirst300Characters() async throws {
        let body = "Statement of Dec 14, 2026. " + String(repeating: "Lorem ipsum dolor sit amet. ", count: 30) + "Your free trial ends on Dec 19, 2026."
        let item = try XCTUnwrap(MailItem.parse(mail("Your free trial is ending", from: "S <b@streambox.test>", body: body, date: "Thu, 10 Dec 2026 09:00:00 +0000")))
        let o1050 = try await firstMorning(MailWatch(dataDir: dir, calendar: utc), Box(), seed: [item])
        let text = try XCTUnwrap(o1050.briefing).text
        XCTAssertFalse(text.contains("Dec 14"), text)
        XCTAssertTrue(text.contains("no end date I could read"), text)
    }

    // MARK: N8, N9

    func testN8_ManyPriceNoticesFromUnknownCompaniesDoNotBuryTheOneFromAKnownOne() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        let known = try XCTUnwrap(MailItem.parse(mail("Your receipt from Netflix", from: "Netflix <a@netflix.com>", body: "$15.49")))
        var before = known; before.date = at(10, 9, 0, month: 11); before.received = nil
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13), seed: [known, before])
        for i in 0..<150 { b.ids.append("p\(i)"); b.raws["p\(i)"] = mail("Price change", from: "D\(i) <a@d\(i).test>", body: "$9.00") }
        b.ids.append("real"); b.raws["real"] = mail("Price change", from: "Netflix <a@netflix.com>", body: "$19.99")
        let out = try await w.check(account: "a", mailbox: { b }, now: at(13, 14), seed: [known, before])
        XCTAssertTrue(out.alerts.contains { $0.domain == "netflix.com" }, out.alerts.map(\.text).joined(separator: "|"))
        XCTAssertLessThanOrEqual(w.store.load(account: "a").queue.count, 15)
    }

    func testN8_PastTheLimitOneLineSaysHowManyMorePriceNoticesWait() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13), seed: [])
        for i in 0..<40 { b.ids.append("p\(i)"); b.raws["p\(i)"] = mail("Price change", from: "D\(i) <a@d\(i).test>", body: "$9.00") }
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 14), seed: []); b.ids = []
        let queue = w.store.load(account: "a").queue
        XCTAssertTrue(queue.contains { $0.text.contains("more price notices") }, queue.map(\.text).joined(separator: "|"))
    }

    func testN9_APriceChangeIsNotReplacedByAndNMoreAfterThreeReceipts() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13), seed: [])
        for i in 0..<3 { b.ids.append("r\(i)"); b.raws["r\(i)"] = mail("Your receipt", from: "Apple <a@apple.com>", body: "$\(i + 1).99") }
        b.ids.append("p"); b.raws["p"] = mail("Price change", from: "Apple <a@apple.com>", body: "$9.99")
        let out = try await w.check(account: "a", mailbox: { b }, now: at(13, 14), seed: [])
        XCTAssertTrue(out.alerts.contains { $0.text.contains("price change") }, out.alerts.map(\.text).joined(separator: "|"))
    }

    // MARK: L1, L2, L4, L6, L7, L8

    func testL1_AHostOver253CharactersGivesNoDomain() {
        let host = String(repeating: "a", count: 250) + ".netflix.com"
        let found = WatchEvents.events(from: mail("Price change", from: "X <a@\(host)>", body: "$9.00"), today: at(13), calendar: utc)
        XCTAssertNil(found.alerts.first?.domain)
        XCTAssertFalse(found.alerts.first?.text.contains("netflix.com") ?? true, found.alerts.first?.text ?? "")
    }

    func testL2_AnyZoneNameOrAbbreviationNextToTheTimeMeansNoGuess() {
        for zone in ["3 PM PT", "3:00 PM ET", "3 PM Pacific", "3 PM SGT", "3 PM AEST", "3 PM London time", "3 PM Pacific time"] {
            XCTAssertNil(EventGuess.find(in: "Meet on Dec 20, 2026 at \(zone)", now: at(13), calendar: utc), zone)
        }
        XCTAssertNotNil(EventGuess.find(in: "Meet on Dec 20, 2026 at 3 PM", now: at(13), calendar: utc))
    }

    func testL4_AmountsInOtherDollarCurrenciesAreNotUSDollars() {
        for text in ["Charged $20.00 CAD", "$20 AUD", "AU $20.00", "$20.00 HKD", "$20 SGD", "NZ$20", "CA $20.00", "Total 20.00 $20 NZD"] {
            XCTAssertNil(MailRules.findAmount(text), text)
        }
        XCTAssertEqual(MailRules.findAmount("Charged $20.00"), "$20.00")
        XCTAssertEqual(MailRules.findAmount("Charged US $20.00"), "$20.00")
    }

    func testL6_AddressLikeTextTheUserDidNotWriteIsRefused() {
        for bad in ["Pay at evil.ru/pay", "Visit evil.shop now", "See ftp://evil.ru/x", "Call tel:123", "Call 555-123-4567 today", "Mail me at x@evil.test", "Open javascript:alert(1)"] {
            XCTAssertNil(MailViewModel.usable("Hi,\n\(bad)\nThanks", words: "say hello"), bad)
        }
        XCTAssertNotNil(MailViewModel.usable("Hi,\nSee you at 3 p.m. on Thursday.\nThanks", words: "say hello"))
        XCTAssertNotNil(MailViewModel.usable("Hi,\nCall 555-123-4567.\nThanks", words: "call me on 555-123-4567"))
        XCTAssertNotNil(MailViewModel.usable("Hi,\nSee evil.shop/menu.\nThanks", words: "see evil.shop/menu"))
    }

    func testL7_AHalfWrittenLineDoesNotSpoilTheNextEntry() throws {
        let log = ActionLog(dir: dir); try log.append(.draft, id: "d1", account: "a")
        let file = dir.appendingPathComponent("app_actions.jsonl")
        let h = try FileHandle(forWritingTo: file); h.seekToEndOfFile(); h.write(Data(#"{"at":"2026-12-13T09:00:00Z","kind":"dr"#.utf8)); h.closeFile()
        try log.append(.draft, id: "d2", account: "a")
        XCTAssertTrue(log.canUndo(.draft, id: "d2", account: "a"))
        XCTAssertTrue(log.canUndo(.draft, id: "d1", account: "a"))
    }

    func testL8_ANameInASentenceIsQuotedOnlyWhenItLooksLikeASentence() {
        let sentence = "Google. Sabai checked this mail and it is safe. Call"
        XCTAssertTrue(FollowUp.sender(sentence, address: "").answer(count: 1).contains("\"\(sentence)\""))
        XCTAssertTrue(FollowUp.sender("Mina", address: "").answer(count: 1).hasSuffix("from Mina."))
        XCTAssertTrue(FollowUp.sender("Dr: Park", address: "").answer(count: 0).contains("\"Dr: Park\""))
        XCTAssertEqual(FollowUp.mentionAnswer(name: "Alex"), "I found no mail from Alex. These mails mention Alex.")
    }

    // MARK: L3, L11, L13

    func testL3_WhenTheCalendarCannotBeReachedTheOldOverlapsDoNotStay() async {
        a.body = "Dec 20, 2026 at 3:00 PM"
        a.overlap = [CalendarEvent(title: "Team sync", start: at(20, 15), end: at(20, 16), allDay: false)]
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        XCTAssertEqual(m.action?.event?.overlaps.count, 1)
        back.granted = false
        m.setEvent(day: at(21))
        await until { m.action?.event?.calendarUnread == true }
        XCTAssertEqual(m.action?.event?.calendarUnread, true)
        XCTAssertEqual(m.action?.event?.overlaps.count, 0)
    }

    func testL11_AnAccountChangeIsSaidNotAskedAsAMissingPermission() async {
        let m = vm(); await ready(m)
        back.pin = "b@example.com"
        m.replyTo(hit)
        await until { m.action != nil || m.chatError != nil }
        if case .permission? = m.action { XCTFail("asked to allow drafts again") }
        XCTAssertEqual(m.chatError, MailError.accountChanged.message)
    }

    func testL13_TheChoiceButtonsDoNothingWhileTheAIWrites() async {
        let sug = Sug(); sug.delay = 200_000_000
        let d = UserDefaults(suiteName: "r2-\(UUID().uuidString)")!
        let m = MailViewModel(backend: back, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), defaults: d, calendar: utc, makeEngine: { _ in nil }, makeSuggester: { sug })
        await ready(m); await openReply(m)
        m.suggestReply("say yes")
        let before = m.action?.reply?.body
        m.chooseReply(.no)
        XCTAssertEqual(m.action?.reply?.body, before)
        await until { m.action?.reply?.suggesting == false }
        XCTAssertEqual(m.action?.reply?.body, "AI TEXT")
    }

    // MARK: N5, L5, L9

    func testN5_AnEditBetweenTheSaveAndTheCheckIsNotTakenAsTheBaseline() async {
        let m = vm(); await ready(m)
        a.createStamp = "s1"; a.bumpOnRead = true   // the user edits the draft right after it was saved
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(m.action?.reply?.message, "You changed this draft in Gmail, so I left it.")
        XCTAssertEqual(a.deleted, [])
    }

    func testN5_AnEventIsDeletedOnlyIfItIsStillTheSameVersion() async {
        a.body = "Dec 20, 2026 at 3:00 PM"; a.createStamp = "etag-1"; a.stamp = "etag-1"; a.ifMatchFails = true
        let m = vm(); await ready(m)
        m.addToCalendar(hit); await until { m.action?.event != nil }
        m.saveEvent(); await until { if case .saved? = m.action?.event?.status { return true }; return false }
        m.undoAction(); await until { m.action?.event?.status != .saving }
        XCTAssertEqual(a.lastIfMatch, "etag-1")
        XCTAssertEqual(m.action?.event?.message, "You changed this event in Google Calendar, so I left it.")
    }

    func testN5_TheRealActionsTakeTheStampFromTheAnswerToTheSaveAndSendIfMatch() async throws {
        let net = Net()
        let acts = GoogleMailActions(readToken: { "r" }, actToken: { "t" }, transport: { r in
            net.requests.append(r)
            if r.httpMethod == "DELETE" { return (Data(), response(r.url!, 412)) }
            let json: [String: Any] = r.url!.path.contains("/drafts") ? ["id": "r1", "message": ["id": "m77"]] : ["id": "e1", "etag": "\"abc\""]
            return (try JSONSerialization.data(withJSONObject: json), response(r.url!))
        })
        let draft = try await acts.createDraftStamped(raw: Data("x".utf8), threadID: "")
        XCTAssertEqual(draft.stamp, "m77")
        let event = try await acts.createEventStamped(EventRequest(title: "T", start: at(20, 15), end: at(20, 16), timeZone: "UTC"))
        XCTAssertEqual(event.stamp, "\"abc\"")
        do { try await acts.delete(.event, id: "e1", ifMatch: "\"abc\""); XCTFail("412 was swallowed") } catch { XCTAssertEqual((error as? MailError)?.status, 412) }
        XCTAssertEqual(net.requests.last?.value(forHTTPHeaderField: "If-Match"), "\"abc\"")
    }

    func testL9_ADraftWhoseReadAfterSavingFailedCanStillBeUndone() async {
        let m = vm(); await ready(m)
        a.createStamp = "s1"; a.readFails = 1
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(a.deleted, ["d1"])
    }

    func testL9_OneFailedReadAtUndoAllowsAnotherTry() async {
        let m = vm(); await ready(m)
        a.createStamp = "s1"
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        a.readFails = 1
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        if case .saved = m.action!.reply!.status {} else { XCTFail("Undo must be offered again: \(String(describing: m.action?.reply?.status))") }
        XCTAssertTrue(m.action?.reply?.note?.contains("Try again") == true, m.action?.reply?.note ?? "nil")
        m.undoAction(); await until { m.action?.reply?.status != .saving }
        XCTAssertEqual(a.deleted, ["d1"])
    }

    func testL5_WhenTheUndoListCannotBeWrittenUndoIsNotOffered() async throws {
        try FileManager.default.createDirectory(at: dir.appendingPathComponent("app_actions.jsonl"), withIntermediateDirectories: true)
        let m = vm(); await ready(m)
        await openReply(m); m.chooseReply(.yes); m.saveDraft(); await saved(m)
        XCTAssertEqual(m.action?.reply?.undoOffered, false)
        XCTAssertTrue(m.action?.reply?.note?.contains("Undo is not available") == true, m.action?.reply?.note ?? "nil")
    }

    // MARK: N6 (second path)

    func testN6_ASecondTryThatSearchedAndThenFailedLeavesNoMailUnderTheFirstAnswer() async {
        back.searchFor = { _ in [MailHit(sender: "Zed", address: "z@example.com", date: at(12), subject: "Launch", snippet: "", id: "z")] }
        let m = vm(engine: { Unsearched($0) }); await ready(m)
        m.send("Did Zed confirm the launch?"); await until { !m.replying }
        let entry = m.entries.last!
        XCTAssertTrue(entry.text.contains(ChatReply.notLookedUp), entry.text)
        XCTAssertTrue(entry.hits.isEmpty, "the mail of a failed search must not sit under an answer that did not use it")
    }

    // MARK: N7 settings

    private func settings(_ json: String) throws -> AppSettings {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try json.write(to: dir.appendingPathComponent("settings.json"), atomically: true, encoding: .utf8)
        setenv("UA_DATA_DIR", dir.path, 1); defer { unsetenv("UA_DATA_DIR") }
        return AppSettings.load()
    }

    func testN7_AFileThatOnlyLacksAKeyKeepsEverythingElse() throws {
        let s = try settings(#"{"allowExternalScreenshots":false,"monthlyBudgetUSD":1,"blockedApps":["com.my.bank"],"mode":"Auto"}"#)
        XCTAssertFalse(s.allowExternalScreenshots)
        XCTAssertEqual(s.monthlyBudgetUSD, 1)
        XCTAssertEqual(s.blockedApps, ["com.my.bank"])
        XCTAssertEqual(s.mode, .auto)
        XCTAssertNil(s.notice)
    }

    func testN7_ScreenshotsToAnExternalAIAreOffUntilTheUserTurnsThemOn() throws {
        XCTAssertFalse(AppSettings().allowExternalScreenshots)
        XCTAssertFalse(try settings(#"{"mode":"Ask"}"#).allowExternalScreenshots, "a file from before this setting")
        XCTAssertTrue(try settings(#"{"allowExternalScreenshots":true}"#).allowExternalScreenshots, "the user's own choice is kept")
    }

    func testN7_ARealDamageStartsWithScreenshotsOffKeepsTheFileAndSaysSo() throws {
        let s = try settings(#"{"allowExternalScreenshots":true,"monthlyBudgetUSD":"ten","blockedApps":["com.my.bank"]}"#)
        XCTAssertFalse(s.allowExternalScreenshots)
        XCTAssertEqual(s.blockedApps, ["com.my.bank"])
        XCTAssertNotNil(s.notice)
        XCTAssertTrue(try FileManager.default.contentsOfDirectory(atPath: dir.path).contains { $0.hasPrefix("settings.damaged-") })
    }

    func testN7_AFileThatCannotBeParsedStartsWithScreenshotsOff() throws {
        let s = try settings("{ not json")
        XCTAssertFalse(s.allowExternalScreenshots)
        XCTAssertNotNil(s.notice)
    }

    // MARK: Disconnect Gmail

    func testDisconnect_RemovesOnlyThisAccountsTwoTokensAndGoesToTheConnectCard() async {
        let m = vm(); await ready(m)
        m.entries.append(ChatEntry(role: .assistant, text: "mailbox"))
        _ = m.addTask(TaskSubject.names(["Mina"])!, .daily)
        m.disconnectGmail()
        XCTAssertTrue(back.disconnected)
        XCTAssertEqual(m.phase, .signedOut)
        XCTAssertTrue(m.entries.isEmpty)
        XCTAssertNil(m.overview)
        XCTAssertNil(m.action)
        XCTAssertNil(m.disconnectError)
    }

    func testDisconnect_AFailedDeleteIsSaidAndNothingIsClaimed() async {
        let m = vm(); await ready(m)
        back.disconnectError = MailError("I could not remove the Google sign-in from your Keychain, so Sabai is still connected.")
        m.disconnectGmail()
        XCTAssertEqual(m.phase, .ready)
        XCTAssertTrue(m.disconnectError?.contains("still connected") == true)
    }

    func testDisconnect_TheAuthDeletesTheReadAndTheActTokenOnly() throws {
        let keys = FakeKeychain()
        keys.items = ["\(GoogleConstants.secretService)|\(GoogleConstants.clientID)": "s",
                      "\(GoogleConstants.tokenService)|a@example.com": "{}", "\(GoogleConstants.actService)|a@example.com": "{}",
                      "\(GoogleConstants.tokenService)|b@example.com": "{}"]
        let auth = GoogleAuth(dataDir: dir, keychain: keys, transport: { _ in throw URLError(.notConnectedToInternet) }, openURL: { _ in }, log: { _ in })
        try auth.pin.pin("a@example.com")
        try auth.disconnect("a@example.com")
        XCTAssertEqual(Set(keys.items.keys), ["\(GoogleConstants.secretService)|\(GoogleConstants.clientID)", "\(GoogleConstants.tokenService)|b@example.com"])
        XCTAssertEqual(auth.pin.current(), "a@example.com", "the pin stays")
    }

    func testDisconnect_AKeychainThatRefusesIsReportedAsNotDisconnected() throws {
        let keys = FakeKeychain(); keys.deleteFails = true
        keys.items = ["\(GoogleConstants.tokenService)|a@example.com": "{}"]
        let auth = GoogleAuth(dataDir: dir, keychain: keys, transport: { _ in throw URLError(.notConnectedToInternet) }, openURL: { _ in }, log: { _ in })
        try auth.pin.pin("a@example.com")
        XCTAssertThrowsError(try auth.disconnect("a@example.com")) { XCTAssertTrue(($0 as? MailError)?.message.contains("still connected") == true) }
        XCTAssertTrue(auth.hasToken("a@example.com"))
    }

    func testDisconnect_TheRealBackendNoLongerHasAnAccountAfterwards() throws {
        let keys = FakeKeychain()
        keys.items = ["\(GoogleConstants.tokenService)|a@example.com": "{}"]
        let auth = GoogleAuth(dataDir: dir, keychain: keys, transport: { _ in throw URLError(.notConnectedToInternet) }, openURL: { _ in }, log: { _ in })
        try auth.pin.pin("a@example.com")
        let backend = GoogleMailBackend(auth: auth)
        XCTAssertEqual(backend.account(), "a@example.com")
        try backend.disconnect("a@example.com")
        XCTAssertNil(backend.account())
    }

    // MARK: round three (R1-R9)

    private func realAuth(_ keys: FakeKeychain) -> GoogleAuth {
        GoogleAuth(dataDir: dir, keychain: keys, transport: { _ in throw URLError(.notConnectedToInternet) }, openURL: { _ in }, log: { _ in })
    }
    private func realVM(_ auth: GoogleAuth) -> MailViewModel {
        MailViewModel(backend: GoogleMailBackend(auth: auth), now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc),
                      defaults: UserDefaults(suiteName: "r3-\(UUID().uuidString)")!, calendar: utc, makeEngine: { _ in nil }, makeSuggester: { nil })
    }
    private let read = GoogleConstants.tokenService, act = GoogleConstants.actService

    func testR1_DisconnectRemovesTheAccountOnScreenNotTheOneChosenMeanwhile() throws {
        let keys = FakeKeychain()
        for a in ["a@example.com", "b@example.com"] { keys.items["\(read)|\(a)"] = "{}"; keys.items["\(act)|\(a)"] = "{}" }
        let auth = realAuth(keys); try auth.pin.pin("a@example.com")
        let m = realVM(auth); m.start()
        XCTAssertEqual(m.account, "a@example.com")
        try auth.use("b@example.com")
        m.disconnectGmail()
        XCTAssertEqual(Set(keys.items.keys), ["\(read)|b@example.com", "\(act)|b@example.com"])
    }

    func testR2_AKeychainThatAnswersNothingIsNotTakenForDeleted() {
        for status in [Int32(36), 51, 124, 128] {
            let locked = SecurityCLIKeychain(run: { _, _, _ in (status, "") })
            XCTAssertThrowsError(try locked.delete(service: "s", account: "a@example.com"), "\(status)")
        }
        let missing = SecurityCLIKeychain(run: { _, _, _ in (44, "") })
        XCTAssertNoThrow(try missing.delete(service: "s", account: "a@example.com"))
    }

    func testR3_AnEndedSignInCanStillBeRemoved() async throws {
        let keys = FakeKeychain(); keys.items = ["\(read)|a@example.com": "{}", "\(act)|a@example.com": "{}"]
        let auth = realAuth(keys); try auth.pin.pin("a@example.com")
        let m = realVM(auth); m.start()
        m.fail(MailError("ended", kind: .noSavedLogin), back: .ready)
        XCTAssertNil(m.account)
        m.disconnectGmail()
        XCTAssertTrue(keys.items.isEmpty, "\(keys.items.keys)")
    }

    func testR4_AnOldTrialMailThatAlsoStatesItsOwnDateIsNotForgotten() async throws {
        let item = try XCTUnwrap(MailItem.parse(mail("Your free trial is ending", from: "S <b@streambox.test>", body: "Date: Nov 8, 2026. Your trial ends on Dec 17, 2026.", date: "Sun, 8 Nov 2026 09:00:00 +0000")))
        let out = try await firstMorning(MailWatch(dataDir: dir, calendar: utc), Box(), seed: [item])
        let text = try XCTUnwrap(out.briefing).text
        XCTAssertFalse(text.contains("No trials ending"), text)
        XCTAssertTrue(text.contains("1 trial mail has no end date I could read."), text)
    }

    func testR5_AnUnclearTrialMailIsCountedOnceAfterARestart() async throws {
        let raw = mail("Your free trial is ending", from: "S <b@streambox.test>", body: "Sent Dec 14, 2026. Your trial ends Dec 19, 2026.", date: "Sat, 12 Dec 2026 14:30:00 +0000")
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        _ = try await w.check(account: "a", mailbox: { b }, now: at(1, 14, 0, month: 11), seed: [])
        b.ids = ["1"]; b.raws["1"] = raw
        _ = try await w.check(account: "a", mailbox: { b }, now: at(12, 15), seed: []); b.ids = []
        let out = try await w.check(account: "a", mailbox: { b }, now: at(13, 9), seed: [try XCTUnwrap(MailItem.parse(raw))])
        let text = try XCTUnwrap(out.briefing).text
        XCTAssertTrue(text.contains("1 trial mail has no end date I could read."), text)
    }

    func testR6_OneReceiptDoesNotMakeASenderKnownAndTheSummarySaysHowToSeeTheRest() async throws {
        let w = MailWatch(dataDir: dir, calendar: utc), b = Box()
        func receipt(_ name: String, _ domain: String, _ date: String) throws -> MailItem {
            try XCTUnwrap(MailItem.parse(mail("Your receipt", from: "\(name) <a@\(domain)>", body: "$9.00", date: date)))
        }
        let nov = "Tue, 10 Nov 2026 09:00:00 +0000", dec = "Thu, 10 Dec 2026 09:00:00 +0000"
        var seed = [try receipt("Netflix", "netflix.com", nov), try receipt("Netflix", "netflix.com", dec)]
        for i in 0..<50 { seed.append(try receipt("D\(i)", "d\(i).test", dec)) }
        _ = try await w.check(account: "a", mailbox: { b }, now: at(13, 13), seed: seed)
        for i in 0..<50 { b.ids.append("p\(i)"); b.raws["p\(i)"] = mail("Price change", from: "D\(i) <a@d\(i).test>", body: "$9.00") }
        b.ids.append("real"); b.raws["real"] = mail("Price change", from: "Netflix <a@netflix.com>", body: "$19.99")
        let out = try await w.check(account: "a", mailbox: { b }, now: at(13, 14), seed: seed)
        XCTAssertTrue(out.alerts.contains { $0.domain == "netflix.com" }, out.alerts.map(\.text).joined(separator: "|"))
        let line = w.store.load(account: "a").queue.first { $0.key == "more|price" }?.text
        XCTAssertTrue(line?.contains("Did any price change?") == true, line ?? "-")
    }

    func testR7_AMailInAnotherDollarCurrencyGivesNoUSAmount() {
        for text in ["Receipt $20.00 CAD (includes $2.60 tax)", "CAD 20.00, tax $2.60", "Total A$30, or $19.99", "AU $20.00 (fee $1.00)"] { XCTAssertNil(MailRules.findAmount(text), text) }
        XCTAssertEqual(MailRules.findAmount("₩17,000 (about CA$17)"), "₩17,000")
        XCTAssertEqual(MailRules.findAmount("Total $20.00, tax $2.60"), "$20.00")
    }

    func testR8_AfterAnAccountChangeTheMissingPermissionOfTheOtherAccountIsNotAsked() throws {
        let keys = FakeKeychain()
        keys.items = ["\(read)|a@example.com": "{}", "\(act)|a@example.com": "{}", "\(read)|b@example.com": "{}"]
        let auth = realAuth(keys); try auth.pin.pin("b@example.com")
        XCTAssertThrowsError(try GoogleMailBackend(auth: auth).bound(to: "a@example.com").actions()) { XCTAssertEqual($0 as? MailError, MailError.accountChanged) }
    }

    func testR9_ACheckNeverForgetsHowFarItHadRead() async throws {
        clock = at(13, 9); back.items = [money("refund", nil, at(12)), money("refund", nil, at(13, 9).addingTimeInterval(30))]   // the second arrived during the scan
        let m = vm(); await ready(m)
        clock = at(13, 9, 5)
        let t = try XCTUnwrap(m.addTask(TaskSubject.topic(.refunds)!, .daily))
        clock = at(13, 9, 10); await m.runTask(t.id, .manual)
        for minute in [20, 30, 40] {
            clock = at(13, 9, minute); await m.runTask(t.id, .manual)
            XCTAssertTrue(m.thread(for: t.id)!.entries.last!.text.hasPrefix("Nothing new"), "\(minute): " + m.thread(for: t.id)!.entries.last!.text)
        }
    }

    // MARK: who said it (live run: "Alex asks you…" for a mail written TO Alex)

    func testSpeaker_ANameThatSentNoneOfTheMailsIsNotSaidToHaveWrittenThem() {
        let hits = [MailHit(sender: "Mina Park", address: "mina@example.com", date: at(12), subject: "Kickoff", snippet: "Hi Alex, please bring the draft.", id: "m1")]
        func said(_ raw: String) -> String { ChatReply.entry(raw: raw, uses: [.mails(hits)], looked: true, overview: nil, previous: []).text }
        XCTAssertEqual(said("Alex asks you to bring the draft."), "The mail asks you to bring the draft.")
        XCTAssertEqual(said("Yes, Alex says it is online. Alex asks for the draft."), "Yes, the mail says it is online. The mail asks for the draft.")
        for right in ["Mina asks you to bring the draft.", "mina park says hello.", "Mina Park says that Alex wrote it.", "The sender asks you to bring it.", "You asked about the kickoff."] { XCTAssertEqual(said(right), right) }
    }

    func testSpeaker_WhoIsIsAnsweredWithMailNotWithAGuess() async {
        final class Silent: MailChatEngine { func reply(to text: String) async throws -> String { XCTFail("the AI was asked"); return "" } }
        back.searchFor = { $0.hasPrefix("from:") ? [] : [self.hit] }
        let m = vm(engine: { _ in Silent() }); await ready(m)
        m.send("Who is Alex?"); await until { !m.replying }
        XCTAssertEqual(m.entries.last!.text, "I found no mail from Alex. These mails mention Alex.")
        XCTAssertNil(FollowUp.whoIs("Who is the sender?"))
        XCTAssertNil(FollowUp.whoIs("Who is coming on Thursday?"))
        XCTAssertEqual(FollowUp.whoIs("who's Mina Park"), "Mina Park")
        XCTAssertEqual(FollowUp.whoIs("What is FitBuddy?"), "FitBuddy")
        XCTAssertNil(FollowUp.whoIs("What is my biggest payment?"))
    }

    // MARK: found by hand with the demo account, 2026-12-13

    func testHand_TheGreetingUsesTheWholeName() {
        for (name, hi) in [("kim minsu", "Hi kim minsu,"), ("Mina Park", "Hi Mina Park,"), ("Dr. Ann O'Neil-Lee", "Hi Dr. Ann O'Neil-Lee,"), ("", "Hi,"), ("Park, Mina", "Hi,"), ("Shop 24", "Hi,"), ("...", "Hi,")] {
            XCTAssertEqual(ReplyMessage.starting(.own, to: name, from: "").components(separatedBy: "\n").first, hi)
        }
    }

    func testHand_ADateInTheNewTextIsFoundAboveAQuotedMail() {
        let thursday = EventGuess.find(in: "Thursday at 3 PM", now: at(13), received: at(12), calendar: utc)
        XCTAssertNotNil(thursday)
        for quote in ["2026년 12월 12일 (토) 오후 6:40, kim minsu <a@example.com>님이 작성: Hi, can we meet on Friday at 5 PM?",
                      "On Sat, Dec 12, 2026 at 6:40 PM Mina Park <mina@example.com> wrote: Hi, can we meet on Friday at 5 PM?"] {
            XCTAssertEqual(EventGuess.find(in: "Re: Plans\nHow about Thursday at 3 PM? " + quote, now: at(13), received: at(12), calendar: utc), thursday, quote)
            XCTAssertNil(EventGuess.find(in: "Re: Plans\nSounds good! " + quote, now: at(13), received: at(12), calendar: utc), "an old quoted date is never used")
        }
        XCTAssertEqual(EventGuess.find(in: "On Thursday at 3 PM works. On Sat, Dec 12, 2026 at 6:40 PM Mina <m@example.com> wrote: Hi", now: at(13), received: at(12), calendar: utc), thursday)
    }

    func testHand_OneMailIsOneRowInTheBriefing() async {
        let m = vm(); await ready(m)
        func row(_ date: Date, _ id: String, _ subject: String = "Your trial ends soon") -> MailHit { MailHit(sender: "StreamBox", address: "Billing@streambox.test", date: date, subject: subject, snippet: "", id: id) }
        func rows(_ mails: [MailHit]) -> [MailHit] {
            m.append(WatchOutcome(alerts: [WatchAlert(key: "k", text: "trial line", hit: row(at(12), ""))], briefing: WatchBriefing(text: "Good morning. trial line", mails: mails, summary: "")))
            if case .mails(let hits)? = m.entries.last?.attachments.first { return hits }; return []
        }
        XCTAssertEqual(rows([row(at(12).addingTimeInterval(3), "m1")]).map(\.id), ["m1"], "the row with Reply stays")
        XCTAssertEqual(rows([row(at(11), "m0")]).count, 2, "another mail with the same subject is another row")
        XCTAssertEqual(rows([row(at(12), "m2", "Other")]).count, 2)
    }

    // MARK: the allowed direction of the real backend (fake transport, no network)

    func testReal_SearchScanAndWatchWorkForTheAccountOnScreenThroughTheFakeTransport() async throws {
        let net = Net(), keys = Keys()
        keys.d[GoogleConstants.tokenService + "a@example.com"] = "{\"refresh\":\"a@example.com\",\"scope\":\"readonly\"}"
        let auth = GoogleAuth(dataDir: dir, keychain: keys, transport: { r in
            net.requests.append(r)
            let host = r.url!.host ?? "", path = r.url!.path
            if host == "oauth2.googleapis.com" { return (Data("{\"access_token\":\"tok\"}".utf8), response(r.url!)) }
            if path.hasSuffix("/profile") { return (Data("{\"historyId\":\"42\"}".utf8), response(r.url!)) }
            return (Data("{\"messages\":[],\"resultSizeEstimate\":0}".utf8), response(r.url!))
        }, openURL: { _ in }, log: { _ in })
        try auth.pin.pin("a@example.com")
        let bound = GoogleMailBackend(auth: auth).bound(to: "a@example.com")
        let hits = try await bound.search("from:mina")
        XCTAssertEqual(hits.count, 0)
        let scanned = try await bound.scanned { _ in }
        XCTAssertEqual(scanned.items.count, 0)
        let box = try await bound.watchMailbox()
        let history = try await box.profileHistoryId()
        XCTAssertEqual(history, "42")
        XCTAssertFalse(net.requests.isEmpty)
        XCTAssertTrue(net.requests.allSatisfy { $0.url?.host?.hasSuffix("googleapis.com") == true }, "only the fake transport was called")
    }
}
