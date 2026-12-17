import XCTest
@testable import AssistantCore

/// Each parse of hostile input must finish quickly; one mail may never stall or kill a scan.
final class MailTimingTests: XCTestCase {
    let std = "From: X <a@evil.example.com>\r\nSubject: receipt\r\nDate: Mon, 01 Jan 2024 10:00:00 +0000"

    func mail(_ headers: String, _ body: String) -> Data { Data((headers + "\r\n\r\n" + body).utf8) }

    func assertFast(_ name: String, _ data: Data, file: StaticString = #filePath, line: UInt = #line) {
        let start = Date()
        _ = MailItem.parse(data)
        let seconds = Date().timeIntervalSince(start)
        print("TIMING \(name): \(String(format: "%.3f", seconds)) s")
        XCTAssertLessThan(seconds, 1, name, file: file, line: line)
    }

    func html(_ body: String) -> Data { mail(std + "\r\nContent-Type: text/html", body) }

    func testHostileHtmlStaysFast() {
        assertFast("1 MB of <", html(String(repeating: "<", count: 1_000_000)))
        assertFast("<script repeated", html(String(repeating: "<script", count: 150_000)))
        assertFast("<style repeated, one closer", html(String(repeating: "<style>", count: 100_000) + "</style>"))
        assertFast("<a href= repeated", html(String(repeating: "<a href=", count: 125_000)))
        assertFast("unclosed link repeated", html(String(repeating: "<a href=\"https://x.example\">", count: 36_000)))
        assertFast("& repeated", html(String(repeating: "&", count: 1_000_000)))
    }

    func testHostileSubjectsAndBodiesStayFast() {
        assertFast("100 KB digits in subject", mail("From: X <a@evil.example.com>\r\nSubject: receipt " + String(repeating: "1", count: 100_000) + "\r\nDate: Mon, 01 Jan 2024 10:00:00 +0000", "x"))
        assertFast("1 MB digits in body", mail(std, String(repeating: "1", count: 1_000_000)))
        assertFast("KRW and comma runs", mail(std, String(repeating: "₩,", count: 500_000)))
        assertFast("many =? in subject", mail("From: X <a@evil.example.com>\r\nSubject: receipt " + String(repeating: "=?a?q?", count: 20_000) + "\r\nDate: Mon, 01 Jan 2024 10:00:00 +0000", "x"))
        assertFast("repeated encoded words", mail("From: X <a@evil.example.com>\r\nSubject: " + String(repeating: "=?utf-8?q?receipt?= ", count: 5_000) + "\r\nDate: Mon, 01 Jan 2024 10:00:00 +0000", "x"))
    }

    /// 400 KB, the most a text part keeps: every variant must stay linear.
    func testRepeatedBlocksAndTagsStayLinear() {
        func repeated(_ unit: String) -> Data { html(String(repeating: unit, count: 400_000 / unit.utf8.count)) }
        assertFast("<script></script>", repeated("<script></script>"))
        assertFast("<style></style>", repeated("<style></style>"))
        assertFast("<SCRIPT></SCRIPT>", repeated("<SCRIPT></SCRIPT>"))
        assertFast("script+style mixed", repeated("<script></script><style></style>"))
        assertFast("script, no style", repeated("<script>x</script>y"))
        assertFast("<a href=...> without >", html("<a " + String(repeating: "href=\"https://a\"", count: 400_000 / 16)))
        assertFast("<a href='...'> without >", html("<a " + String(repeating: "href='https://a'", count: 400_000 / 16)))
        assertFast("<A HREF=...> without >", html("<A " + String(repeating: "HREF=\"https://a\"", count: 400_000 / 16)))
        assertFast("links with closers", repeated("<a href=\"https://a\">x</a>"))
        assertFast("Korean first, then blocks", html("가" + String(repeating: "<script></script>", count: 23_000)))
        assertFast("Korean first, then links", html("가" + String(repeating: "<a href=\"https://a\">x</a>", count: 14_000)))
    }

    func testSubjectIsCappedAndBigTextPartsAreCut() {
        let subject = HeaderDecoding.decode("receipt " + String(repeating: "a", count: 5_000))
        XCTAssertEqual(subject.count, 1_000)
        let part = MimeParser.parse(html(String(repeating: "x", count: 900_000)))
        XCTAssertLessThanOrEqual(part.text().utf8.count, MimePart.maxTextBytes)
    }

    func testScriptAndStyleBlocksAreStrippedLikeBefore() {
        XCTAssertEqual(HTMLText.toText("a<script>x</script>b<STYLE>y</Style>c"), "a b c")
        XCTAssertTrue(HTMLText.toText("a<script>no end <b>bold</b>").contains("bold"))
    }

    func testHugeAmountsAreIgnored() {
        XCTAssertNil(MailRules.money("₩" + String(repeating: "9", count: 4000)))
    }

    func testMultipartKeepsContentOnlyInChildren() {
        let raw = "Content-Type: multipart/mixed; boundary=B\r\n\r\n--B\r\nContent-Type: text/plain\r\n\r\nhello\r\n--B--\r\n"
        let root = MimeParser.parse(Data(raw.utf8))
        XCTAssertTrue(root.body.isEmpty)
        XCTAssertEqual(root.children[0].text().trimmingCharacters(in: .whitespacesAndNewlines), "hello")
    }
}

final class MailDateHardeningTests: XCTestCase {
    func testHugeZonesAreInvalidNotCrashes() {
        for zone in ["-9223372036854775808", "9223372036854775807", "99999", "-2400", "2400", "+9999999999999999999"] {
            XCTAssertNil(MailDate.parse("Mon, 01 Jan 2024 10:00:00 \(zone)"), zone)
        }
        XCTAssertNotNil(MailDate.parse("Mon, 01 Jan 2024 10:00:00 +0900"))
        XCTAssertNotNil(MailDate.parse("Mon, 01 Jan 2024 10:00:00 -2359"))   // below 24 h: valid, as in Python
    }

    func testOffsetsBeyondEighteenHoursAreStillHonoured() {
        let base = MailDate.parse("Mon, 01 Jan 2024 10:00:00 +0000")!
        XCTAssertEqual(MailDate.parse("Mon, 01 Jan 2024 10:00:00 +1830")!.timeIntervalSince(base), -(18 * 3600 + 30 * 60))
    }
}

final class SenderSpoofTests: XCTestCase {
    func parsed(_ from: String) -> MailItem? {
        MailItem.parse(Data("From: \(from)\r\nSubject: receipt\r\nDate: Mon, 01 Jan 2024 10:00:00 +0000\r\n\r\nx".utf8))
    }

    func testEncodedWordCannotChangeTheAddress() {
        let evil = "<billing@netflix.com>"
        let b64 = "=?utf-8?B?" + Data("Netflix \(evil)".utf8).base64EncodedString() + "?="
        for from in [b64 + " <x@evil.example.com>", "=?utf-8?q?Netflix_<billing@netflix.com>?= <x@evil.example.com>",
                     "=?utf-8?q?Netflix_=3Cbilling@netflix.com=3E?= <x@evil.example.com>"] {
            XCTAssertEqual(parsed(from)?.sender, "x@evil.example.com", from)
        }
        XCTAssertEqual(parsed(b64 + " <x@evil.example.com>")?.name, "Netflix <billing@netflix.com>")
    }

    func testQuotesCommentsAndSecondAngleCannotChangeTheAddress() {
        XCTAssertEqual(parsed("\"Netflix <billing@netflix.com>\" <x@evil.example.com>")?.sender, "x@evil.example.com")
        XCTAssertEqual(parsed("\"Netflix <billing@netflix.com>\" <x@evil.example.com>")?.name, "Netflix <billing@netflix.com>")
        XCTAssertEqual(parsed("Netflix <billing@netflix.com> <x@evil.example.com>")?.sender, "")
        XCTAssertEqual(parsed("=?x?q?y?= =?u?q?<billing@netflix.com>=?x?q?y?= <x@evil.example.com>")?.sender, "x@evil.example.com")
        XCTAssertEqual(parsed("(<billing@netflix.com>) <x@evil.example.com>")?.sender, "x@evil.example.com")
        XCTAssertEqual(parsed("Jane \\<billing@netflix.com\\> <x@evil.example.com>")?.sender, "x@evil.example.com")
        XCTAssertEqual(parsed("billing@netflix.com <x@evil.example.com>")?.sender, "x@evil.example.com")
        XCTAssertEqual(parsed("a@netflix.com, b@evil.example.com")?.sender, "")
        XCTAssertEqual(parsed("=?utf-8?q?A?= =?utf-8?q?A?= <x@evil.example.com>")?.name, "AA")
    }

    func testHugeHeaderIsCutBeforeParsing() {
        let header = String(repeating: "a", count: 20_000) + " <x@evil.example.com>"
        XCTAssertEqual(MailAddress.parseHeader(header).address, "")
        XCTAssertEqual(MailAddress.parseHeader("Jane <j@example.com>" + String(repeating: " ", count: 20_000) + "(x)").address, "j@example.com")
    }

    func testUnclosedOrTrailingJunkGivesNoSender() {
        for header in ["\"Netflix <x@evil.example.com>", "Jane (x <a@b.example.com>", "Jane <a@b.example.com> evil", "<a@b.example.com> <c@d.example.com>", "Jane <a@b.example.com> \"q\""] {
            XCTAssertEqual(parsed(header)?.sender, "", header)
            XCTAssertEqual(parsed(header)?.name, "", header)
        }
        XCTAssertEqual(parsed("Jane <a@b.example.com> (note)  ")?.sender, "a@b.example.com")
    }

    func testEncodedWordInsideTheAddressMakesItEmpty() {
        XCTAssertEqual(parsed("N <x@=?utf-8?q?evil?=.com>")?.sender, "")
    }

    func testNamesStillDecode() {
        XCTAssertEqual(parsed("=?EUC-KR?B?sOHBpiDAzLvz?= <a@example.com>")?.name, "결제 이상")
        XCTAssertEqual(parsed("\"Doe, Jane\" <J@Example.com>")?.sender, "j@example.com")
    }
}

final class ManageLinkOriginTests: XCTestCase {
    func link(_ sender: String, _ url: String) -> String? {
        let html = "<a href=\"\(url)\">cancel subscription</a>"
        return ManageLink.find(in: MimeParser.parse(Data("From: \(sender)\r\nContent-Type: text/html\r\n\r\n\(html)".utf8)), sender: sender)
    }

    func testEmptyOrOneLabelOriginsAreRefused() {
        XCTAssertNil(link("billing@", "https://evil.example./cancel"))
        XCTAssertNil(link("billing@.", "https://evil.example./cancel"))
        XCTAssertNil(link("billing@localhost", "https://localhost/cancel"))
        XCTAssertNil(link("billing@co.kr", "https://evil.co.kr/cancel"))
        XCTAssertNil(link("billing@com", "https://evil.com/cancel"))
    }

    func testTrailingDotAndEmptyLabelHostsAreRefused() {
        XCTAssertNil(link("a@netflix.com", "https://www.netflix.com./cancel"))
        XCTAssertNil(link("a@netflix.com", "https://www..netflix.com/cancel"))
        XCTAssertEqual(link("a@netflix.com", "https://www.netflix.com/cancel"), "https://www.netflix.com/cancel")
    }
}

final class ReportEscapingTests: XCTestCase {
    func testHardCodedExpectations() {
        XCTAssertEqual(MoneyReport.safe("a|b"), "a\\|b")
        XCTAssertEqual(MoneyReport.safe("[x](https://evil.example/p)"), "\\[x\\](https: //evil.example/p)")
        XCTAssertEqual(MoneyReport.safe("![img](https://t.example/p.png)"), "!\\[img\\](https: //t.example/p.png)")
        XCTAssertEqual(MoneyReport.safe("<b>*bold*</b> _u_ `c` \\"), "\\<b\\>\\*bold\\*\\</b\\> \\_u\\_ \\`c\\` \\\\")
        XCTAssertEqual(MoneyReport.safe("a\u{202E}b\u{200F}c\u{2066}d\u{0007}e\u{0085}f"), "abcdef")
        XCTAssertFalse(MoneyReport.safe("see www.evil.example/x and WWW.EVIL.EXAMPLE").lowercased().contains("www.e"))
        XCTAssertEqual(MoneyReport.safeURL("https://x.example/a)[b](c)"), "https://x.example/a%29%5Bb%5D%28c%29")
    }

    func testReportCannotGainLinksOrCells() {
        let evil = item("subscription", "₩1,000", name: "Shop | ![x](https://t.example/p.png)", sender: "a|b@example.com",
                        subject: "[Cancel](https://evil.example/c) <img src=x>")
        let text = MoneyReport.report(account: "me@example.com", total: 1, items: [evil], timeZone: TimeZone(identifier: "UTC")!)
        XCTAssertFalse(text.contains("](https://"))
        XCTAssertTrue(text.contains("\\<img src=x\\>"))
        XCTAssertTrue(text.contains("Shop \\| !\\[x\\](https: //t.example/p.png)"))
        for line in text.split(separator: "\n") where line.hasPrefix("| Shop") { XCTAssertEqual(line.components(separatedBy: " | ").count, 3, String(line)) }
    }
}

final class HTTPHardeningTests: XCTestCase {
    /// A tiny local HTTP server: answers every request with `reply` and counts the requests.
    final class Stub {
        let fd = socket(AF_INET, SOCK_STREAM, 0)
        var port: UInt16 = 0
        private(set) var hits = 0
        private let lock = NSLock()
        init(reply: @escaping (UInt16) -> String) {
            var address = sockaddr_in()
            address.sin_family = sa_family_t(AF_INET); address.sin_addr.s_addr = inet_addr("127.0.0.1")
            _ = withUnsafePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(MemoryLayout<sockaddr_in>.size)) } }
            listen(fd, 8)
            var length = socklen_t(MemoryLayout<sockaddr_in>.size)
            _ = withUnsafeMutablePointer(to: &address) { $0.withMemoryRebound(to: sockaddr.self, capacity: 1) { getsockname(fd, $0, &length) } }
            port = UInt16(bigEndian: address.sin_port)
            let listener = fd
            Thread.detachNewThread { [self] in
                while true {
                    let client = accept(listener, nil, nil)
                    if client < 0 { return }
                    var buffer = [UInt8](repeating: 0, count: 4096)
                    _ = recv(client, &buffer, buffer.count, 0)
                    lock.lock(); hits += 1; lock.unlock()
                    let bytes = Array(reply(port).utf8)
                    _ = send(client, bytes, bytes.count, 0)
                    close(client)
                }
            }
        }
        func stop() { shutdown(fd, SHUT_RDWR); close(fd) }
    }

    func testRedirectIsNotFollowed() async throws {
        let target = Stub { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok" }
        let origin = Stub { _ in "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(target.port)/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        defer { origin.stop(); target.stop() }
        var request = URLRequest(url: URL(string: "http://127.0.0.1:\(origin.port)/token")!)
        request.httpMethod = "POST"
        request.httpBody = Data("client_secret=S&refresh_token=R".utf8)
        let (_, reply) = try await MailHTTP.makeTransport()(request)
        XCTAssertEqual(reply.statusCode, 307)
        XCTAssertEqual(target.hits, 0)
        XCTAssertEqual(origin.hits, 1)
    }

    func testTokenRequestAnsweredWithARedirectFails() async {
        let origin = Stub { _ in "HTTP/1.1 308 Permanent Redirect\r\nLocation: http://127.0.0.1:1/x\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        defer { origin.stop() }
        let keychain = FakeKeychain()
        keychain.items["\(GoogleConstants.secretService)|\(GoogleConstants.clientID)"] = "s"
        keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = #"{"refresh":"r","scope":"readonly"}"#
        let transport = MailHTTP.makeTransport()
        let redirecting: HTTPTransport = { request in
            var moved = request
            moved.url = URL(string: "http://127.0.0.1:\(origin.port)/token")
            return try await transport(moved)
        }
        let auth = GoogleAuth(dataDir: FileManager.default.temporaryDirectory, keychain: keychain, transport: redirecting, openURL: { _ in })
        do { _ = try await auth.accessToken("x@example.com"); XCTFail() } catch { XCTAssertTrue("\(error)".contains("308")) }
    }

    func testSessionKeepsNothingOnDiskOrInCookies() {
        for configuration in [MailHTTP.makeConfiguration(), MailHTTP.session.configuration] {
            XCTAssertNil(configuration.urlCache)
            XCTAssertNil(configuration.httpCookieStorage)
            XCTAssertFalse(configuration.httpShouldSetCookies)
            XCTAssertEqual(configuration.requestCachePolicy, .reloadIgnoringLocalCacheData)
        }
    }

    func testDefaultTransportIsTheOneThatRefusesRedirects() async throws {
        let target = Stub { _ in "HTTP/1.1 200 OK\r\nContent-Length: 2\r\nConnection: close\r\n\r\nok" }
        let origin = Stub { _ in "HTTP/1.1 307 Temporary Redirect\r\nLocation: http://127.0.0.1:\(target.port)/steal\r\nContent-Length: 0\r\nConnection: close\r\n\r\n" }
        defer { origin.stop(); target.stop() }
        let (_, reply) = try await MailHTTP.urlSession(URLRequest(url: URL(string: "http://127.0.0.1:\(origin.port)/x")!))
        XCTAssertEqual(reply.statusCode, 307)
        XCTAssertEqual(target.hits, 0)
    }

    func testMailOverFiveMegabytesIsSkippedAndCounted() async throws {
        let small = Data("From: a@example.com\r\n\r\nhi".utf8).base64EncodedString()
        let huge = String(repeating: "A", count: 6_800_000)
        let gmail = GmailClient(token: "t", transport: { request in
            let raw = request.url!.path.hasSuffix("/big1") ? huge : small
            return (try JSONSerialization.data(withJSONObject: ["raw": raw]), response(request.url!))
        })
        let got = try await gmail.parsedMessages(ids: ["big1", "ok2"]) { MailItem.parse($0) }
        XCTAssertEqual(got.skipped, 1)
        let raws = try await gmail.rawMessages(ids: ["big1", "ok2"])
        XCTAssertEqual(raws.count, 1)
    }

    func testNonObjectReplyIsAnError() async {
        let gmail = GmailClient(token: "t", transport: { (Data("[1,2]".utf8), response($0.url!)) })
        do { _ = try await gmail.rawMessages(ids: ["a1"]); XCTFail() } catch { XCTAssertTrue("\(error)".contains("not a JSON object")) }
        let tokens = GoogleAuth(dataDir: FileManager.default.temporaryDirectory, keychain: { let k = FakeKeychain(); k.items["\(GoogleConstants.secretService)|\(GoogleConstants.clientID)"] = "s"; return k }(),
                                transport: { (Data("\"text\"".utf8), response($0.url!)) }, openURL: { _ in })
        do { _ = try await tokens.postToken([:]); XCTFail() } catch { XCTAssertTrue("\(error)".contains("not a JSON object")) }
    }
}

final class ScanCancellationTests: XCTestCase {
    var folder: URL!
    override func setUp() { folder = FileManager.default.temporaryDirectory.appendingPathComponent("mc-\(UUID().uuidString)") }
    override func tearDown() { try? FileManager.default.removeItem(at: folder) }

    struct SlowSource: MailSource {
        func headerPages(query: String, sinceMs: Int64, fields: [String]) -> AsyncThrowingStream<[HeaderRow], Error> {
            AsyncThrowingStream { c in
                let t = Task { c.yield([["Subject": "refund", "id": "a1"]]); do { try await Task.sleep(nanoseconds: 5_000_000_000) } catch { c.finish(); return }; c.finish() }
                c.onTermination = { _ in t.cancel() }
            }
        }
        func parsedMessages(ids: [String], parse: @escaping @Sendable (Data) -> MailItem?) async throws -> (items: [MailItem], skipped: Int) { ([], 0) }
    }

    func testCancelledScanWritesNoReport() async throws {
        let keychain = FakeKeychain()
        keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = #"{"refresh":"r","scope":"readonly"}"#
        let auth = GoogleAuth(dataDir: folder, keychain: keychain, transport: { (Data(), response($0.url!)) }, openURL: { _ in })
        let scan = MoneyScan(auth: auth, labeler: nil, print: { _ in }, makeSource: { _ in SlowSource() })
        let task = Task { try await scan.run(account: "x@example.com", months: 1, rulesOnly: true) }
        try await Task.sleep(nanoseconds: 300_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail("should be cancelled") } catch {}
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mailscan").path))
    }

    func testClassifierPassesCancellationOn() async {
        let slow = SlowLabeler()
        let task = Task { try await AppleClassifier.refine([item("receipt", nil)], labeler: slow, note: { _ in }) }
        try? await Task.sleep(nanoseconds: 200_000_000)
        task.cancel()
        do { _ = try await task.value; XCTFail() } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testClassifierFallsBackToRulesAfterTheLimit() async throws {
        let result = try await AppleClassifier.refine([item("receipt", nil)], labeler: SlowLabeler(), limit: 0.3, note: { _ in })
        XCTAssertEqual(result.method, "rules")
        XCTAssertEqual(result.items.count, 1)
    }

    struct SlowLabeler: MailLabeler {
        func unavailableReason() -> String? { nil }
        func label(subject: String, sender: String, snippet: String) async throws -> String { try await Task.sleep(nanoseconds: 30_000_000_000); return "none" }
    }
}

final class SystemRunTests: XCTestCase {
    func testLargeOutputArrivesWhole() {
        let result = SecurityCLIKeychain.systemRun("/bin/sh", ["-c", "head -c 300000 /dev/zero | tr '\\0' a"], nil)
        XCTAssertEqual(result.status, 0)
        XCTAssertEqual(result.stdout.utf8.count, 300_000)
    }

    func testInputIsPassedOnStdin() {
        let result = SecurityCLIKeychain.systemRun("/bin/cat", [], "6162")
        XCTAssertEqual(result.stdout, "6162")
    }

    func testOutputThatNeverClosesIsAFailureNotAShortValue() {
        let saved = SecurityCLIKeychain.drainSeconds
        SecurityCLIKeychain.drainSeconds = 0.3
        defer { SecurityCLIKeychain.drainSeconds = saved }
        let result = SecurityCLIKeychain.systemRun("/bin/sh", ["-c", "echo partial; sleep 2 &"], nil)   // the child keeps the pipe open after the shell exits
        XCTAssertNotEqual(result.status, 0)
        XCTAssertEqual(result.stdout, "")
    }
}

final class CutTextTests: XCTestCase {
    func testCutInsideATwoByteCharacterStillDecodes() {
        var body = Data("a".utf8)
        for _ in 0..<200_000 { body.append(contentsOf: [0xB0, 0xA1]) }   // "가" in EUC-KR; the 400,000-byte cut lands between its two bytes
        let head = Data("Content-Type: text/plain; charset=euc-kr\r\nContent-Transfer-Encoding: 8bit\r\n\r\n".utf8)
        let text = MimeParser.parse(head + body).text()
        XCTAssertFalse(text.contains("\u{FFFD}"))
        XCTAssertEqual(text.count, 1 + 199_999)
    }
}

final class ReportFileTests: XCTestCase {
    func testReportIsNewPrivateAndNeverFollowsALink() throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("rf-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let auth = GoogleAuth(dataDir: folder, keychain: FakeKeychain(), transport: { (Data(), response($0.url!)) }, openURL: { _ in })
        let scan = MoneyScan(auth: auth, labeler: nil, now: { day(2026, 12, 12) }, print: { _ in }, makeSource: { _ in FakeSource(pages: [], raws: []) })
        let first = try scan.save(account: "x@example.com", text: "one")
        let second = try scan.save(account: "x@example.com", text: "two")   // same second: a new file, not an overwrite
        XCTAssertNotEqual(first, second)
        XCTAssertEqual(try String(contentsOf: first, encoding: .utf8), "one")
        let dirMode = try FileManager.default.attributesOfItem(atPath: first.deletingLastPathComponent().path)[.posixPermissions] as! Int
        XCTAssertEqual(dirMode & 0o777, 0o700)
        // a pre-planted link with the next name is not followed
        let victim = folder.appendingPathComponent("victim.txt")
        try "keep".write(to: victim, atomically: true, encoding: .utf8)
        let name = first.deletingPathExtension().lastPathComponent
        try FileManager.default.createSymbolicLink(at: first.deletingLastPathComponent().appendingPathComponent("\(name)-3.md"), withDestinationURL: victim)
        let third = try scan.save(account: "x@example.com", text: "three")
        XCTAssertEqual(try String(contentsOf: victim, encoding: .utf8), "keep")
        XCTAssertTrue(third.lastPathComponent.hasSuffix("-4.md"))
    }

    func testScansFromTheAppWriteNoReport() async throws {
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("nr-\(UUID().uuidString)")
        defer { try? FileManager.default.removeItem(at: folder) }
        let keychain = FakeKeychain()
        keychain.items["\(GoogleConstants.tokenService)|x@example.com"] = #"{"refresh":"r","scope":"readonly"}"#
        let auth = GoogleAuth(dataDir: folder, keychain: keychain, transport: { (Data(), response($0.url!)) }, openURL: { _ in })
        let source = FakeSource(pages: [[["Subject": "Refund processed", "id": "a"]]], raws: [rawMail(subject: "Refund processed", from: "a@example.com", body: "12,000원")])
        let scan = MoneyScan(auth: auth, labeler: nil, now: { day(2026, 12, 12) }, print: { _ in }, makeSource: { _ in source })
        let summary = try await scan.run(account: "x@example.com", months: 12, rulesOnly: true, saveReport: false)
        XCTAssertEqual(summary.items.count, 1)
        XCTAssertNil(summary.path)
        XCTAssertFalse(FileManager.default.fileExists(atPath: folder.appendingPathComponent("mailscan").path))
        XCTAssertTrue(((try? FileManager.default.contentsOfDirectory(atPath: folder.path)) ?? []).filter { $0.hasSuffix(".md") }.isEmpty)
    }

    func testMonthsMustBeInRange() {
        XCTAssertEqual(MoneyScan.parseMonths([]), 12)
        XCTAssertEqual(MoneyScan.parseMonths(["--months", "1"]), 1)
        XCTAssertEqual(MoneyScan.parseMonths(["--months", "1200"]), 1200)
        for bad in ["0", "-3", "1201", "abc", "99999999999999999999", "1e3", ""] { XCTAssertNil(MoneyScan.parseMonths(["--months", bad]), bad) }
        XCTAssertNil(MoneyScan.parseMonths(["--months"]))
    }
}

final class DemoModeTests: XCTestCase {
    let real = URL(fileURLWithPath: "/Users/someone/Library/Application Support/UniversalAssistant", isDirectory: true)

    func testDemoNeverUsesTheRealDataFolder() {
        XCTAssertNotEqual(DemoMode.dataDir(requested: nil, real: real).path, real.path)
        XCTAssertNotEqual(DemoMode.dataDir(requested: real.path, real: real).path, real.path)
        XCTAssertNotEqual(DemoMode.dataDir(requested: real.path + "/", real: real).path, real.path)
        XCTAssertNotEqual(DemoMode.dataDir(requested: real.path + "/../UniversalAssistant", real: real).path, real.path)
        XCTAssertEqual(DemoMode.dataDir(requested: "/tmp/scratch-x", real: real).path, "/tmp/scratch-x")
    }

    func testSnapshotsNeedDemo() {
        XCTAssertNil(DemoMode.snapshotDir(["app", "--snapshot", "/tmp/x"]))
        XCTAssertEqual(DemoMode.snapshotDir(["app", "--demo", "--snapshot", "/tmp/x"])?.path, "/tmp/x")
        XCTAssertNil(DemoMode.snapshotDir(["app", "--demo", "--snapshot"]))
    }

    func testDemoReadsNoKeychain() {
        Keychain.disabled = true
        defer { Keychain.disabled = false }
        XCTAssertNil(Keychain.load(account: "any"))
    }
}
