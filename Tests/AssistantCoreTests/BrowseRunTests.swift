import XCTest
@testable import AssistantCore

@MainActor
final class BrowseRunTests: XCTestCase {
    /// Presses the first step that has one of the words, so no real AI is needed.
    private struct Script: BrowseBrain {
        let words: [String]
        func choose(_ prompt: String, among choices: [String]) async throws -> String { words.lazy.compactMap { w in choices.first { $0.contains(w) } }.first ?? choices.last! }
        func write(_ prompt: String) async throws -> String { "" }
    }
    private let path = ["Submit return", "Too small", "Back to my card", "Return this item", "Press: Your orders"]

    private func run(_ words: [String], _ pages: [String: String] = DemoShop.pages) throws -> BrowseRun {
        let run = try XCTUnwrap(BrowseRun(task: "Return the blue running shoes, they are too small, back to my card", start: URL(string: "https://strideshop.example.com/")!, brain: Script(words: words), demoPages: pages, tick: 50_000_000))
        run.tooSoon = 0; run.begin()
        return run
    }
    private func wait(_ run: BrowseRun, _ done: (BrowseRun.State) -> Bool) async {
        for _ in 0..<150 where !done(run.state) { try? await Task.sleep(nanoseconds: 100_000_000) }
    }
    /// "Return this item" is asked about too; this stops at the question that sends something.
    private func untilSubmit(_ run: BrowseRun) async {
        await wait(run) {
            guard case .asking(let reply) = $0 else { return false }
            if reply.say.contains("Submit") { return true }
            run.answer(true)
            return false
        }
    }

    func testNothingIsSentBeforeYes() async throws {
        let run = try run(path)
        await untilSubmit(run)
        guard case .asking(let reply) = run.state else { return XCTFail("\(run.state) \(run.steps)") }
        XCTAssertTrue(reply.say.contains("Submit return"))
        XCTAssertEqual(run.webView.url?.path, "/return")
        run.answer(true)
        await wait(run) { if case .finished = $0 { return true }; return false }
        XCTAssertEqual(run.webView.url?.path, "/sent")
        XCTAssertNotNil(run.sentAt)
    }

    func testNoMeansNo() async throws {
        let run = try run(path)
        await untilSubmit(run)
        run.answer(false)
        await wait(run) { $0 == .stopped }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(run.state, .stopped)
        XCTAssertEqual(run.webView.url?.path, "/return")
    }

    func testStopWhileAskingSendsNothing() async throws {
        let run = try run(path)
        await untilSubmit(run)
        run.stop()
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(run.state, .stopped)
        XCTAssertEqual(run.webView.url?.path, "/return")
    }

    func testAPasswordPageIsLeftToTheUser() async throws {
        let run = try run(["Press: Go"], ["/": "<h1>Sign in</h1><input type=password><button>Go</button>"])
        await wait(run) { if case .waiting = $0 { return true }; return false }
        guard case .waiting = run.state else { return XCTFail("\(run.state)") }
        XCTAssertEqual(run.steps, [])
        run.stop()
    }

    func testItWaitsOnAnotherWebsite() async throws {
        let run = try run(["Press: Go"], ["/": "<h1>Hello</h1><a href='https://evil.test/x'>Away</a><script>setTimeout(() => document.querySelector('a').click(), 10)</script>", "/x": "<h1>Hello</h1><button type=button>Go</button>"])
        await wait(run) { if case .waiting = $0 { return true }; return false }
        try await Task.sleep(nanoseconds: 500_000_000)
        XCTAssertEqual(run.host, "evil.test")
        guard case .waiting(let why) = run.state else { return XCTFail("\(run.state)") }
        XCTAssertTrue(why.contains("evil.test"))
        XCTAssertEqual(run.steps, [])
        run.stop()
    }

    func testOnlySecureAddressesAreOpened() {
        XCTAssertNil(BrowseRun(task: "x", start: URL(string: "http://shop.test/")!, brain: Script(words: [])))
        XCTAssertNil(BrowseRun(task: "x", start: URL(string: "file:///etc/hosts")!, brain: Script(words: [])))
    }
}
