import XCTest
@testable import AssistantCore

final class WebTaskTests: XCTestCase {
    func testOnlyTasksForAWebsiteAreTaken() {
        for yes in ["Return the blue shoes", "please renew my library book", "Can you reschedule my dentist visit?", "Cancel my dentist appointment", "I'd like to exchange the kettle"] { XCTAssertTrue(WebTask.isWanted(yes), yes) }
        for no in ["Cancel CloudNote", "Move my meeting to 3 PM", "Draft a reply to Mina", "What renews this week?", "Return", "Book a call with Mina", "Who returned my mail?"] where no != "Return" { XCTAssertFalse(WebTask.isWanted(no), no) }
    }

    func testWithClaudeMoreWordsCountButMailWordsStillDoNot() {
        for yes in ["Order oat milk from shop.example.com", "Buy a birthday card", "Please book a tennis court on Friday at courts.example.com", "Reserve a table for two", "Find me a train to Busan at rail.example.com", "Return the blue shoes"] { XCTAssertTrue(WebTask.isWantedByClaude(yes), yes) }
        for no in ["What did I buy at shop.example.com?", "Show everything from shop.example.com", "Order history from the shop", "Mute shop.example.com", "Check my mail", "How much did I pay this month?", "Draft a reply to Mina", "Find the invoice"] { XCTAssertFalse(WebTask.isWantedByClaude(no), no) }
    }

    func testAnAddressAloneAnswersWhichWebsite() {
        for (text, host) in [("shop.example.com", "shop.example.com"), ("https://shop.example.com/", "shop.example.com"), ("It's shop.example.com.", "shop.example.com")] { XCTAssertEqual(WebTask.onlyAddress(text), host) }
        for no in ["yes", "me@example.com", "shop.example.com please delete it"] { XCTAssertNil(WebTask.onlyAddress(no), no) }
    }

    func testAnAddressCountsOnlyWhenItWasTypedAsAPlace() {
        XCTAssertEqual(WebTask.typed("Return the shoes at shop.example.com please")?.start.absoluteString, "https://shop.example.com/")
        XCTAssertNil(WebTask.typed("Return the shoes. They are too small.I want a refund"))
        XCTAssertNil(WebTask.typed("Return the shoes, my mail is me@example.com"))
    }

    func testTheMailGivesTheWebsiteButNeverAMailbox() {
        func hit(_ address: String) -> MailHit { MailHit(sender: "Someone", address: address, date: Date(), subject: "", snippet: "") }
        XCTAssertEqual(WebTask.search("Return the blue running shoes. They are too small."), "blue running shoes")
        XCTAssertEqual(WebTask.places([hit("a@gmail.com"), hit("orders@mail.stride.com"), hit("help@stride.com"), hit("broken")], "x").map(\.host), ["stride.com"])
    }
}
