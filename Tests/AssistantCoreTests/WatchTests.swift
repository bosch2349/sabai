import XCTest
@testable import AssistantCore

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func at(_ d: Int, _ hour: Int = 12, month: Int = 12) -> Date {
    utc.date(from: DateComponents(year: 2026, month: month, day: d, hour: hour))!
}

private final class FakeMailbox: WatchMailbox {
    var profile = "100"
    var pages: [String: WatchHistoryPage] = [:]   // by page token ("" = first)
    var historyError: Error?
    var raws: [String: Data] = [:]
    var rawErrors: [String: Error] = [:]
    var important: [MailHit] = []
    var importantError: Error?
    var historyCalls = 0, profileCalls = 0, rawCalls: [String] = []

    func profileHistoryId() async throws -> String { profileCalls += 1; return profile }
    func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage {
        historyCalls += 1
        if let historyError { throw historyError }
        return pages[pageToken ?? ""] ?? WatchHistoryPage(ids: [], next: nil, historyId: since)
    }
    func rawMessage(_ id: String) async throws -> Data? {
        rawCalls.append(id)
        if let error = rawErrors[id] { throw error }
        return raws[id]
    }
    func importantMails() async throws -> [MailHit] {
        if let importantError { throw importantError }
        return important
    }
    func arrive(_ id: String, _ raw: Data, historyId: String = "101") {
        raws[id] = raw
        let old = pages[""]?.ids ?? []
        pages[""] = WatchHistoryPage(ids: old + [id], next: nil, historyId: historyId)
    }
}

private func trialMail(_ name: String = "StreamBox", host: String = "streambox.test", ends: String = "Dec 20, 2026", day: String = "Fri, 18 Dec 2026 09:00:00 +0000") -> Data {
    rawMail(subject: "Your \(name) free trial is ending", from: "\(name) <billing@\(host)>", date: day,
            body: "Your trial ends on \(ends). After that $9.99 per month.")
}

private func payment(_ name: String, amount: String = "$5.00", host: String? = nil) -> Data {
    rawMail(subject: "Your receipt from \(name) \(amount)", from: "\(name) <billing@\(host ?? name.lowercased() + ".test")>", date: "Fri, 18 Dec 2026 09:00:00 +0000")
}

final class WatchCheckTests: XCTestCase {
    var dir: URL!
    fileprivate var box: FakeMailbox!
    var watch: MailWatch!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("watch-\(UUID().uuidString)")
        box = FakeMailbox()
        watch = MailWatch(dataDir: dir, calendar: utc)
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    @discardableResult
    private func check(_ now: Date, as account: String = "me@example.com") async throws -> WatchOutcome {
        try await watch.check(account: account, mailbox: { self.box }, now: now, seed: [])   // the money scan found no trial
    }

    private func state(_ account: String = "me@example.com") -> WatchState { watch.store.load(account: account) }

    private func start() async throws { try await check(at(18, 12)) }   // the first run only sets the starting point

    func testFirstRunOnlySetsTheStartingPoint() async throws {
        box.arrive("m1", payment("Shop"))
        let out = try await check(at(18))
        XCTAssertEqual(out, WatchOutcome())
        XCTAssertEqual(state().history, "100")
        XCTAssertEqual(box.historyCalls, 0)
        XCTAssertTrue(box.rawCalls.isEmpty)
    }

    func testTrialWithADateRemindsThreeDaysThenOneDayAndNeverTwice() async throws {
        try await start()
        box.arrive("m1", trialMail())
        let first = try await check(at(18))   // 2 days left: the D-3 reminder
        box.pages = [:]
        XCTAssertEqual(first.alerts.map(\.text), ["StreamBox (streambox.test) free trial ends in 2 days (Dec 20) — the mail mentions $9.99"])
        XCTAssertEqual(first.alerts.first?.hit?.address, "billing@streambox.test")
        let again = try await check(at(18, 13))
        XCTAssertTrue(again.alerts.isEmpty)
        let next = try await check(at(19))
        XCTAssertEqual(next.alerts.map(\.text), ["StreamBox (streambox.test) free trial ends in 1 day (Dec 20) — the mail mentions $9.99"])
        let last = try await check(at(20))
        XCTAssertEqual(last.alerts.map(\.text), [])   // D-1 was said; today is not another stage
        let gone = try await check(at(21))
        XCTAssertEqual(gone.alerts, [])
        XCTAssertTrue(state().upcoming.isEmpty)
    }

    func testTrialEndingToday() async throws {
        try await start()
        box.arrive("m1", trialMail(ends: "2026-12-18"))
        let out = try await check(at(18))
        XCTAssertEqual(out.alerts.map(\.text), ["StreamBox (streambox.test) free trial ends today (Dec 18) — the mail mentions $9.99"])
    }

    func testTrialWithoutADateIsAnnouncedOnce() async throws {
        try await start()
        box.arrive("m1", rawMail(subject: "Your StreamBox free trial is ending", from: "StreamBox <b@streambox.test>", date: "Fri, 18 Dec 2026 09:00:00 +0000", body: "Soon."))
        let out = try await check(at(18))
        XCTAssertEqual(out.alerts.map(\.text), ["StreamBox (streambox.test) free trial ending notice arrived"])
    }

    func testPriceChangeAndNewPayment() async throws {
        try await start()
        box.arrive("a", rawMail(subject: "CloudNote price change $11.99", from: "CloudNote <b@cloudnote.test>", date: "Fri, 18 Dec 2026 09:00:00 +0000"))
        box.arrive("b", payment("FitBuddy", amount: "$14.99"))
        let out = try await check(at(18))
        XCTAssertEqual(out.alerts.map(\.text), ["CloudNote (cloudnote.test) price change notice — $11.99", "New payment: FitBuddy (fitbuddy.test) — $14.99"])
        XCTAssertEqual(out.alerts.map(\.domain), ["cloudnote.test", "fitbuddy.test"])
    }

    func testOtherMailAndRepeatsAreIgnored() async throws {
        try await start()
        box.arrive("a", rawMail(subject: "Lunch?", from: "Mina <mina@friends.test>", date: "Fri, 18 Dec 2026 09:00:00 +0000"))
        box.arrive("b", payment("Shop"))
        box.arrive("c", payment("Shop"))   // the same payment twice in one run
        let out = try await check(at(18))
        XCTAssertEqual(out.alerts.count, 1)
        box.arrive("d", payment("Shop"))
        let later = try await check(at(18, 13))
        XCTAssertTrue(later.alerts.isEmpty)   // already told
    }

    func testQuietHoursQueueAndMorningRelease() async throws {
        try await start()
        box.arrive("a", payment("Shop"))
        let night = try await check(at(18, 23))
        XCTAssertTrue(night.alerts.isEmpty)
        XCTAssertEqual(state().queue.count, 1)
        let early = try await check(at(19, 7))
        XCTAssertTrue(early.alerts.isEmpty)
        let morning = try await check(at(19, 8))
        XCTAssertEqual(morning.alerts.map(\.text), ["New payment: Shop (shop.test) — $5.00"])
        XCTAssertNil(morning.alerts.first?.hit)   // queued alerts carry no mail data
        XCTAssertTrue(state().queue.isEmpty)
    }

    func testDailyCapOfFiveBatchesOfFive() async throws {
        try await start()
        for i in 0..<30 { box.arrive("m\(i)", payment("Shop\(i)")) }
        var released: [Int] = []
        for _ in 0..<6 { released.append(try await check(at(18, 14)).alerts.count) }
        XCTAssertEqual(released, [5, 5, 5, 5, 5, 0])
        let nextDay = try await check(at(19, 14))
        XCTAssertEqual(nextDay.alerts.count, 5)
    }

    func testHistoryGapRestartsFromNow() async throws {
        try await start()
        box.historyError = MailError("Gmail request failed: HTTP 404", status: 404)
        box.profile = "900"
        let out = try await check(at(18, 13))
        XCTAssertTrue(out.alerts.isEmpty)
        XCTAssertEqual(state().history, "900")
    }

    func testPagesAreFollowedAndHistoryAdvances() async throws {
        try await start()
        box.raws = ["a": payment("One"), "b": payment("Two")]
        box.pages = ["": WatchHistoryPage(ids: ["a"], next: "p2", historyId: "110"), "p2": WatchHistoryPage(ids: ["b", "a"], next: nil, historyId: "120")]
        let out = try await check(at(18, 13))
        XCTAssertEqual(out.alerts.count, 2)
        XCTAssertEqual(state().history, "120")
    }

    func testOtherHistoryErrorsAreNotAGapAndKeepTheState() async throws {
        try await start()
        box.historyError = MailError("Gmail request failed: HTTP 500", status: 500)
        do { try await check(at(18, 13)); XCTFail("should throw") } catch {}
        XCTAssertEqual(state().history, "100")
    }

    func testBacklogOver200WaitsForTheNextRun() async throws {
        try await start()
        let ids = (0..<250).map { "m\($0)" }
        for id in ids { box.raws[id] = payment("S\(id)") }
        box.pages[""] = WatchHistoryPage(ids: ids, next: nil, historyId: "300")
        try await check(at(18, 13))
        box.pages = [:]
        XCTAssertEqual(box.rawCalls.count, 200)
        XCTAssertEqual(state().backlog.count, 50)
        try await check(at(18, 14))
        XCTAssertEqual(box.rawCalls.count, 250)
        XCTAssertTrue(state().backlog.isEmpty)
    }

    func testOneHostileMailIsSkippedAndNeverRetried() async throws {
        try await start()
        box.arrive("bad", Data(), historyId: "101")
        box.arrive("rude", payment("Rude"))
        box.rawErrors["rude"] = MailError("Gmail request failed: HTTP 403", status: 403)
        box.arrive("big", payment("Big")); box.raws["big"] = nil   // gone or too large
        box.arrive("ok", payment("Fine"))
        let out = try await check(at(18, 13))
        XCTAssertEqual(out.alerts.map(\.text), ["New payment: Fine (fine.test) — $5.00"])
        XCTAssertEqual(state().history, "101")
        box.pages = [:]
        let before = box.rawCalls.count
        try await check(at(18, 14))
        XCTAssertEqual(box.rawCalls.count, before)
    }

    func testANetworkErrorKeepsTheMailForTheNextRun() async throws {
        try await start()
        box.arrive("a", payment("Shop"))
        box.rawErrors["a"] = URLError(.notConnectedToInternet)
        do { try await check(at(18, 13)); XCTFail("should throw") } catch {}
        XCTAssertEqual(state().history, "100")
        box.rawErrors = [:]
        let out = try await check(at(18, 14))
        XCTAssertEqual(out.alerts.count, 1)
    }

    func testHostileTextIsCleanedAndShortened() async throws {
        try await start()
        let name = "Evil\u{202E}\u{0007}\u{2028}Name" + String(repeating: "x", count: 100)
        box.arrive("a", payment(name, host: "evil.test"))
        let text = try await check(at(18, 13)).alerts[0].text
        XCTAssertFalse(text.unicodeScalars.contains { $0.value < 0x20 || $0.value == 0x202E || $0.value == 0x2028 })
        XCTAssertTrue(text.contains("(evil.test)"), text)
        XCTAssertLessThan(text.count, 140)
    }

    func testMutedSenderIsSilentAndMutingDropsWhatIsQueued() async throws {
        try await start()
        box.arrive("a", payment("Shop"))
        try await check(at(18, 23))   // queued
        XCTAssertEqual(try watch.mute("info@mail.shop.test", account: "me@example.com"), "shop.test")
        XCTAssertTrue(state().queue.isEmpty)
        box.arrive("b", payment("Shop", amount: "$6.00"))
        let out = try await check(at(19, 12))
        XCTAssertTrue(out.alerts.isEmpty)
        try watch.unmute("shop.test", account: "me@example.com")
        XCTAssertEqual(watch.muted(account: "me@example.com"), [])
    }

    func testSharedMailDomainsCannotBeMuted() {
        for text in ["gmail.com", "me@naver.com", "https://github.io/x", "co.kr", "not a domain", "", "a..b"] {
            XCTAssertNil(WatchDomain.normalized(text), text)
            XCTAssertThrowsError(try watch.mute(text, account: "me@example.com"))
        }
        XCTAssertEqual(WatchDomain.normalized("https://www.Netflix.com/x"), "netflix.com")
        XCTAssertEqual(WatchDomain.normalized("billing@mail.coupang.co.kr"), "coupang.co.kr")
    }

    func testAMuteDuringACheckSurvivesTheCheck() async throws {
        try await start()
        box.arrive("a", payment("Shop"))
        let slow = SlowMailbox(box) { _ = try? self.watch.mute("shop.test", account: "me@example.com") }
        let out = try await watch.check(account: "me@example.com", mailbox: { slow }, now: at(18, 13))
        XCTAssertTrue(out.alerts.isEmpty)
        XCTAssertEqual(watch.muted(account: "me@example.com"), ["shop.test"])
    }

    func testAnotherAccountStartsFresh() async throws {
        try await start()
        box.profile = "500"
        box.arrive("a", payment("Shop"))
        let out = try await check(at(18, 13), as: "other@example.com")
        XCTAssertTrue(out.alerts.isEmpty)
        XCTAssertEqual(state("other@example.com").history, "500")
        XCTAssertEqual(state("other@example.com").account, "other@example.com")
    }

    func testStateFileIsPrivateAloneAndHoldsNoMailText() async throws {
        try await start()
        box.arrive("a", rawMail(subject: "Receipt from Shop $5.00", from: "Shop <b@shop.test>", date: "Fri, 18 Dec 2026 09:00:00 +0000", body: "SECRETBODYWORDS"))
        try await check(at(18, 23))
        let file = dir.appendingPathComponent("app_watch.json")
        let mode = (try FileManager.default.attributesOfItem(atPath: file.path)[.posixPermissions] as? Int) ?? 0
        XCTAssertEqual(mode & 0o777, 0o600)
        let text = try String(contentsOf: file, encoding: .utf8)
        XCTAssertFalse(text.contains("SECRETBODYWORDS"))
        XCTAssertFalse(text.contains("Receipt from Shop"))   // no subjects either
        let names = try FileManager.default.contentsOfDirectory(atPath: dir.path)
        XCTAssertFalse(names.contains("watch_state.json") || names.contains("watch_muted.json") || names.contains("watch.lock"), "\(names)")
        XCTAssertFalse(names.contains { $0.hasSuffix(".tmp") })
    }

    func testSignInEndedIsReportedAndTheNextSignInResumesFromNow() async throws {
        try await start()
        let out = try await watch.check(account: "me@example.com", mailbox: { throw MailError("x", kind: .noSavedLogin) }, now: at(18, 13))
        XCTAssertTrue(out.signInEnded)
        XCTAssertTrue(state().stopped)
        box.arrive("old", payment("WhileAway"))
        box.profile = "777"
        let back = try await check(at(18, 14))
        XCTAssertTrue(back.alerts.isEmpty)   // what came while signed out is not announced
        XCTAssertEqual(state().history, "777")
        XCTAssertFalse(state().stopped)
    }

    func testOtherFailuresDoNotMeanSignedOut() async throws {
        try await start()
        do { _ = try await watch.check(account: "me@example.com", mailbox: { throw MailError("busy") }, now: at(18, 13)); XCTFail() } catch {}
        XCTAssertFalse(state().stopped)
    }

    func testSignInEndedFromAnyCallIsReported() async throws {
        try await start()
        box.historyError = MailError("x", kind: .noSavedLogin)
        let out = try await check(at(18, 13))
        XCTAssertTrue(out.signInEnded)
    }

    // MARK: briefing

    func testBriefingOnceInTheMorningWithTrialsAndImportantMail() async throws {
        try await start()
        box.arrive("t", trialMail(ends: "Dec 21, 2026"))
        box.important = (0..<5).map { MailHit(sender: "P\($0)", address: "p\($0)@people\($0).test", date: at(18), subject: "Subject \($0)", snippet: "") }
        let early = try await check(at(18, 7))
        XCTAssertNil(early.briefing)
        let out = try await check(at(18, 9))
        let brief = try XCTUnwrap(out.briefing)
        XCTAssertTrue(brief.text.hasPrefix("Good morning."), brief.text)
        XCTAssertTrue(brief.text.contains("StreamBox (streambox.test) free trial ends in 3 days (Dec 21) — the mail mentions $9.99"), brief.text)
        XCTAssertEqual(brief.mails.map(\.sender), ["P0", "P1", "P2"])
        XCTAssertEqual(brief.summary, "Good morning. 1 trial ending soon, 3 important mails.")
        let again = try await check(at(18, 10))
        XCTAssertNil(again.briefing)
        let afternoon = try await check(at(19, 13))
        XCTAssertNil(afternoon.briefing)
    }

    func testBriefingSkipsMutedAndSaysWhenNothingIsDue() async throws {
        try await start()
        box.important = [MailHit(sender: "Shop", address: "a@shop.test", date: at(18), subject: "Sale", snippet: ""),
                         MailHit(sender: "Mina", address: "m@friends.test", date: at(18), subject: "Hi", snippet: "")]
        _ = try watch.mute("shop.test", account: "me@example.com")
        let out = try await check(at(18, 9))
        let brief = try XCTUnwrap(out.briefing)
        XCTAssertEqual(brief.mails.map(\.sender), ["Mina"])
        XCTAssertTrue(brief.text.contains("No trials ending within 7 days."), brief.text)
    }

    func testBriefingPartFailingIsSaidAndTheOtherPartStays() async throws {
        try await start()
        box.arrive("t", trialMail(ends: "Dec 21, 2026"))
        box.importantError = MailError("down")
        let out = try await check(at(18, 9))
        let brief = try XCTUnwrap(out.briefing)
        XCTAssertTrue(brief.text.contains("I could not check your important mail."), brief.text)
        XCTAssertTrue(brief.text.contains("StreamBox"), brief.text)
        XCTAssertTrue(brief.mails.isEmpty)
        XCTAssertEqual(brief.summary, "Good morning. 1 trial ending soon, could not check important mail.")
        let retry = try await check(at(18, 10))
        XCTAssertNil(retry.briefing)   // a failing part is not retried every run
    }

    func testBriefingHasNoCalendarWords() async throws {
        try await start()
        let out = try await check(at(18, 9))
        let text = try XCTUnwrap(out.briefing).text.lowercased()
        XCTAssertFalse(text.contains("calendar") || text.contains("event"))
    }

    // MARK: dates

    func testEndDateFormats() {
        let today = at(18)
        func end(_ s: String) -> DateComponents? { WatchEvents.endDate(in: s, today: today, calendar: utc).map { utc.dateComponents([.year, .month, .day], from: $0) } }
        XCTAssertEqual(end("ends 2026-12-20"), DateComponents(year: 2026, month: 12, day: 20))
        XCTAssertEqual(end("ends 2026.12.20."), DateComponents(year: 2026, month: 12, day: 20))
        XCTAssertEqual(end("체험은 2026년 12월 20일에 종료"), DateComponents(year: 2026, month: 12, day: 20))
        XCTAssertEqual(end("12월 25일까지"), DateComponents(year: 2026, month: 12, day: 25))
        XCTAssertEqual(end("until Dec 25"), DateComponents(year: 2026, month: 12, day: 25))
        XCTAssertEqual(end("until January 5, 2027"), DateComponents(year: 2027, month: 1, day: 5))
        XCTAssertEqual(end("1월 5일"), DateComponents(year: 2027, month: 1, day: 5))   // already past this year: next year
        XCTAssertNil(end("on 2026-12-17"), "before today")
        XCTAssertNil(end("on 2027-06-01"), "more than 120 days away")
        XCTAssertNil(end("later this month"))
    }

    func testEndDateRefusesImpossibleAndHugeDates() {
        let today = at(18)
        for text in ["2026-02-30", "Feb 30, 2026", "2026-13-01", "2026-12-32", "99999999999999999999 Dec 99999999999999999999",
                     String(repeating: "20261220 ", count: 20_000), String(repeating: "Dec ", count: 20_000), "2026년 월 일"] {
            XCTAssertNil(WatchEvents.endDate(in: text, today: today, calendar: utc), String(text.prefix(30)))
        }
    }

    func testAHugeHostileMailDoesNotStopTheRun() async throws {
        try await start()
        let body = String(repeating: "Dec 99 2026-99-99 ", count: 5000) + "ends Dec 20, 2026"
        box.arrive("a", rawMail(subject: "Your free trial is ending", from: "X <b@x.test>", date: "Fri, 18 Dec 2026 09:00:00 +0000", body: body))
        _ = try await check(at(18, 13))
        XCTAssertEqual(state().history, "101")
    }

    // MARK: small pieces

    func testNotificationTextForOneAndMany() {
        let one = [WatchAlert(key: "1", text: "A")]
        XCTAssertEqual(WatchAlert.notificationText(one), "A")
        let many = (0..<5).map { WatchAlert(key: "\($0)", text: String(repeating: "t", count: 200)) }
        let text = WatchAlert.notificationText(many)
        XCTAssertTrue(text.hasPrefix("5 alerts: "))
        XCTAssertLessThanOrEqual(text.count, 400)
    }

    func testPythonWatchGuard() {
        XCTAssertTrue(PythonWatch.isActive(env: [:], plistExists: { true }))
        XCTAssertTrue(PythonWatch.isActive(env: ["UA_DATA_DIR": ""], plistExists: { true }))
        XCTAssertFalse(PythonWatch.isActive(env: ["UA_DATA_DIR": "/tmp/x"], plistExists: { true }))
        XCTAssertFalse(PythonWatch.isActive(env: [:], plistExists: { false }))
    }
}

/// Runs `during` while a check waits for the network.
private final class SlowMailbox: WatchMailbox {
    let inner: FakeMailbox, during: () -> Void
    init(_ inner: FakeMailbox, during: @escaping () -> Void) { self.inner = inner; self.during = during }
    func profileHistoryId() async throws -> String { try await inner.profileHistoryId() }
    func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage { try await inner.historyPage(since: since, pageToken: pageToken) }
    func rawMessage(_ id: String) async throws -> Data? { during(); return try await inner.rawMessage(id) }
    func importantMails() async throws -> [MailHit] { try await inner.importantMails() }
}


// MARK: Gmail calls

final class GmailWatchTests: XCTestCase {
    private func client(_ log: RequestLog, status: Int = 200, json: Any) -> GmailClient {
        GmailClient(token: "t", transport: { request in
            log.add(request.url!)
            return (try JSONSerialization.data(withJSONObject: json), response(request.url!, status))
        }, sleep: { _ in })
    }

    func testProfileHistoryId() async throws {
        let id = try await client(RequestLog(), json: ["historyId": "12345", "emailAddress": "a@b.c"]).profileHistoryId()
        XCTAssertEqual(id, "12345")
    }

    func testHistoryPageAsksForNewInboxMailOnly() async throws {
        let log = RequestLog()
        let json: [String: Any] = ["history": [["messagesAdded": [["message": ["id": "a1"]], ["message": ["id": "../x"]]]], ["messagesAdded": [["message": ["id": "b_2"]]]], ["labelsAdded": []]],
                                   "nextPageToken": "next", "historyId": 777]
        let page = try await client(log, json: json).historyPage(since: "100", pageToken: "tok")
        XCTAssertEqual(page, WatchHistoryPage(ids: ["a1", "b_2"], next: "next", historyId: "777"))
        let query = MailHTTP.parseQuery(log.urls[0].query ?? "")
        XCTAssertEqual(query["startHistoryId"], "100")
        XCTAssertEqual(query["historyTypes"], "messageAdded")
        XCTAssertEqual(query["labelId"], "INBOX")
        XCTAssertEqual(query["pageToken"], "tok")
        XCTAssertTrue(log.urls[0].path.hasSuffix("/history"))
    }

    func testAGapIsA404WithItsStatus() async {
        do { _ = try await client(RequestLog(), status: 404, json: [:]).historyPage(since: "1", pageToken: nil); XCTFail() }
        catch let error as MailError { XCTAssertEqual(error.status, 404); XCTAssertEqual(error.kind, .other) } catch { XCTFail("\(error)") }
    }

    func testAMailGoneIsNilAndOtherErrorsThrow() async throws {
        let gone = try await client(RequestLog(), status: 404, json: [:]).rawMessage("abc")
        XCTAssertNil(gone)
        do { _ = try await client(RequestLog(), status: 403, json: [:]).rawMessage("abc"); XCTFail() } catch let error as MailError { XCTAssertEqual(error.status, 403) }
        do { _ = try await client(RequestLog(), json: [:]).rawMessage("../x"); XCTFail() } catch {}
    }

    func testImportantMailsUseTheBriefingQuery() async throws {
        let log = RequestLog()
        _ = try await client(log, json: ["messages": []]).importantMails()
        let query = MailHTTP.parseQuery(log.urls[0].query ?? "")
        XCTAssertEqual(query["q"], "is:important in:inbox newer_than:1d")
        XCTAssertEqual(query["maxResults"], "9")
    }
}

// MARK: the Mail screen

private final class FakeNotifier: AlertNotifier {
    var available = true, grant = true
    var requests = 0
    var posts: [String] = []
    func requestPermission() async -> Bool { requests += 1; return grant }
    func post(_ text: String) async { posts.append(text) }
}

private final class WatchBackend: MailBackend {
    let isDemo = false
    let box = FakeMailbox()
    var openError: Error?
    var opened = 0
    func account() -> String? { "me@example.com" }
    func connect() async throws -> String { "me@example.com" }
    func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] { [] }
    func search(_ query: String) async throws -> [MailHit] { [] }
    func watchMailbox() async throws -> WatchMailbox { opened += 1; if let openError { throw openError }; return box }
}

@MainActor
final class WatchScreenTests: XCTestCase {
    var dir: URL!
    var clock = at(18, 12)
    fileprivate var notifier = FakeNotifier()
    var defaults: UserDefaults!
    fileprivate let backend = WatchBackend()

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("watchvm-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "watchvm-\(UUID().uuidString)")
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func model(watchOff: Bool = false, notifier: AlertNotifier? = nil, backend: MailBackend? = nil) -> MailViewModel {
        MailViewModel(backend: backend ?? self.backend, now: { self.clock }, watch: MailWatch(dataDir: dir, calendar: utc), notifier: notifier ?? self.notifier,
                      defaults: defaults, watchOff: watchOff, makeEngine: { _ in nil })
    }

    private func wait(_ done: @escaping () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    /// Signed in, scanned, and the first check (which only sets the starting point) done.
    private func started(_ vm: MailViewModel) async {
        vm.start()
        await wait { self.backend.box.profileCalls == 1 && vm.phase == .ready }
        try? await Task.sleep(nanoseconds: 50_000_000)
    }

    private func newPayment(_ vm: MailViewModel, _ name: String = "Shop", amount: String = "$5.00") async {
        let before = vm.entries.count
        backend.box.pages = [:]
        backend.box.arrive("m\(before)\(name)", payment(name, amount: amount))
        clock = clock.addingTimeInterval(1800)
        vm.checkForNew()
        await wait { vm.entries.count > before }
    }

    func testAlertAppearsInTheChatWithItsMailAndAStopAction() async {
        let vm = model()
        await started(vm)
        await newPayment(vm)
        let entry = vm.entries.last
        XCTAssertEqual(entry?.role, .assistant)
        XCTAssertEqual(entry?.text, "New payment: Shop (shop.test) — $5.00")
        XCTAssertEqual(entry?.muteDomain, "shop.test")
        XCTAssertEqual(entry?.hits.map(\.address), ["billing@shop.test"])
    }

    func testAlertsAreOffByDefaultAndNothingAsksForPermissionOrPosts() async {
        let vm = model()
        await started(vm)
        XCTAssertFalse(vm.alertsOn)
        XCTAssertTrue(vm.showAlertsPrompt)
        await newPayment(vm)
        XCTAssertEqual(notifier.requests, 0)
        XCTAssertTrue(notifier.posts.isEmpty)
        XCTAssertEqual(vm.entries.count, 1)   // checks still run and show in the app
    }

    func testTheClickAsksOnceThenAlertsAreSent() async {
        let vm = model()
        await started(vm)
        await vm.setAlerts(true)
        XCTAssertEqual(notifier.requests, 1)
        XCTAssertTrue(vm.alertsOn)
        XCTAssertFalse(vm.showAlertsPrompt)
        XCTAssertTrue(defaults.bool(forKey: "alertsOn"))
        await newPayment(vm)
        await wait { !self.notifier.posts.isEmpty }
        XCTAssertEqual(notifier.posts, ["New payment: Shop (shop.test) — $5.00"])
        await vm.setAlerts(false)
        await newPayment(vm, "Other")
        XCTAssertEqual(notifier.posts.count, 1)
    }

    func testARefusalIsSaidPlainlyWithWhereToChangeIt() async {
        notifier.grant = false
        let vm = model()
        await started(vm)
        await vm.setAlerts(true)
        XCTAssertFalse(vm.alertsOn)
        XCTAssertTrue(vm.alertsNotice?.contains("System Settings") == true, vm.alertsNotice ?? "")
        XCTAssertTrue(vm.alertsNotice?.contains("Notifications") == true)
    }

    func testOutsideTheAppBundleNothingIsOfferedOrAsked() async {
        notifier.available = false
        let vm = model()
        await started(vm)
        XCTAssertFalse(vm.showAlertsPrompt)
        await vm.setAlerts(true)
        XCTAssertEqual(notifier.requests, 0)
        XCTAssertFalse(vm.alertsOn)
        XCTAssertNotNil(vm.alertsNotice)
    }

    func testNotNowIsRememberedButTheSettingStaysAvailable() async {
        let vm = model()
        await started(vm)
        vm.dismissAlertsPrompt()
        XCTAssertFalse(vm.showAlertsPrompt)
        XCTAssertTrue(defaults.bool(forKey: "alertsPromptDismissed"))
        let again = model()
        XCTAssertFalse(again.alertsOn)
        await again.setAlerts(true)
        XCTAssertTrue(again.alertsOn)
    }

    func testTheSavedChoiceIsReadAtStart() {
        defaults.set(true, forKey: "alertsOn")
        XCTAssertTrue(model().alertsOn)
    }

    func testPythonWatchActiveMeansNoChecksAndNoOffer() async {
        let vm = model(watchOff: true)
        vm.start()
        await wait { vm.phase == .ready && !vm.scanning }
        vm.checkForNew()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(backend.opened, 0)
        XCTAssertFalse(vm.showAlertsPrompt)
    }

    func testBriefingEntryAndACountsOnlyNotification() async {
        let vm = model()
        await started(vm)
        await vm.setAlerts(true)
        backend.box.important = [MailHit(sender: "Mina", address: "mina@friends.test", date: clock, subject: "Plans", snippet: "")]
        clock = at(19, 9)
        vm.checkForNew()
        await wait { !vm.entries.isEmpty }
        let entry = vm.entries.last
        XCTAssertTrue(entry?.text.hasPrefix("Good morning.") == true)
        XCTAssertEqual(entry?.hits.map(\.sender), ["Mina"])
        await wait { !self.notifier.posts.isEmpty }
        XCTAssertEqual(notifier.posts, ["Good morning. 0 trials ending soon, 1 important mail."])
        XCTAssertFalse(notifier.posts[0].contains("Mina"))
    }

    func testATrialInTheBriefingAndAnAlertIsShownOnceWithItsMailAndStopAction() async {
        let vm = model()
        await started(vm)
        await vm.setAlerts(true)
        backend.box.arrive("t", trialMail(ends: "Dec 21, 2026"))
        clock = at(19, 9)   // 2 days left: an alert, and the morning briefing lists the same trial
        vm.checkForNew()
        await wait { !vm.entries.isEmpty }
        await wait { self.notifier.posts.count == 2 }
        XCTAssertEqual(vm.entries.count, 1)
        let entry = vm.entries[0]
        XCTAssertTrue(entry.text.contains("StreamBox (streambox.test) free trial ends in 2 days (Dec 21)"), entry.text)
        XCTAssertEqual(entry.hits.map(\.address), ["billing@streambox.test"])
        XCTAssertEqual(entry.muteDomains, ["streambox.test"])
        XCTAssertEqual(notifier.posts.count, 2)   // notifications are unchanged
    }

    func testMutingFromTheStopActionAndAlertMeAgain() async {
        let vm = model()
        await started(vm)
        await newPayment(vm)
        vm.mute("shop.test")
        XCTAssertEqual(vm.mutedDomains, ["shop.test"])
        let shown = vm.entries.count
        await newPayment(vm, "Shop", amount: "$6.00")   // a new payment from the muted sender stays silent
        XCTAssertEqual(vm.entries.count, shown)
        vm.unmute("shop.test")
        XCTAssertEqual(vm.mutedDomains, [])
        await newPayment(vm, "Shop", amount: "$7.00")
        XCTAssertEqual(vm.entries.count, shown + 1)
    }

    func testASharedDomainCannotBeMutedAndHasNoStopAction() async {
        let vm = model()
        await started(vm)
        backend.box.arrive("g", rawMail(subject: "Your receipt $5.00", from: "Friend <f@gmail.com>", date: "Fri, 18 Dec 2026 09:00:00 +0000"))
        clock = clock.addingTimeInterval(1800)
        vm.checkForNew()
        await wait { !vm.entries.isEmpty }
        XCTAssertNil(vm.entries.last?.muteDomain)
        vm.mute("gmail.com")
        XCTAssertEqual(vm.mutedDomains, [])
        XCTAssertNotNil(vm.alertsNotice)
    }

    func testSignInEndedIsSaidOnceAndReturnsToConnect() async {
        let vm = model()
        await started(vm)
        backend.openError = MailError("gone", kind: .noSavedLogin)
        clock = clock.addingTimeInterval(1800)
        vm.checkForNew()
        await wait { vm.phase == .signedOut }
        XCTAssertEqual(vm.phase, .signedOut)
        XCTAssertEqual(vm.error, "Your Google sign-in has ended. Connect Gmail again.")
        let opened = backend.opened
        vm.checkForNew()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(backend.opened, opened)
    }

    func testOtherFailuresAreQuiet() async {
        let vm = model()
        await started(vm)
        backend.openError = MailError("Gmail is busy")
        vm.checkForNew()
        try? await Task.sleep(nanoseconds: 80_000_000)
        XCTAssertEqual(vm.phase, .ready)
        XCTAssertNil(vm.error)
    }

    func testDemoShowsTheSyntheticBriefingAndAlertAndNeverAsksOrPosts() async {
        let vm = MailViewModel(backend: DemoMailBackend(signedIn: true, now: clock), now: { self.clock }, notifier: notifier, defaults: defaults, makeEngine: { _ in nil })
        vm.start()
        await wait { vm.entries.count >= 1 }
        XCTAssertTrue(vm.entries.contains { $0.text.hasPrefix("Good morning.") })
        XCTAssertTrue(vm.entries.contains { $0.muteDomain != nil })   // the trial is in the briefing only, with its stop action
        XCTAssertTrue(vm.showAlertsPrompt)
        await vm.setAlerts(true)
        XCTAssertTrue(vm.alertsOn)
        vm.checkForNew()
        XCTAssertEqual(notifier.requests, 0)
        XCTAssertTrue(notifier.posts.isEmpty)
        XCTAssertEqual(vm.entries.count, 1)   // shown once, and the trial once
        vm.mute(vm.entries.compactMap(\.muteDomain)[0])
        XCTAssertEqual(vm.mutedDomains.count, 1)
    }

    func testQuietHoursShowNothingYetAndPostNothing() async {
        let vm = model()
        await started(vm)
        await vm.setAlerts(true)
        clock = at(19, 23)   // quiet hours: shown and posted later, not now
        await newPayment(vm)
        XCTAssertEqual(vm.entries.count, 0)
        XCTAssertTrue(notifier.posts.isEmpty)
    }
}

final class ConnectNoticeTests: XCTestCase {
    func testThePromiseIsExactlyWhatTheAppDoes() {
        let notice = GoogleConstants.notices["readonly"] ?? ""
        XCTAssertTrue(notice.contains("While Sabai is open, it checks for new mail every 30 minutes"), notice)
        XCTAssertTrue(notice.contains("alerts if you turn them on"), notice)
        XCTAssertFalse(notice.contains("notifies you"), notice)
    }
}
