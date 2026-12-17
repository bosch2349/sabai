import XCTest
@testable import AssistantCore

@MainActor final class MovingTests: XCTestCase {
    private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
    private func at(_ day: Int, _ hour: Int = 9) -> Date { utc.date(from: DateComponents(year: 2026, month: 12, day: day, hour: hour))! }
    private func mail(_ subject: String, _ snippet: String) -> MailHit { MailHit(sender: "Swift Movers", address: "hi@movers.example.com", date: at(10), subject: subject, snippet: snippet) }
    private func day(_ subject: String, _ snippet: String) -> Date? { Moving.day(mail(subject, snippet), now: at(15), calendar: utc) }

    func testOnlyAMailAboutAMoveWithOneDayAheadCounts() {
        XCTAssertEqual(day("Your moving day", "The crew comes on Dec 20."), at(20, 0))
        XCTAssertEqual(day("이사 예약 확인", "12월 20일 오전에 방문합니다."), at(20, 0))
        XCTAssertNil(day("Your moving day", "Booked on Dec 16. The crew comes on Dec 20."))   // which one?
        XCTAssertNil(day("Your moving day", "It was on Dec 2, 2026."))
        XCTAssertNil(day("Moving sale", "Everything must go by Dec 20."))
        XCTAssertNil(day("이사회 안내", "12월 20일 개최"))   // a board meeting
    }

    func testItTakesTheFirstFreeHourOfAWorkday() {
        XCTAssertEqual(Moving.workday(from: at(20, 0), now: at(15), calendar: utc), at(21, 0))   // Dec 20, 2026 is a Sunday
        let busy = [CalendarEvent(title: "Team", start: at(21, 10), end: at(21, 12), allDay: false), CalendarEvent(title: "Trip", start: at(21, 0), end: at(22, 0), allDay: true)]
        XCTAssertEqual(Moving.slot(at(21, 0), busy, calendar: utc), at(21, 13))
    }

    func testMovingAMeetingIsNotMovingHouse() {
        XCTAssertTrue(Moving.asks("I'm moving on Dec 20"))
        XCTAssertTrue(Moving.asks("Help me with my move"))
        XCTAssertFalse(Moving.asks("I'm moving my dentist visit to Dec 20"))
        XCTAssertFalse(Moving.asks("Move my visit to Thursday"))
    }

    func testPickingOnePutsACardThatIsNotSavedYet() async {
        let vm = MailViewModel(backend: DemoMailBackend(signedIn: true, now: at(15)), now: { self.at(15) }, defaults: UserDefaults(suiteName: UUID().uuidString)!, calendar: utc, makeEngine: { _ in Silent() }, makeSuggester: { nil })
        vm.start()
        for _ in 0..<100 where vm.phase != .ready { try? await Task.sleep(nanoseconds: 20_000_000) }
        _ = try? await vm.backend.allowActions()
        vm.send("I'm moving on Dec 20")
        XCTAssertEqual(vm.entries.last?.attachments, [.move(at(20, 0))])
        vm.send("1")
        for _ in 0..<100 where vm.action?.event == nil { try? await Task.sleep(nanoseconds: 20_000_000) }
        XCTAssertEqual(vm.action?.event?.title, Moving.chore)
        XCTAssertEqual(vm.action?.event.map { utc.component(.day, from: $0.start) }, 21)
        XCTAssertEqual(vm.action?.event?.status, .editing)
    }

    private final class Silent: MailChatEngine { func reply(to text: String) async throws -> String { "" } }
}
