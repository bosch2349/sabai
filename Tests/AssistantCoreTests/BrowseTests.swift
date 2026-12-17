import XCTest
@testable import AssistantCore

final class BrowseTests: XCTestCase {
    private func item(_ i: Int, _ kind: String, _ label: String, href: String = "", value: String = "", options: [String] = []) -> BrowsePage.Item {
        .init(index: i, kind: kind, label: label, near: "", href: href, value: value, options: options)
    }
    private func page(_ items: [BrowsePage.Item], url: String = "https://shop.test/a", secret: Bool = false, captcha: Bool = false) -> BrowsePage {
        .init(url: url, title: "Shop", heading: "", text: "", secret: secret, captcha: captcha, lang: "en", items: items)
    }

    func testPayingAndDeletingAreNeverPressed() {
        for (kind, label) in [("button", "Pay now"), ("submit", "Place your order"), ("button", "Delete account"), ("link", "Buy again"), ("submit", "CHECK-OUT"), ("choice", "Upgrade to Pro")] {
            let reply = BrowseRules.judge(.init(.press, item: 0), page([item(0, kind, label, href: "https://shop.test/x")]))
            XCTAssertEqual(reply.act, "stop", label)
        }
    }

    private func shop(_ label: String, _ text: String, kind: String = "submit", href: String = "", done: [String] = []) -> BrowseReply {
        var now = page([item(0, kind, label, href: href)]); now.text = text
        return BrowseRules.judge(.init(.press, item: 0), now, done: done, mayPay: true)
    }

    func testPayingAsksWithTheAmountOfThePage() {
        let reply = shop("Place your order", "Subtotal $40.00\nShipping $5.00\nOrder total\n$45.00")
        XCTAssertTrue(reply.approve)
        XCTAssertEqual(reply.say, "This costs money. Shall I press \"Place your order\"?")
        XCTAssertEqual(reply.filled, ["The page says: Order total $45.00"])
        XCTAssertEqual(shop("결제하기", "총 결제금액 12,000원").filled, ["The page says: 총 결제금액 12,000원"])
        XCTAssertEqual(shop("Pay $9.99", "").filled, ["The page says: Pay $9.99", "I see no total on the page, only the price on the button."])
        XCTAssertTrue(shop("Pay now", "Total $5\nSubscribe to our letter").filled.contains("This may repeat: Subscribe to our letter"))
    }

    func testPayingWithoutAnAmountOrTwiceIsTheUsers() {
        XCTAssertEqual(shop("Pay now", "Thank you for shopping").act, "stop")
        XCTAssertEqual(shop("Pay now", "Subtotal $40.00\nYou save $3").act, "stop")
        XCTAssertEqual(shop("Pay now", "Total $40.00", done: [BrowseRules.paid + "\"Place your order\""]).act, "stop")
        XCTAssertEqual(shop("Checkout", "Total $40.00", kind: "link", href: "https://pay.evil.test/").act, "stop")
        XCTAssertTrue(shop("Proceed to checkout", "Your cart").approve)
    }

    func testNotEvenAYesIsEnoughForThese() {
        for label in ["Delete account", "Transfer $50", "Donate $5", "Pay later", "Start free trial", "Subscribe and pay", "Trade now", "Place bid", "Sign out", "Deposit", "송금하기", "구독하기"] {
            XCTAssertEqual(shop(label, "Total $50.00").act, "stop", label)
        }
    }

    func testSubmittingAndUnknownButtonsAskFirstAndShowWhatIsFilledIn() {
        let filled = [item(1, "select", "Reason", value: "Too small"), item(2, "choice", "Refund to card", value: "chosen"), item(3, "choice", "Store credit")]
        for (kind, label) in [("submit", "Continue"), ("button", "Confirm return"), ("button", "Zap"), ("link", "Cancel order")] {
            let reply = BrowseRules.judge(.init(.press, item: 0), page([item(0, kind, label, href: "https://shop.test/x")] + filled))
            XCTAssertTrue(reply.approve, label)
            XCTAssertEqual(reply.filled, ["Reason: Too small", "Refund to card"], label)
        }
        XCTAssertFalse(BrowseRules.judge(.init(.press, item: 0), page([item(0, "button", "View details")])).approve)
        XCTAssertFalse(BrowseRules.judge(.init(.press, item: 0), page([item(0, "link", "Your orders", href: "https://shop.test/orders")])).approve)
    }

    func testOtherSitesAndScriptLinksStop() {
        for href in ["https://evil.test/", "javascript:alert(1)", "mailto:a@shop.test"] {
            XCTAssertEqual(BrowseRules.judge(.init(.press, item: 0), page([item(0, "link", "Next", href: href)])).act, "stop", href)
        }
    }

    func testPasswordsCardsCaptchasAndPlainHttpAreTheUsers() {
        XCTAssertNotNil(BrowseRules.handsOff(page([], secret: true)))
        XCTAssertNotNil(BrowseRules.handsOff(page([], captcha: true)))
        XCTAssertNotNil(BrowseRules.handsOff(page([], url: "http://shop.test/")))
        XCTAssertNil(BrowseRules.handsOff(page([])))
    }

    func testOnlyRealItemsAndRealOptionsAreUsed() {
        let list = page([item(0, "select", "Reason", options: ["Too small"])])
        XCTAssertEqual(BrowseRules.judge(.init(.press, item: 9), list).act, "stop")
        XCTAssertEqual(BrowseRules.judge(.init(.fill, item: 0, text: "Broken"), list).act, "stop")
        XCTAssertEqual(BrowseRules.judge(.init(.fill, item: 0, text: "Too small"), list).text, "Too small")
    }

    func testTheAIOnlySeesStepsThatAreAllowed() {
        let words = Browser.choices(page([item(0, "button", "Buy now"), item(1, "link", "Partner", href: "https://evil.test/"), item(2, "link", "Your orders", href: "https://shop.test/orders"),
                                          item(3, "select", "Reason", options: ["Too small"]), item(4, "button", "Delete account")])).map(\.words)
        XCTAssertEqual(words, ["Press: Your orders", "For Reason choose: Too small", Browser.finished, Browser.lost])
    }

    func testASentFormIsNotSentAgain() {
        var search = item(0, "text", "Search"), link = item(1, "link", "Start a return", href: "https://shop.test/r"); link.main = true
        XCTAssertTrue(Browser.isOver(page([search, link])))
        search.main = true
        XCTAssertFalse(Browser.isOver(page([search, link])))
    }

    func testSendingWaitsForRequiredBoxes() {
        var box = item(0, "text", "Number"); box.missing = true
        XCTAssertEqual(Browser.choices(page([box, item(1, "submit", "Send")])).map(\.words), ["Write in: Number", Browser.finished, Browser.lost])
        box.missing = false; box.value = "4471"
        XCTAssertEqual(Browser.choices(page([box, item(1, "submit", "Send")]), done: ["Filled in \"Number\": 4471"]).map(\.words), ["Press: Send", Browser.finished, Browser.lost])
    }

    func testAFormThatWasBegunIsFinishedFirst() {
        var number = item(0, "text", "Number", value: "4471"), topic = item(1, "select", "Topic", options: ["Lost"]); number.main = true; topic.missing = true
        XCTAssertEqual(Browser.choices(page([number, topic, item(2, "link", "Jobs", href: "https://shop.test/jobs")]), done: ["Filled in \"Number\": 4471"]).map(\.words), ["For Topic choose: Lost", Browser.finished, Browser.lost])
    }

    func testTheUsersOwnWordsPickTheOptionWhenTheyAreClear() {
        let ways = ["Back to my card", "Store credit"]
        XCTAssertEqual(Browser.named(ways, in: "Refund to my card please"), ["Back to my card"])
        XCTAssertEqual(Browser.named(ways, in: "Give me store credit."), ["Store credit"])
        XCTAssertEqual(Browser.named(ways, in: "Not store credit, my card"), ways)
        XCTAssertEqual(Browser.named(ways, in: "Return the shoes"), ways)
    }

    private struct Echo: BrowseBrain {
        let step: String, text: String
        func choose(_ prompt: String, among choices: [String]) async throws -> String { step }
        func write(_ prompt: String) async throws -> String { text }
    }

    func testAShortBoxTakesOnlyTheUsersOwnWords() async {
        let now = page([item(0, "text", "Phone", value: "555-0100")])
        func reply(_ text: String) async -> BrowseReply { await Browser(Echo(step: "Change: Phone, now 555-0100", text: text)).next(.init(task: "Change my phone to 555-0142", page: now, done: [], submitted: false)) }
        let right = await reply("Phone: 555-0142"), madeUp = await reply("555-9999")
        XCTAssertEqual(right.text, "555-0142")
        XCTAssertEqual(madeUp.act, "stop")
    }

    func testTheWindowAndTheExtensionUseTheSameScript() throws {
        let file = URL(fileURLWithPath: #filePath).deletingLastPathComponent().appendingPathComponent("../../chrome-extension/page.js")
        XCTAssertEqual(try String(contentsOf: file, encoding: .utf8).trimmingCharacters(in: .whitespacesAndNewlines), BrowseScript.page.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    func testAnAnswerTheUserGaveIsChosenBeforeSending() {
        func way(_ index: Int, _ label: String) -> BrowsePage.Item { var i = item(index, "choice", label); i.group = "how"; return i }
        let now = page([way(0, "Back to my card"), way(1, "Store credit"), item(2, "submit", "Submit return")])
        XCTAssertEqual(Browser.choices(now, task: "Return the shoes, money back on my card").map(\.words).first, "Choose: Back to my card")
        XCTAssertFalse(Browser.choices(now, task: "Return the shoes, money back on my card").map(\.words).contains("Press: Submit return"))
        XCTAssertTrue(Browser.choices(now, task: "Return the shoes").map(\.words).contains("Press: Submit return"))
        XCTAssertEqual(BrowseRules.judge(.init(.press, item: 2), now).filled, ["Nothing chosen: Back to my card / Store credit"])
    }
}
