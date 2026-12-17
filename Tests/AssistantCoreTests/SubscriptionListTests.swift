import XCTest
@testable import AssistantCore

private let utc: Calendar = { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }()
private func on(_ y: Int, _ m: Int, _ d: Int) -> Date { utc.date(from: DateComponents(year: y, month: m, day: d, hour: 9))! }
private let today = on(2026, 12, 14)

/// Made-up mails, each group with the answer written next to it. The real wording of store receipts is not copied here: it was not verified.
private func mail(_ from: String, _ name: String, _ subject: String, _ date: Date, _ body: String) -> MailItem {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US_POSIX"); f.timeZone = utc.timeZone; f.dateFormat = "EEE, d MMM yyyy HH:mm:ss Z"
    let raw = "From: \(name) <\(from)>\r\nSubject: \(subject)\r\nDate: \(f.string(from: date))\r\nContent-Type: text/plain; charset=utf-8\r\n\r\n\(body)\r\n"
    return MailItem.parse(Data(raw.utf8))!
}
private func overview(_ mails: [MailItem], now: Date = today) -> MoneyOverview { MoneyOverview(items: mails, now: now, calendar: utc) }
private let apple = "no_reply@email.apple.com", paypal = "service@paypal.com"

final class SubscriptionListTests: XCTestCase {
    private func monthly(_ from: String, _ name: String, _ subject: String, _ body: String, day: Int, months: [Int] = [10, 11, 12]) -> [MailItem] {
        months.map { mail(from, name, subject, on(2026, $0, day), body) }
    }

    func testThreeSubscriptionsFromOneStoreAreThreeRows() {
        let mails = monthly(apple, "Apple", "Your receipt from Apple.", "Total $9.99", day: 2)
            + monthly(apple, "Apple", "Your receipt from Apple.", "Total $4.99", day: 5)
            + monthly(apple, "Apple", "Your receipt from Apple.", "Total $2.99", day: 11)
            + [mail(apple, "Apple", "Your receipt from Apple.", on(2026, 11, 20), "Total $49.99")]   // bought once
        let found = overview(mails).subscriptions
        XCTAssertEqual(found.map(\.mail.amount), ["$2.99", "$4.99", "$9.99"])
        XCTAssertEqual(Set(found.map(\.cadence)), ["Monthly"])
        XCTAssertTrue(found.allSatisfy { $0.mail.store == .appStore })
    }

    func testPayPalIsSplitByWhoWasPaid() {
        let mails = monthly(paypal, "PayPal", "Receipt for your payment to Songbird", "You paid $9.99 USD", day: 3)
            + monthly(paypal, "PayPal", "Receipt for your payment to Filmhouse", "You paid $9.99 USD", day: 9)
        let found = overview(mails).subscriptions
        XCTAssertEqual(found.map(\.mail.service), ["Filmhouse", "Songbird"])
    }

    func testOnlyTheStoresOwnAddressIsAStore() {
        func store(_ from: String) -> BillingStore? { mail(from, "Apple", "Your receipt", today, "$1.99").store }
        XCTAssertEqual(store(apple), .appStore)
        XCTAssertEqual(store("googleplay-noreply@google.com"), .googlePlay)
        for own in ["service@intl.paypal.com", "service@paypal.de", "service@paypal.com.au"] { XCTAssertEqual(store(own), .payPal) }
        for other in ["x@email.apple.com.evil.test", "x@notpaypal.com", "x@paypal.com.evil.test", "payments-noreply@google.com", "news@insideapple.apple.com", "apple@shop.test"] { XCTAssertNil(store(other), other) }
        for s in [BillingStore.appStore, .googlePlay, .payPal] { XCTAssertEqual(s.page.scheme, "https") }
    }

    func testShoppingIsNotASubscription() {
        let shop = [mail("a@shop.test", "Shop", "Your receipt", on(2026, 10, 10), "$23.00"), mail("a@shop.test", "Shop", "Your receipt", on(2026, 11, 9), "$81.00"),
                    mail("a@shop.test", "Shop", "Your receipt", on(2026, 12, 10), "$12.50")]
        XCTAssertEqual(overview(shop).subscriptions, [])
        XCTAssertEqual(overview(monthly("a@news.test", "News", "Your receipt", "$5.00", day: 8)).subscriptions.count, 1)
        let phone = [("$23.00", 10), ("$24.10", 11), ("$25.00", 12)].map { mail("a@plan.test", "Plan", "Your membership renewed", on(2026, $0.1, 8), $0.0) }
        XCTAssertEqual(overview(phone).subscriptions.count, 1)   // it says it is a membership: the price may change
    }

    func testTwoMailsForOnePaymentAreOnePayment() {
        let mails = monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00", day: 6) + monthly("a@plan.test", "Plan", "Your receipt", "$7.00", day: 6)
        XCTAssertEqual(overview(mails).subscriptions.map(\.cadence), ["Monthly"])
    }

    func testStoppedOnesAreLeftOutAndACancelMailIsOnlyShown() {
        let paid = monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00", day: 6)
        let cancelled = mail("a@plan.test", "Plan", "Your membership has been cancelled", on(2026, 12, 8), "Sorry to see you go.")
        XCTAssertEqual(overview(paid + [cancelled]).subscriptions.map(\.line), ["Monthly, but a mail from Dec 8 says it was cancelled."])   // it may be about another plan, or forged: never hidden
        XCTAssertEqual(overview(paid + [cancelled], now: on(2027, 1, 20)).subscriptions, [])   // and no payment came after it
        XCTAssertEqual(overview(paid + [cancelled]).paidWithoutAmount, 0)   // a goodbye is not a payment
        let back = mail("a@plan.test", "Plan", "Your membership renewed", on(2026, 12, 10), "$7.00")
        XCTAssertEqual(overview(paid + [cancelled, back]).subscriptions.first?.cancelledOn, nil)   // came back
        let silent = monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00", day: 6, months: [6, 7, 8])
        XCTAssertEqual(overview(silent).subscriptions, [])
        XCTAssertEqual(overview(silent).ended, 1)
        XCTAssertEqual(overview(monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00", day: 6, months: [9, 10, 11]), now: on(2026, 12, 10)).subscriptions.count, 1)   // a few days late
    }

    func testACancellationTheAICalledAReceiptIsStillNoPayment() {
        var goodbye = mail("a@plan.test", "Plan", "Your membership has been cancelled", today, "")
        goodbye.category = "receipt"
        XCTAssertFalse(goodbye.isPayment)
        XCTAssertTrue(mail("a@plan.test", "Plan", "Your order is complete", today, "").isPayment)
    }

    func testOnlyAFinishedCancellationCounts() {
        func says(_ subject: String) -> Bool { mail("a@b.test", "B", subject, today, "").saysCancelled }
        for yes in ["Your subscription has been canceled", "Subscription cancelled", "Membership cancellation confirmed", "구독 해지가 완료되었습니다", "멤버십이 해지되었습니다"] { XCTAssertTrue(says(yes), yes) }
        for no in ["Your subscription will be cancelled soon", "Your membership renewed. Cancel anytime", "Your subscription was not cancelled", "Your subscription cancellation failed", "Your card was cancelled: update your membership payment",
                   "How cancellation of your subscription works", "구독 해지 방법 안내", "구독이 해지될 예정입니다"] { XCTAssertFalse(says(no), no) }
    }

    func testNextPaymentWrittenInTheMailComesFirst() {
        func next(_ body: String) -> (String, Bool) {
            let s = overview(monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00 " + body, day: 6, months: [10, 11]) + [mail("a@plan.test", "Plan", "Your membership renewed", on(2026, 12, 6), "$7.00 " + body)]).subscriptions[0]
            return (s.next, s.estimated)
        }
        for body in ["Renews Jan 4, 2027.", "Your next payment is on January 4, 2027", "Next billing date: 2027-01-04", "다음 결제일: 2027년 1월 4일"] {
            XCTAssertEqual(next(body).0, "2027-01-04", body); XCTAssertFalse(next(body).1, body)
        }
        for body in ["", "Sent Jan 4, 2027", "Renews Jan 4, 2027. Plan B renews Jan 9, 2027", "It renewed on December 6, 2026", "Renews on 14 January 2027", "Renews January 2027"] {
            XCTAssertEqual(next(body).0, "2027-01-06", body); XCTAssertTrue(next(body).1, body)
        }
    }

    func testEstimatesAtMonthEndLeapDayAndForAYear() {
        func next(_ last: Date, _ cadence: String) -> String { WatchEvents.iso(Subscription.after(last, cadence, utc), utc) }
        XCTAssertEqual(next(on(2027, 1, 31), "Monthly"), "2027-02-28")
        XCTAssertEqual(next(on(2028, 1, 31), "Monthly"), "2028-02-29")
        XCTAssertEqual(next(on(2028, 2, 29), "Yearly"), "2029-02-28")
        XCTAssertEqual(next(on(2026, 12, 29), "Weekly"), "2027-01-05")
        let yearly = [2025, 2026].map { mail("a@plan.test", "Plan", "Your subscription renewed", on($0, 3, 1), "$70.00 Renews March 1, \($0 + 1)") }
        XCTAssertEqual(overview(yearly).subscriptions.first?.next, "2027-03-01")
        XCTAssertEqual(overview(yearly).subscriptions.first?.estimated, false)
    }

    func testAYearlyMailSeenOnceCountsWhenItNamesTheRenewal() {
        let found = overview([mail("a@plan.test", "Plan", "Your subscription renewed", on(2026, 3, 1), "$70.00 Renews March 1, 2027")]).subscriptions
        XCTAssertEqual(found.map(\.cadence), ["Yearly"])
        XCTAssertEqual(overview([mail("a@plan.test", "Plan", "Your subscription renewed", on(2026, 3, 1), "$70.00")]).subscriptions, [])
        XCTAssertEqual(overview([mail("a@scam.test", "Shield", "Your subscription renewal", on(2026, 12, 12), "$399.99, next payment January 12, 2027")]).subscriptions, [])   // one mail from anyone
    }

    func testRowText() {
        let s = overview(monthly(apple, "Apple", "Your receipt from Apple.", "Total $9.99", day: 2)).subscriptions[0]
        XCTAssertEqual(s.line, "Monthly, next payment about Jan 2 (estimate). Paid through the App Store.")
        let d = overview(monthly("a@plan.test", "Plan", "Your membership renewed", "$7.00 Renews Jan 6, 2027", day: 6)).subscriptions[0]
        XCTAssertEqual(d.line, "Monthly, next payment Jan 6, the mail says.")
    }

    @MainActor func testStoreSubscriptionsNeverStartTheAutomaticCancel() {
        let item = monthly(paypal, "PayPal", "Receipt for your payment to Songbird", "You paid $9.99 USD", day: 3)[2]
        XCTAssertNil(MailViewModel.cancelPage(item))
        XCTAssertEqual(item.store?.page.host, "www.paypal.com")
    }
}
