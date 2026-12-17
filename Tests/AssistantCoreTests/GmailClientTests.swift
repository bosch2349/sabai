import XCTest
@testable import AssistantCore

final class GmailClientTests: XCTestCase {
    let fields = ["From", "Subject", "Date"]

    func message(_ id: String, _ ms: Int, _ subject: String) -> [String: Any] {
        ["id": id, "internalDate": String(ms),
         "payload": ["headers": [["name": "subject", "value": subject], ["name": "From", "value": "a@example.com"]]]]
    }

    func client(_ requests: RequestLog, sleeps: SleepLog = SleepLog(), handler: @escaping (URL) -> (Int, Any)) -> GmailClient {
        GmailClient(token: "t", transport: { request in
            requests.add(request.url!)
            let (status, json) = handler(request.url!)
            return (try JSONSerialization.data(withJSONObject: json), response(request.url!, status))
        }, sleep: { sleeps.values.append($0) })
    }

    func testHeaderMapIgnoresCaseAndFillsMissing() {
        let got = GmailClient.headerMap(message("1", 0, "hi"), fields: fields)
        XCTAssertEqual(got, ["From": "a@example.com", "Subject": "hi", "Date": ""])
    }

    func testStopsAtFirstPageOlderThanCutoff() async throws {
        let store = ["1": message("1", 300, "new"), "2": message("2", 50, "old"), "3": message("3", 10, "older")]
        let pages: [String?: ([String], String?)] = [nil: (["1", "2"], "p2"), "p2": (["3"], "p3"), "p3": (["never"], nil)]
        let log = RequestLog()
        let gmail = client(log) { url in
            let path = url.path.replacingOccurrences(of: "/gmail/v1/users/me/", with: "")
            if path == "messages" {
                let token = MailHTTP.parseQuery(url.query ?? "")["pageToken"]
                let (ids, next) = pages[token]!
                return (200, ["messages": ids.map { ["id": $0] }, "nextPageToken": next as Any])
            }
            return (200, store[String(path.dropFirst("messages/".count))]!)
        }
        var subjects: [String] = []
        for try await page in gmail.headerPages(query: "x", sinceMs: 100, fields: fields) { subjects += page.map { $0["Subject"]! } }
        XCTAssertEqual(subjects, ["new"])
        XCTAssertFalse(log.urls.contains { $0.path.hasSuffix("messages/never") })
    }

    func testRawMessagesDecodeBase64URL() async throws {
        let raw = Data("From: a@example.com\r\n\r\nhi ??>>".utf8)
        let encoded = raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")
        let gmail = client(RequestLog()) { _ in (200, ["raw": encoded]) }
        let got = try await gmail.rawMessages(ids: ["a1", "b2"])
        XCTAssertEqual(got, [raw, raw])
    }

    func testRetryRules() {
        func body(_ reason: String) -> Data { try! JSONSerialization.data(withJSONObject: ["error": ["errors": [["reason": reason]]]]) }
        XCTAssertTrue(GmailClient.retryable(status: 403, body: body("rateLimitExceeded")))
        XCTAssertTrue(GmailClient.retryable(status: 403, body: body("userRateLimitExceeded")))
        XCTAssertFalse(GmailClient.retryable(status: 403, body: body("insufficientPermissions")))
        for status in [429, 500, 503] { XCTAssertTrue(GmailClient.retryable(status: status, body: Data())) }
        XCTAssertFalse(GmailClient.retryable(status: 404, body: Data()))
        XCTAssertFalse(GmailClient.retryable(status: 403, body: Data("not json".utf8)))
    }

    func testBackoffDoublesAndStopsAfterSevenTries() async {
        let log = RequestLog(), sleeps = SleepLog()
        let gmail = client(log, sleeps: sleeps) { _ in (503, [:]) }
        do { _ = try await gmail.rawMessages(ids: ["a1"]); XCTFail() } catch { XCTAssertTrue("\(error)".contains("503")) }
        XCTAssertEqual(log.urls.count, 7)
        XCTAssertEqual(sleeps.values, [1, 2, 4, 8, 16, 30])   // capped at 30 s, no sleep after the last try
    }

    func testPermissionErrorIsNotRetried() async {
        let log = RequestLog()
        let gmail = client(log) { _ in (403, ["error": ["errors": [["reason": "insufficientPermissions"]]]]) }
        do { _ = try await gmail.rawMessages(ids: ["a1"]); XCTFail() } catch {}
        XCTAssertEqual(log.urls.count, 1)
    }

    func testIdsAreValidatedBeforeTheyReachAUrl() async {
        let log = RequestLog()
        let gmail = client(log) { _ in (200, ["raw": ""]) }
        for bad in ["../profile", "a/b", "a?x=1", "", "a b", "a%2f"] {
            do { _ = try await gmail.rawMessages(ids: [bad]); XCTFail(bad) } catch {}
        }
        XCTAssertTrue(log.urls.isEmpty)
    }

    func testRequestsAreBoundedToSixAtOnce() async throws {
        let counter = ConcurrencyCounter()
        let gmail = GmailClient(token: "t", transport: { request in
            await counter.enter(); defer { Task { await counter.leave() } }
            try await Task.sleep(nanoseconds: 20_000_000)
            return (try JSONSerialization.data(withJSONObject: ["raw": ""]), response(request.url!))
        })
        _ = try await gmail.rawMessages(ids: (0..<24).map { "id\($0)" })
        let peak = await counter.peak
        XCTAssertLessThanOrEqual(peak, 6)
        XCTAssertGreaterThan(peak, 1)
    }

    func testThrottleSpacesRequests() async {
        let throttle = Throttle(perSecond: 40)
        var delays: [Double] = []
        for _ in 0..<4 { delays.append(await throttle.reserve(now: 100)) }
        XCTAssertEqual(delays, [0, 0.025, 0.05, 0.075].map { $0 }, accuracy: 1e-9)
    }

    func testCancellationStopsTheWalk() async {
        let gmail = GmailClient(token: "t", transport: { _ in try await Task.sleep(nanoseconds: 5_000_000_000); throw CancellationError() })
        let task = Task { () -> Int in
            var pages = 0
            for try await _ in gmail.headerPages(query: "x", sinceMs: 0, fields: ["Subject"]) { pages += 1 }
            return pages
        }
        try? await Task.sleep(nanoseconds: 50_000_000)
        task.cancel()
        let start = Date()
        _ = try? await task.value
        XCTAssertLessThan(Date().timeIntervalSince(start), 2)
    }
}

final class RequestLog {
    private let lock = NSLock()
    private var stored: [URL] = []
    var urls: [URL] { get { lock.lock(); defer { lock.unlock() }; return stored } set { lock.lock(); stored = newValue; lock.unlock() } }
    func add(_ url: URL) { lock.lock(); stored.append(url); lock.unlock() }
}
final class SleepLog { var values: [Double] = [] }
actor ConcurrencyCounter {
    var current = 0, peak = 0
    func enter() { current += 1; peak = max(peak, current) }
    func leave() { current -= 1 }
}

func XCTAssertEqual(_ a: [Double], _ b: [Double], accuracy: Double, file: StaticString = #filePath, line: UInt = #line) {
    XCTAssertEqual(a.count, b.count, file: file, line: line)
    for (x, y) in zip(a, b) { XCTAssertEqual(x, y, accuracy: accuracy, file: file, line: line) }
}

final class QuickScanTests: XCTestCase {
    /// The scan must never list the whole mailbox: Gmail picks the mails.
    func testTheScanAsksGmailOnlyForPaymentMail() async throws {
        let log = RequestLog()
        let gmail = GmailClient(token: "t", transport: { request in
            log.add(request.url!)
            return (Data("{}".utf8), response(request.url!, 200))
        })
        for try await _ in gmail.headerPages(query: MailRules.gmailQuery, sinceMs: 5000, fields: ["Subject"]) {}
        let asked = try XCTUnwrap(MailHTTP.parseQuery(log.urls[0].query ?? "")["q"])
        XCTAssertTrue(asked.hasPrefix("after:5 {category:purchases subject:trial"), asked)
        XCTAssertTrue(asked.hasSuffix("청구서}"), asked)
        XCTAssertEqual(log.urls.count, 1)
    }
}
