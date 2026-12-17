import XCTest
@testable import AssistantCore

@MainActor final class DictationTests: XCTestCase {
    private final class FakeEars: Ears {
        var heard: ((String, Bool) -> Void)?, isOpen = false, error: DictationError?, slow = false
        func open(_ heard: @escaping (String, Bool) -> Void) async throws {
            if let error { throw error }
            if slow { try? await Task.sleep(nanoseconds: 100_000_000) }
            self.heard = heard; isOpen = true
        }
        func close() { isOpen = false }
    }
    private let ears = FakeEars()
    private var draft = ""

    private func settle(_ seconds: Double = 0.05) async { try? await Task.sleep(nanoseconds: UInt64(seconds * 1_000_000_000)) }
    private func listening(_ text: String = "", quiet: Double = 10) async -> Dictation {
        let one = Dictation(ears: ears, quiet: quiet)
        one.press(text) { self.draft = $0 }
        await settle()
        return one
    }

    func testItListensBetweenTwoPressesAndKeepsWhatWasTyped() async {
        let one = await listening("Hello")
        XCTAssertEqual(one.state, .listening)
        ears.heard?("find my", false); ears.heard?("find my refunds", false)
        XCTAssertEqual(draft, "Hello find my refunds")
        one.press(draft) { _ in XCTFail() }
        XCTAssertFalse(ears.isOpen)
        ears.heard?("find my refunds please", true)   // the last words, after the microphone went off
        XCTAssertEqual(draft, "Hello find my refunds please")
        XCTAssertEqual(one.state, .off)
    }

    func testNothingIsWrittenAfterSending() async {
        let one = await listening()
        one.cancel()
        ears.heard?("late words", true)
        XCTAssertEqual(draft, "")
        XCTAssertFalse(ears.isOpen)
    }

    func testTheMicrophoneGoesOffByItselfWhenNobodySpeaks() async {
        let one = await listening(quiet: 0.1)
        XCTAssertTrue(ears.isOpen)
        await settle(0.2)
        XCTAssertFalse(ears.isOpen)
        XCTAssertEqual(one.state, .finishing)
    }

    func testStoppingWhileTheMacAsksForPermissionKeepsItOff() async {
        ears.slow = true
        let one = await listening()
        XCTAssertEqual(one.state, .starting)
        one.press("") { _ in }
        await settle(0.15)
        XCTAssertFalse(ears.isOpen)
        XCTAssertEqual(one.state, .off)
    }

    func testHearingNothingIsSaid() async {
        let one = await listening("Hello")
        ears.heard?("", true)   // the recognizer gave up without a word
        XCTAssertEqual(one.state, .failed(Dictation.nothing))
        XCTAssertFalse(ears.isOpen)
        XCTAssertEqual(draft, "")   // what was typed is not touched
    }

    func testARefusalIsShown() async {
        ears.error = DictationError(text: "no")
        let one = await listening()
        XCTAssertEqual(one.state, .failed("no"))
        XCTAssertFalse(one.isOn)
    }

    func testWordsBeforeAPauseAreKept() {
        var words = Heard()
        XCTAssertEqual(words.add("cancel", ends: false), "cancel")
        XCTAssertEqual(words.add("cancel my gym", ends: true), "cancel my gym")
        XCTAssertEqual(words.add("cancel my gym membership", ends: false), "cancel my gym membership")   // it went on from the start
        XCTAssertEqual(words.add("and", ends: false), "cancel my gym membership and")                    // it began again
        XCTAssertEqual(words.add("and find refunds", ends: true), "cancel my gym membership and find refunds")
        XCTAssertEqual(words.add("", ends: true), "cancel my gym membership and find refunds")
    }
}
