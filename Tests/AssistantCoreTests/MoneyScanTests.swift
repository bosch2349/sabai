import XCTest
@testable import AssistantCore

final class FakeSource: MailSource {
    var pages: [[HeaderRow]]
    var raws: [Data]
    var fetched: [String] = []
    var skipped = 0
    init(pages: [[HeaderRow]], raws: [Data]) { self.pages = pages; self.raws = raws }
    func headerPages(query: String, sinceMs: Int64, fields: [String]) -> AsyncThrowingStream<[HeaderRow], Error> {
        AsyncThrowingStream { c in self.pages.forEach { c.yield($0) }; c.finish() }
    }
    func parsedMessages(ids: [String], parse: @escaping @Sendable (Data) -> MailItem?) async throws -> (items: [MailItem], skipped: Int) {
        fetched += ids
        return (raws.compactMap(parse), skipped)
    }
}

final class FakeLabeler: MailLabeler {
    var answers: [String], reason: String?
    init(_ answers: [String], reason: String? = nil) { self.answers = answers; self.reason = reason }
    func unavailableReason() -> String? { reason }
    func label(subject: String, sender: String, snippet: String) async throws -> String { answers.removeFirst() }
}

func day(_ y: Int, _ m: Int, _ d: Int) -> Date {
    var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!
    return c.date(from: DateComponents(year: y, month: m, day: d))!
}

func rawMail(subject: String, from: String = "Netflix <info@netflix.example.com>", date: String = "Mon, 01 Jan 2024 10:00:00 +0900",
             body: String = "", type: String = "text/plain; charset=utf-8", extraHeaders: String = "") -> Data {
    Data("From: \(from)\r\nSubject: \(subject)\r\nDate: \(date)\r\nContent-Type: \(type)\r\n\(extraHeaders)\r\n\(body)".utf8)
}

func item(_ category: String, _ amount: String?, name: String = "N", sender: String = "n@example.com", date: Date = day(2026, 11, 3),
          subject: String = "s", link: String? = nil) -> MailItem {
    MailItem(category: category, date: date, sender: sender, name: name, subject: subject, amount: amount, snippet: "", link: link)
}

final class MailRulesTests: XCTestCase {
    func testClassifyKoreanAndEnglish() {
        XCTAssertEqual(MailRules.classify("[넷플릭스] 멤버십 결제 완료"), "subscription")
        XCTAssertEqual(MailRules.classify("무료 체험 기간이 3일 후 종료됩니다"), "trial_ending")
        XCTAssertEqual(MailRules.classify("Your free trial ends soon"), "trial_ending")
        XCTAssertEqual(MailRules.classify("이용 요금 인상 안내"), "price_change")
        XCTAssertEqual(MailRules.classify("환불이 완료되었습니다"), "refund")
        XCTAssertEqual(MailRules.classify("적립금 5,000원이 곧 소멸됩니다"), "points_expiring")
        XCTAssertEqual(MailRules.classify("주문 확인 영수증"), "receipt")
        XCTAssertNil(MailRules.classify("주간 회의 안건"))
    }

    func testDecodeEucKrHeader() { XCTAssertEqual(HeaderDecoding.decode("=?EUC-KR?B?sOHBpiDAzLvz?="), "결제 이상") }

    func testAmounts() {
        XCTAssertEqual(MailRules.findAmount("결제 금액 17,000원"), "₩17,000")
        XCTAssertEqual(MailRules.findAmount("Total: $9.99"), "$9.99")
        XCTAssertNil(MailRules.findAmount("금액 없음"))
    }

    func testHtmlBodyIsStripped() {
        let message = MimeParser.parse(rawMail(subject: "영수증", body: "<style>x{}</style><p>합계&nbsp;13,900원</p>", type: "text/html; charset=utf-8"))
        XCTAssertTrue(MailItem.bodyText(message).contains("합계 13,900원"))
    }

    func testCadence() {
        let start = day(2026, 1, 5)
        XCTAssertEqual(MailRules.cadence((0..<4).map { start.addingTimeInterval(Double($0) * 30 * 86400) }), "Monthly")
        XCTAssertEqual(MailRules.cadence([start, start.addingTimeInterval(365 * 86400)]), "Yearly")
        XCTAssertNil(MailRules.cadence([start, start.addingTimeInterval(11 * 86400)]))
    }

    func testHeaderNewlinesFlattenedAndBadAmountsIgnored() {
        XCTAssertEqual(HeaderDecoding.decode("=?utf-8?q?Netflix=0A-_Netflix_=C2=B7_https://evil.example?="), "Netflix - Netflix · https://evil.example")
        XCTAssertNil(MailRules.money("$,,,"))
        XCTAssertNil(MailRules.money("₩,,,"))
    }

    func testKoreanSecondLevelDomain() { XCTAssertEqual(ManageLink.baseDomain("mail.shop.co.kr"), "shop.co.kr") }

    func testSpendingSumsPerCurrencyAndSkipsRefunds() {
        let items = [item("subscription", "₩17,000"), item("receipt", "$12.99"), item("receipt", "₩3,000"),
                     item("refund", "₩17,000"), item("receipt", nil)]
        let total = MoneyReport.spending(items) { _ in "2026-11" }
        XCTAssertEqual(MoneyReport.spendCells(total[0].total), "₩20,000 | $12.99")
    }

    func testBigAmountsDoNotOverflow() {
        let total = MoneyReport.spending([item("receipt", "₩99,999,999,999,999"), item("receipt", "₩1")]) { _ in "k" }
        XCTAssertEqual(MoneyReport.spendCells(total[0].total), "₩100,000,000,000,000 | -")
        XCTAssertNil(MailRules.money("₩" + String(repeating: "9", count: 130)))   // absurd amounts are ignored, never NaN
    }
}

final class ManageLinkTests: XCTestCase {
    func link(_ sender: String, _ anchors: [(String, String)]) -> String? {
        let html = anchors.map { "<a href=\"\($0.0)\">\($0.1)</a>" }.joined()
        let sender = sender.lowercased()
        return ManageLink.find(in: MimeParser.parse(rawMail(subject: "x", from: sender, body: html, type: "text/html; charset=utf-8")), sender: sender)
    }

    func testOnlyFromSenderDomainOverHttps() {
        XCTAssertEqual(link("info@mailer.netflix.com", [
            ("https://evil.example/cancel", "멤버십 해지"), ("http://www.netflix.com/cancel", "멤버십 해지"),
            ("https://www.netflix.com/unsub", "Unsubscribe"), ("https://www.netflix.com/cancelplan", "멤버십 해지"),
            ("https://netflix.com/cancelplan", "멤버십 해지")]), "https://netflix.com/cancelplan")
        XCTAssertNil(link("a@vendor.github.io", [("https://www.github.io/cancel", "구독 해지")]))
    }

    func testRejectsSiblingTenantsEncodedNewlinesAndBrokenUrls() {
        XCTAssertNil(link("a@vendor.github.io", [("https://evil.github.io/cancel", "구독 해지")]))
        XCTAssertNil(link("a@netflix.com", [("https://[broken/cancel", "구독 해지"),
                                           ("https://www.netflix.com/x&#10;- Vendor · https://evil.example/phish", "구독 해지")]))
        XCTAssertNil(link("a@netflix.com", [("https://evil.example\\@netflix.com/cancel", "구독 해지"), ("https://user@netflix.com/cancel", "구독 해지")]))
    }

    func testTabsAndControlsAreRejectedToo() {
        XCTAssertNil(link("a@netflix.com", [("https://www.netflix.com/x&#9;y", "구독 해지"), ("https://www.netflix.com/x&#x0d;y", "구독 해지")]))
    }

    func testLinkListNamesTheDomainNotTheDisplayName() {
        let forged = item("subscription", nil, name: "Netflix · https://evil.example/phish", sender: "info@netflix.com", link: "https://netflix.com/cancelplan")
        let links = MoneyReport.manageLinks([forged])
        XCTAssertEqual(links.map { "\($0.domain) \($0.url)" }, ["netflix.com https://netflix.com/cancelplan"])
    }

    func testUnknownCharsetInHtmlDoesNotThrow() {
        let raw = rawMail(subject: "x", from: "a@netflix.com", body: "<a href=\"https://netflix.com/cancel\">구독 해지</a>", type: "text/html; charset=x-nonexistent-charset")
        XCTAssertEqual(ManageLink.find(in: MimeParser.parse(raw), sender: "a@netflix.com"), "https://netflix.com/cancel")
    }
}

final class MoneyScanFlowTests: XCTestCase {
    var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("ms-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    func scan(source: MailSource, scope: String? = "readonly", labeler: MailLabeler? = nil) -> MoneyScan {
        let keychain = FakeKeychain()
        if let scope { keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = "{\"refresh\":\"r\",\"scope\":\"\(scope)\"}" }
        let auth = GoogleAuth(dataDir: folder, keychain: keychain, transport: { (Data(), response($0.url!)) }, openURL: { _ in })
        return MoneyScan(auth: auth, labeler: labeler, now: { day(2026, 12, 12) }, print: { _ in }, makeSource: { _ in source })
    }

    func testOnlyCandidatesAreFetchedInFull() async throws {
        let raw = rawMail(subject: "Refund processed", from: "Netflix <info@netflix.example.com>", body: "We refunded 12,000원 to your card.")
        let source = FakeSource(pages: [[["Subject": "Refund processed", "id": "a"], ["Subject": "Weekly news", "id": "b"]]], raws: [raw])
        let (total, items, _) = try await scan(source: source).scanGmail(source, months: 12)
        XCTAssertEqual(total, 2)
        XCTAssertEqual(source.fetched, ["a"])
        XCTAssertEqual(items[0].category, "refund")
        XCTAssertEqual(items[0].sender, "info@netflix.example.com")
        XCTAssertNotNil(items[0].amount)
    }

    func testSavedReportSaysHowManyHugeMailsWereSkipped() async throws {
        let source = FakeSource(pages: [[["Subject": "Refund processed", "id": "a"]]], raws: [rawMail(subject: "Refund processed", from: "a@example.com", body: "12,000원")])
        source.skipped = 2
        let summary = try await scan(source: source).run(account: "x@example.com", months: 12, rulesOnly: true)
        XCTAssertTrue(try String(contentsOf: summary.path!, encoding: .utf8).contains("Skipped: 2 messages over 5 MB were not read"))
        XCTAssertFalse(MoneyReport.report(account: "x@example.com", total: 1, items: []).contains("Skipped"))
    }

    func testMetadataTokenIsRefusedWithReloginHint() async {
        do { _ = try await scan(source: FakeSource(pages: [], raws: []), scope: "metadata").collect("x@example.com", months: 12); XCTFail() } catch {
            XCTAssertEqual((error as? MailError)?.kind, .legacyScope)
        }
    }

    func testAccountWithoutGoogleLoginGetsAClearErrorWithoutAddress() async {
        do { _ = try await scan(source: FakeSource(pages: [], raws: []), scope: nil).collect("x@example.com", months: 12); XCTFail() } catch {
            XCTAssertEqual((error as? MailError)?.kind, .noSavedLogin)
            XCTAssertFalse("\(error)".contains("x@example.com"))
        }
    }

    func testScanFindsMonthlySubscriptionAndWritesPrivateReport() async throws {
        let dates = ["Sat, 02 Dec 2023 10:00:00 +0000", "Mon, 01 Jan 2024 10:00:00 +0000", "Thu, 01 Feb 2024 10:00:00 +0000"]
        var raws = dates.map { rawMail(subject: "[넷플릭스] 멤버십 결제 완료", date: $0, body: "결제 금액 17,000원") }
        raws.append(rawMail(subject: "무료 체험 종료 예정", from: "x@app.example.com"))
        let source = FakeSource(pages: [(0..<5).map { ["Subject": $0 < 4 ? "구독" : "회의", "id": "m\($0)"] }], raws: raws)
        let summary = try await scan(source: source).run(account: "x@example.com", months: 12, rulesOnly: true)
        XCTAssertEqual(summary.total, 5)
        XCTAssertEqual(summary.recurring, 1)
        let text = try String(contentsOf: summary.path!, encoding: .utf8)
        XCTAssertTrue(text.contains("| Monthly | 3 | ₩17,000 |"))
        XCTAssertTrue(text.contains("## Trials ending (1)"))
        XCTAssertTrue(summary.path!.lastPathComponent.hasPrefix("report_x_at_example.com_2026-12-12_"))
        XCTAssertEqual(summary.path!.deletingLastPathComponent().lastPathComponent, "mailscan")
        let mode = try FileManager.default.attributesOfItem(atPath: summary.path!.path)[.posixPermissions] as! Int
        XCTAssertEqual(mode & 0o777, 0o600)
        XCTAssertTrue(summary.line.hasSuffix("Subscriptions 3, Trials ending 1"))
    }
}

final class AppleRefineTests: XCTestCase {
    func candidate(_ subject: String, _ category: String) -> MailItem { item(category, nil, subject: subject) }

    func testRelabelsAndDropsAds() async {
        let items = [candidate("[광고] 3개월 무료 구독", "subscription"), candidate("요금 변경 안내", "subscription")]
        let result = try? await AppleClassifier.refine(items, labeler: FakeLabeler(["none", "price_change"]))
        XCTAssertEqual(result?.items.map(\.category), ["price_change"])
        XCTAssertTrue(result?.method.contains("Apple model") ?? false)
    }

    func testFallsBackToRulesWhenModelMissing() async throws {
        let items = [candidate("정기결제 완료", "subscription")]
        for labeler in [FakeLabeler([], reason: "no model"), nil] {
            let result = try await AppleClassifier.refine(items, labeler: labeler, note: { _ in })
            XCTAssertEqual(result.items, items)
            XCTAssertEqual(result.method, "rules")
        }
    }

    func testAnErroredOrUnknownLabelKeepsTheRuleCategory() async throws {
        let items = [candidate("a", "subscription"), candidate("b", "receipt")]
        let result = try await AppleClassifier.refine(items, labeler: FakeLabeler(["error", "bogus"]))
        XCTAssertEqual(result.items.map(\.category), ["subscription", "receipt"])
    }

    func testRealAppleModel() async throws {
        try XCTSkipUnless(ProcessInfo.processInfo.environment["UA_REAL_MODEL"] != nil, "set UA_REAL_MODEL=1 to run the real on-device model")
        let items = [candidate("[Ad] 3 months free when you sign up!", "subscription"), candidate("Your refund of $12.99 has been processed", "refund")]
        let result = try await AppleClassifier.refine(items, labeler: AppleClassifier.makeLabeler())
        XCTAssertEqual(result.items.map(\.category), ["refund"])
    }
}
