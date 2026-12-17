import XCTest
@testable import AssistantCore

/// Compares the Swift mail code with results the Python reference produced (Tests/parity/make_fixtures.py).
/// Python writes Korean won amounts as "17,000원"; Swift writes "₩17,000". `english` maps one to the other.
final class MailParityTests: XCTestCase {
    struct Fixture: Decodable {
        struct Case: Decodable { let name: String; let raw_b64: String; let item: Item?; let known_difference: String? }
        struct Item: Decodable { let category, sender, name, subject: String; let amount, link: String?; let snippet: String; let date: Int }
        struct Header: Decodable { let input, decoded: String }
        struct Address: Decodable { let input, name, address: String }
        struct DateCase: Decodable { let input: String; let epoch: Int? }
        let generated_at, account, report: String
        let total: Int
        let cases: [Case]
        let headers: [Header]
        let addresses: [Address]
        let dates: [DateCase]
    }

    static let fixture: Fixture = {
        let url = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().appendingPathComponent("parity/parity.json")
        return try! JSONDecoder().decode(Fixture.self, from: Data(contentsOf: url))
    }()

    func english(_ amount: String?) -> String? {
        guard let amount, amount.hasSuffix("원") else { return amount }
        return "₩" + amount.dropLast()
    }

    func testFixtureHasEnoughCases() { XCTAssertGreaterThanOrEqual(Self.fixture.cases.count, 25) }

    func testEveryMailGivesThePythonItem() throws {
        for c in Self.fixture.cases where c.known_difference == nil {
            let parsed = MailItem.parse(Data(base64Encoded: c.raw_b64)!)
            guard let expected = c.item else { XCTAssertNil(parsed, c.name); continue }
            guard let got = parsed else { XCTFail("\(c.name): Swift found no item"); continue }
            XCTAssertEqual(got.category, expected.category, c.name)
            XCTAssertEqual(got.sender, expected.sender, c.name)
            XCTAssertEqual(got.name, expected.name, c.name)
            XCTAssertEqual(got.subject, expected.subject, c.name)
            XCTAssertEqual(got.amount, english(expected.amount), c.name)
            XCTAssertEqual(got.snippet, expected.snippet, c.name)
            XCTAssertEqual(got.link, expected.link, c.name)
            XCTAssertEqual(Int(got.date.timeIntervalSince1970), expected.date, c.name)
        }
    }

    func testStatedDifferences() throws {
        let raw = Self.fixture.cases.first { $0.name == "raw_utf8_subject" }!
        let utf8 = MailItem.parse(Data(base64Encoded: raw.raw_b64)!)
        XCTAssertEqual(utf8?.subject, "[Shop] 멤버십 결제 완료")   // Python: mojibake
        let named = Self.fixture.cases.first { $0.name == "encoded_name_with_newline" }!
        XCTAssertEqual(MailItem.parse(Data(base64Encoded: named.raw_b64)!)?.name, "Netflix - Netflix · https://evil.example")   // Python: "//evil.example"
        XCTAssertEqual(MailItem.parse(Data(base64Encoded: named.raw_b64)!)?.sender, "info@netflix.example.com")
    }

    func testReportTextMatchesPython() {
        let f = Self.fixture
        let items = f.cases.filter { $0.known_difference == nil }.compactMap { MailItem.parse(Data(base64Encoded: $0.raw_b64)!) }
        let utc = TimeZone(identifier: "UTC")!
        let generated = Calendar(identifier: .gregorian).date(from: { var c = DateComponents(); c.timeZone = utc; c.year = 2026; c.month = 12; c.day = 12; c.hour = 9; c.minute = 30; return c }())!
        let text = MoneyReport.report(account: f.account, total: f.total, items: items, method: "rules", generated: generated, timeZone: utc)
        // Stated difference: several mails on one day count as one payment, so the monthly rhythm Python missed is found.
        let found = "| Shop | billing@shop.example.com | Monthly | 11 | ₩17,000 | 2024-03-02 |\n"
        XCTAssertTrue(text.contains(found))
        XCTAssertEqual(text.replacingOccurrences(of: found, with: ""), f.report)
    }

    func testHeaderDecoding() { for h in Self.fixture.headers { XCTAssertEqual(HeaderDecoding.decode(h.input), h.decoded, h.input) } }

    func testAddressParsing() {
        for a in Self.fixture.addresses {
            let got = MailAddress.parseHeader(a.input)
            XCTAssertEqual(got.name, a.name, a.input)
            XCTAssertEqual(got.address, a.address, a.input)
        }
    }

    func testDateParsing() {
        for d in Self.fixture.dates { XCTAssertEqual(MailDate.parse(d.input).map { Int($0.timeIntervalSince1970) }, d.epoch, d.input) }
    }
}

final class MimeRobustnessTests: XCTestCase {
    func testNeverCrashesOnMalformedInput() {
        var generator = SystemRandomNumberGenerator()
        let seeds = ["", "\r\n", "Content-Type: multipart/mixed; boundary=\"\"\r\n\r\nx", "Content-Type: multipart/mixed; boundary=B\r\n\r\n--B",
                     "Subject: =?utf-8?B?????=\r\n\r\n", "Subject: =?\r\n =?x?q?=\r\n\r\n", "Date: ,,,\r\n\r\n", "From: <<<>>>\r\n\r\n", ":\r\n\r\n", "\u{0}\u{1}\u{2}"]
        for seed in seeds { _ = MailItem.parse(Data(seed.utf8)) }
        for _ in 0..<300 {
            let bytes = (0..<Int.random(in: 0..<400, using: &generator)).map { _ in UInt8.random(in: 0...255, using: &generator) }
            _ = MailItem.parse(Data(bytes))
            _ = HeaderDecoding.decode(String(decoding: bytes, as: UTF8.self))
            _ = MailAddress.parseHeader(String(decoding: bytes, as: UTF8.self))
            _ = MailDate.parse(String(decoding: bytes, as: UTF8.self))
            _ = HTMLEntities.unescape(String(decoding: bytes, as: UTF8.self))
        }
    }

    func testDeepNestingIsCut() {
        var body = "Content-Type: text/plain\r\n\r\nbottom"
        for level in 0..<200 { body = "Content-Type: multipart/mixed; boundary=B\(level)\r\n\r\n--B\(level)\r\n\(body)\r\n--B\(level)--\r\n" }
        let message = MimeParser.parse(Data(body.utf8))
        XCTAssertLessThanOrEqual(message.walk().count, MimePart.maxDepth + 2)
    }

    func testManyPartsAndBrokenEncodingsStayLinear() {
        let part = "--B\r\nContent-Type: text/plain\r\nContent-Transfer-Encoding: base64\r\n\r\n!!!===\r\n"
        let raw = "Content-Type: multipart/mixed; boundary=B\r\n\r\n" + String(repeating: part, count: 5000)
        XCTAssertEqual(MimeParser.parse(Data(raw.utf8)).walk().count, 5001)
    }

    func testBase64AndQuotedPrintable() {
        XCTAssertEqual(BodyDecoding.base64(Data("QUJD\r\nREU=".utf8)), Data("ABCDE".utf8))
        XCTAssertEqual(BodyDecoding.base64(Data("QQ==QQ==".utf8)), Data("A".utf8))
        XCTAssertEqual(BodyDecoding.quotedPrintable(Data("a=3Db =\r\nc =ZZ\r\n".utf8)), Data("a=b c =ZZ\n".utf8))
    }

    func testEntities() {
        XCTAssertEqual(HTMLEntities.unescape("&amp; &lt;b&gt; &#65;&#x42; &nbsp;|&copy &#0; &#x110000; &bogus; &#128;"), "& <b> AB \u{A0}|© \u{FFFD} \u{FFFD} &bogus; €")
    }

    func testBoundaryAndUnknownCharsetsDoNotThrow() {
        XCTAssertEqual(Charset.decodeBody(Data("abc".utf8), charset: "x-nonexistent"), "abc")
        XCTAssertEqual(Charset.decodeBody(Data([0xB0, 0xE1]), charset: "euc-kr"), "결")
        XCTAssertNotNil(Charset.decodeStrict(Data([0xB0, 0xE1, 0xC1, 0xA6]), charset: "gb2312"))
        XCTAssertNotNil(Charset.decodeStrict(Data("abc".utf8), charset: "iso-2022-kr"))
    }
}
