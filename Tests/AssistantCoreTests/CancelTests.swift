import WebKit
import XCTest
@testable import AssistantCore

final class CancelPlanTests: XCTestCase {
    private func page(_ buttons: [String], text: String = "", url: String = "https://www.shop.example/a", signIn: Bool = false) -> CancelPage {
        CancelPage(url: url, text: text, items: buttons.enumerated().map { .init(index: $0, text: $1, href: "") }, signIn: signIn)
    }
    private func plan() -> CancelPlan { CancelPlan(start: URL(string: "https://shop.example/account")!) }
    private func handsOver(_ move: CancelPlan.Move) -> Bool { if case .needsUser = move { return true }; return false }
    private func pressed(_ move: CancelPlan.Move) -> String? { if case .press(let item) = move { return item.text }; return nil }

    func testCancelButtonsAreRecognisedAndDangerousOnesNeverPressed() {
        for yes in ["Cancel subscription", "Cancel my membership", "Cancel your plan", "End membership", "Confirm cancellation", "Continue to cancel", "Yes, cancel", "Cancel anyway",
                    "Turn off auto-renewal", "Cancel trial", "Finish cancellation", "Cancel free trial", "구독 해지", "멤버십 해지하기", "해지하기", "정기결제 취소"] { XCTAssertTrue(CancelPlan.isCancel(yes), yes) }
        for no in ["Cancel", "취소", "Keep subscription", "Don't cancel my subscription", "Don’t cancel my plan", "Delete account", "Cancel order", "Cancel plan change", "Stop cancellation", "Undo cancellation",
                   "Upgrade plan", "Pause subscription instead", "Cancel and get 50% off your plan", "Cancel appointment", "How to cancel your subscription", "회원 탈퇴", "해지 철회", "End membership and delete account",
                   "Cancel subscription and pay $20", "End trial now and start paid plan", "End trial", "End trial and charge my card", "Cancel trial and start membership", "End membership early for $50",
                   "Cancel membership & remove account", "Cancel subscription and erase my data", "Cancel pending subscription", "Cancel your plan update", "Cancel subscription cancellation", "Cancel payment plan", "Cancel Music plan"] { XCTAssertFalse(CancelPlan.isCancel(no), no) }
    }

    func testTheServicesNameMayStandInTheButton() {
        XCTAssertTrue(CancelPlan.isCancel("Cancel CloudNote subscription", name: "CloudNote"))
        XCTAssertFalse(CancelPlan.isCancel("Cancel CloudNote subscription"))
        XCTAssertTrue(CancelPlan.owns("Cloud Note", host: "www.cloud-note.com"))
        for (name, host) in [("Netflix", "billing.attacker.com"), ("Netflix", "netflix.attacker.com"), ("Netflix", "netflix.myshopify.com"), ("Netflix", "netflix-billing.com"),
                             ("Netflix", "netflix.xyz"), ("Netflix", "netflix.co"), ("Netflix", "net-flix.com"), ("Netflix", "n-e-t-f-l-i-x.com")] { XCTAssertFalse(CancelPlan.owns(name, host: host), host) }
        XCTAssertNotEqual(CancelPlan.site("a.github.io"), CancelPlan.site("b.github.io"))
    }

    func testContinueIsNotPressedNextToAPriceOrAnotherDeal() {
        for text in ["Stay and pay half price", "Get 3 months for $1", "Switch to the Basic plan for $4.99", "Pause for 3 months", "Review your order.", "Move to the annual plan", "요금제를 베이직으로 변경합니다", "Renew for another year", "Restart your membership",
                     "Save 50% on your next year", "Get one month on us", "한 달 무료로 더 이용해 보세요", "Change to the Basic plan", "Keep your subscription", "Take a break for 3 months", "Extend your membership", "Terminate your account", "Stay on Basic for ₹199 a month", "Basic: 9,99 € a month", "Basic: CHF 9.90 a month", "Welcome back"] {
            var p = plan()
            _ = p.next(page(["Cancel subscription"]))
            for button in ["Continue", "Next", "Submit"] { XCTAssertTrue(handsOver(p.next(page([button], text: text + (text == "Welcome back" ? "" : "\nWhy are you cancelling?")))), text) }
        }
        for text in ["You will be charged $120 for the remaining months.", "Remaining balance due today: $240", "A cancellation fee of $50 applies, no exceptions", "No refunds. A fee of $10 applies."] {
            var p = plan()
            _ = p.next(page(["Cancel subscription"]))
            XCTAssertEqual(p.next(page(["Confirm cancellation"], text: text)), .needsUser(CancelPlan.fee), text)
        }
        var p = plan()
        XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: "You will be charged $9.99 on January 3."))), "a normal renewal price")
        XCTAssertNotNil(pressed(p.next(page(["Confirm cancellation"], text: "You will not be charged again."))))
    }

    func testTheSitesOwnQuestionIsAnsweredOnlyWhenItIsExactlyThat() {
        for yes in ["Are you sure you want to cancel your subscription?", "Cancel your membership?", "구독을 해지하시겠습니까?"] { XCTAssertTrue(CancelPlan.isCancelQuestion(yes), yes) }
        for no in ["Cancel your trial and start the paid plan now?", "Cancel your subscription? You will be charged $50.", "해지를 취소하시겠습니까?", "Delete your account?", "Cancel your subscription?\nAll data is erased."] { XCTAssertFalse(CancelPlan.isCancelQuestion(no), no) }
    }

    func testNothingIsPressedOnAnotherSiteOrWhileTheUserSignsIn() {
        var p = plan()
        for url in ["https://evil.example/a", "https://shop.example.evil.com/a", "https://accounts.other.example/a"] {
            XCTAssertEqual(p.next(page(["Cancel subscription"], url: url)), .needsUser(CancelPlan.elsewhere(URL(string: url)!.host!, not: "shop.example")), url)
        }
        XCTAssertEqual(p.next(page(["Cancel subscription"], url: "about:blank")), .signIn)
        XCTAssertEqual(p.next(page(["Cancel subscription"], signIn: true)), .signIn)
        var typing = page(["Cancel subscription"]); typing.typing = true
        XCTAssertEqual(p.next(typing), .signIn)
        XCTAssertEqual(p.next(page(["Sign in", "Account"])), .signIn)
        XCTAssertEqual(CancelPlan.site("www.a.co.uk"), "a.co.uk")
        XCTAssertNotEqual(CancelPlan.site("a.co.uk"), CancelPlan.site("b.co.uk"))
    }

    func testAFeeOrSeveralSubscriptionsStopsForTheUser() {
        var p = plan()
        XCTAssertEqual(p.next(page(["Cancel subscription"], text: "An early termination fee of $50 applies.")), .needsUser(CancelPlan.fee))
        XCTAssertEqual(p.next(page(["Continue"], text: "You will be charged a cancellation fee.")), .needsUser(CancelPlan.fee), "nothing is pressed before a cancel button")
        p = plan()
        XCTAssertEqual(p.next(page(["Cancel subscription", "Cancel subscription"])), .needsUser(CancelPlan.several))
        p = plan()
        XCTAssertEqual(pressed(p.next(page(["Cancel subscription"], text: "No cancellation fee."))), "Cancel subscription")
        XCTAssertEqual(p.next(page(["Continue"], text: "A cancellation fee of $10 is added.")), .needsUser(CancelPlan.fee))
    }

    func testAnOfferIsNeverAcceptedByContinue() {
        var p = plan()
        _ = p.next(page(["Cancel subscription"]))
        XCTAssertEqual(p.next(page(["Continue", "Claim"], text: "Get 50% off")), .needsUser(CancelPlan.unsure))
        XCTAssertEqual(pressed(p.next(page(["Continue", "No thanks"], text: "Get 50% off"))), "No thanks")
        XCTAssertEqual(pressed(p.next(page(["Continue"], text: "Why are you leaving?"))), "Continue")
    }

    func testAButtonThatChangesNothingIsPressedOnce() {
        var p = plan()
        XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: "x"))))
        XCTAssertEqual(p.next(page(["Cancel subscription"], text: "x")), .needsUser(CancelPlan.lost))
        for i in 0..<40 { _ = p.next(page(["Cancel subscription"], text: "t\(i)")) }
        XCTAssertNil(pressed(p.next(page(["Cancel subscription"], text: "new"))), "never more than the limit")
    }

    func testCancelledIsSaidOnlyWhenThePageSaysSoAfterwards() {
        var p = plan()
        XCTAssertNotEqual(p.next(page([], text: "Your subscription has been cancelled.")), .done("Your subscription has been cancelled."), "nothing was pressed yet")
        _ = p.next(page(["Cancel subscription"], text: "Your old plan was cancelled."))
        for not in ["Your old plan was cancelled.", "Once your subscription is cancelled you lose access.", "Your subscription will be cancelled.", "Your subscription could not be cancelled.", "Your plan is not yet cancelled.", "Is your plan cancelled?",
                    "Your subscription cannot be cancelled.", "Your subscription can't be cancelled.", "Your subscription was never cancelled.", "No subscription was cancelled.", "Your subscription must be cancelled by phone.",
                    "To have your subscription cancelled, call us.", "Your subscription will not renew unless you click Continue.", "Cancellation is complete after you click the link in our email.", "Your subscription has been cancelled pending email confirmation.", "Your subscription is now cancelled only if you confirm by email.",
                    "Cancellation complete in 2 more steps", "Your previous plan was cancelled when you upgraded to Pro.", "Your trial was cancelled and your paid plan has started.", "Your Family add-on plan was cancelled.",
                    "Your subscription is now cancelled if you press Confirm.", "Cancellation complete once you confirm by email.", "Your Basic plan was cancelled on 3 May 2024.",
                    "Your subscription was cancelled by mistake, so we turned it back on.", "Your subscription has been cancelled.\nTo finish, open the link in our email.", "이전 구독 해지가 완료되었습니다.", "해지를 완료하려면 전화하세요.", "해지 신청을 완료해 주세요."] {
            XCTAssertTrue(handsOver(p.next(page([], text: not))), not)
        }
        XCTAssertNotEqual(p.next(page(["Finish"], text: "Your subscription has been cancelled.")), .done("Your subscription has been cancelled."), "a step is left")
        for yes in ["Your subscription has been cancelled and you can watch until January 3.", "You have successfully cancelled your membership.", "Cancellation confirmed.", "해지가 완료되었습니다.",
                    "Your subscription has been cancelled and will not renew.", "Your membership has been cancelled and ends after January 3.", "Subscription cancelled", "Your subscription is cancelled.", "We've cancelled your subscription.",
                    "해지 신청이 완료되었습니다.", "해지 처리가 완료되었습니다.", "구독이 취소되었습니다."] {
            var other = plan()
            _ = other.next(page(["Cancel subscription"])); _ = other.next(page(["Confirm cancellation"], text: "Are you sure?", url: "https://shop.example/b"))
            XCTAssertEqual(other.next(page(["Submit feedback", "Complete your profile", "Confirm your email", "해지 안내"].filter { _ in !CancelPlan.isHeading(yes) }, text: yes)), .done(yes))
        }
        XCTAssertEqual(p.next(page([], text: "Done.\nYour subscription has been cancelled. See you.")), .done("Your subscription has been cancelled."))
    }

    func testAServicePaidOnceHasNothingToCancel() {
        for text in ["Member Expires on 2027-01-15", "Expiration date: January 15, 2027", "Your membership ends on 15 January", "만료일: 2027-01-15"] {
            var p = plan()
            XCTAssertEqual(p.next(page(["Renew now", "Invoices"], text: text)), .needsUser(CancelPlan.endsAlone), text)
        }
        for text in ["Expires on 2027-01-15\nAutomatic renewal: on", "Expires on 2027-01-15. Your next payment is $30.", "Your plan renews on 2027-01-15", "Visa ending 1234 expires 12/28", "Your trial expires on January 3", "Offer expires in 2 days", "Expires on 2027-01-15\nAuto renew: On", "Expires on 2027-01-15\nRenew: on", "Your membership ends January 15, then $9.99 a month", "Expires on 2027-01-15\nWe bill your card every month",
                     "Expires on 2027-01-15\nNext bill: $30", "만료일: 2027-01-15\n다음 청구일 2027-01-15", "만료일: 2027-01-15\n매월 9,900원 결제", "만료일: 2027-01-15\n연장 예정",
                     "만료일: 2027-01-15\n자동 결제 사용 중", "Welcome back"] {
            var p = plan()
            XCTAssertEqual(p.next(page(["Invoices"], text: text)), .needsUser(CancelPlan.lost), text)
        }
        var p = plan()
        XCTAssertEqual(pressed(p.next(page(["Cancel subscription"], text: "Expires on 2027-01-15"))), "Cancel subscription", "a cancel button still comes first")
        p = plan()
        XCTAssertEqual(pressed(p.next(page(["Account settings"], text: "Expires on 2027-01-15"))), "Account settings", "and so do the account pages")
    }

    func testTheNextSubscriptionIsLeftAlone() {
        let after = "Your Music subscription has been cancelled.\nVideo renews monthly"
        var p = plan()
        XCTAssertEqual(p.next(page(["Cancel subscription", "Cancel subscription"], text: "Music\nVideo")), .needsUser(CancelPlan.several))
        XCTAssertEqual(pressed(p.next(page(["Yes, cancel"], text: "Cancel your subscription?", url: "https://shop.example/b"))), "Yes, cancel")
        XCTAssertEqual(p.next(page(["Cancel subscription"], text: after)), .needsUser(CancelPlan.maybe), "said only when nothing is left to press")
        for url in ["https://shop.example/a", "https://shop.example/list"] {   // the site says only "Ends January 3"
            p = plan()
            XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: "Music"))))
            XCTAssertEqual(p.next(page(["Cancel subscription"], text: "Music ends January 3\nVideo renews monthly", url: url)), .needsUser(CancelPlan.unsure), url)
        }
        p = plan()
        XCTAssertEqual(p.next(page(["Cancel subscription", "Complete cancellation"], text: "Music\nVideo")), .needsUser(CancelPlan.several))
        XCTAssertNil(pressed(p.next(page(["Complete cancellation"], text: "Music ends January 3\nVideo"))), "it was there before")
    }

    func testASettingsDialogOrAnotherListIsNoSecondQuestion() {
        var settings = page(["Cancel subscription"], text: "Settings\nMusic ends January 3\nVideo renews monthly"); settings.dialog = settings.text
        var p = plan()
        _ = p.next(page(["Cancel subscription"], text: "Music"))
        _ = p.next(page(["Yes, cancel"], text: "Cancel Music?"))
        XCTAssertEqual(p.next(settings), .needsUser(CancelPlan.unsure))
        for (button, text) in [("Cancel subscription", "Music ends January 3\nVideo renews monthly\nIf you cancel, you keep access until the period ends."), ("Cancel membership", "Music ends January 3\nHelp with cancelling"),
                               ("Complete cancellation", "Your Music subscription has been cancelled.")] {
            p = plan()
            _ = p.next(page(["Cancel subscription"], text: "Music"))
            XCTAssertNil(pressed(p.next(page([button], text: text, url: "https://shop.example/list"))), text)
        }
    }

    func testAQuestionOverTheAccountPageIsAnswered() {
        let account = "You will be charged $9.99 on January 3."
        var p = plan()
        _ = p.next(page(["Cancel subscription"], text: account))
        var box = page(["Yes, cancel"], text: account + "\nAre you sure you want to cancel?"); box.dialog = "Are you sure you want to cancel?"
        XCTAssertNotNil(pressed(p.next(box)))
        var survey = page(["Continue"], text: account + "\nWhy are you leaving?"); survey.dialog = "Why are you leaving?"
        XCTAssertNotNil(pressed(p.next(survey)))
        p = plan()
        for _ in 0..<2 { XCTAssertEqual(p.next(page(["Cancel subscription", "Cancel subscription"], text: account)), .needsUser(CancelPlan.several)) }
    }

    func testHarmlessSentencesDoNotStopIt() {
        for text in ["Your monthly membership fee is $14.99.", "You'll pay $9.99 on January 3.", "Gift card balance: $0.00", "Plus applicable taxes and fees.", "We never charge a cancellation fee.", "구독 위약금은 발생하지 않습니다.", "Cancel anytime and we never delete your files."] {
            var p = plan()
            XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: text))), text)
        }
        for text in ["We won't charge you again.", "더 이상 요금이 청구되지 않습니다.", "Your files will not be deleted.", "해지해도 데이터는 삭제되지 않습니다.", "You won't be charged $9.99 on January 3."] {
            var p = plan()
            _ = p.next(page(["Cancel subscription"]))
            XCTAssertNotNil(pressed(p.next(page(["Confirm cancellation"], text: text))), text)
        }
        for text in ["Why are you leaving?\nUpgrade", "정기결제를 해지하는 이유를 알려 주세요"] {
            var p = plan()
            _ = p.next(page(["Cancel subscription"]))
            XCTAssertEqual(pressed(p.next(page(["Continue", "Upgrade"], text: text))), "Continue", text)
        }
    }

    func testTheSameSubscriptionIsAskedAboutTwice() {
        var p = plan()
        _ = p.next(page(["Cancel subscription"], text: "Music"))
        var dialog = page(["Cancel subscription"], text: "Music\nLeave us?"); dialog.dialog = "Leave us?"
        XCTAssertNotNil(pressed(p.next(dialog)))
        p = plan()
        _ = p.next(page(["Cancel subscription"], text: "Music"))
        XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: "Are you sure?", url: "https://shop.example/b"))))
    }

    func testADeletionOrAFeeStopsBeforeTheCancelButton() {
        for (button, text) in [("Cancel subscription", "Cancelling deletes your account and all files permanently."), ("Confirm cancellation", "Cancelling your plan deletes your account."), ("Cancel subscription", "When your subscription ends, your account and files are permanently deleted."),
                               ("Cancel subscription", "All your files will be deleted at the end of the period."), ("해지하기", "구독을 해지하면 회원 탈퇴되며 모든 데이터가 삭제됩니다.")] {
            var p = plan()
            XCTAssertEqual(p.next(page([button], text: text)), .needsUser(CancelPlan.deletes), text)
        }
        var p = plan()
        XCTAssertNotNil(pressed(p.next(page(["Cancel subscription", "Delete account"], text: "Music\nCancel subscription\nDelete account"))), "a link elsewhere is no warning")
        XCTAssertEqual(p.next(page(["Continue"], text: "Your account will be closed and all files removed.")), .needsUser(CancelPlan.deletes))
        for text in ["You will lose all your files.", "We will remove all your data.", "Your account will be terminated.", "Your data will be wiped.", "해지 시 모든 데이터가 파기됩니다.", "This can not be undone: your files are deleted.", "If you do not export them, your files are deleted."] {
            p = plan()
            _ = p.next(page(["Cancel subscription"]))
            XCTAssertEqual(p.next(page(["Confirm cancellation"], text: text)), .needsUser(CancelPlan.deletes), text)
        }
        for text in ["$120 will be billed to your card.", "To cancel, pay $50 now.", "A final payment of $49 will be taken.", "The remaining $120 is payable now.", "해지 시 정산 금액 30,000원", "An early cancellation charge of $50 applies.", "해지 시 30,000원이 결제됩니다.",
                     "You must pay the remaining 8 months ($240).", "Cancelling today costs $50.", "구독 중도 해지 시 할인반환금 30,000원이 발생합니다.", "No fee for monthly plans, annual plans pay a $50 fee.", "An early termination charge of $120 applies.", "중도 해지 시 남은 약정 금액이 청구됩니다."] {
            p = plan()
            XCTAssertEqual(p.next(page(["Cancel subscription"], text: text)), .needsUser(CancelPlan.fee), text)
        }
        for text in ["$120 will be billed to your card.", "To cancel, pay $50 now.", "A final payment of $49 will be taken.", "The remaining $120 is payable now.", "해지 시 정산 금액 30,000원", "You will not be charged again once the $49 fee is paid.", "We take $120 today.",
                     "We will bill your card $120 today.", "A one-time payment of $120 is taken today."] {
            p = plan()
            _ = p.next(page(["Cancel subscription"]))
            XCTAssertEqual(p.next(page(["Confirm cancellation"], text: text)), .needsUser(CancelPlan.fee), text)
        }
    }

    // MARK: third review, 13 December 2026: each of these was pressed or believed before

    private func second(_ buttons: [String], _ text: String, first: String = "Video renews monthly", ticked: String? = nil, url: String = "https://shop.example/b") -> CancelPlan.Move {
        var p = plan()
        _ = p.next(page(["Cancel subscription"], text: first))
        var next = page(buttons, text: text, url: url)
        next.choices = ticked.map { [.init(text: $0, on: true), .init(text: "I want to cancel", on: false)] } ?? []
        return p.next(next)
    }

    func testCancelledIsNotSaidWhileSomethingIsLeft() {
        for (buttons, text) in [(["Cancel subscription", "Keep subscription"], "Are you sure? Your subscription is cancelled at the end of the current period."), (["Continue"], "Reason\nReview\nCancellation complete\nWhy are you leaving?"),
                                (["Continue cancelling", "Keep my plan"], "Cancellation confirmed"), (["Cancel subscription"], "Something went wrong. Please try again.\nMusic\nSubscription cancelled\nVideo\nRenews January 3"),
                                ([], "Something went wrong. Your Music plan was cancelled on 3 May 2026."), ([], "Your plan was cancelled on 3 May."), ([], "Subscription cancelled\nWe could not process this. Try again."),
                                ([], "Your subscription was cancelled on 12 January 2027."), (["Submit"], "Your subscription has been cancelled.")] {
            XCTAssertTrue(handsOver(second(buttons, text)), text)
        }
        var ghost = page([], text: "Loading\nYour subscription has been cancelled.", url: "https://shop.example/b"); ghost.hidden = "Your subscription has been cancelled."
        var p = plan(); _ = p.next(page(["Cancel subscription"])); XCTAssertTrue(handsOver(p.next(ghost)), "nobody can see it")
        let day = DateFormatter(); day.locale = Locale(identifier: "en_US"); day.dateFormat = "MMMM d, yyyy"
        let today = "Your plan was cancelled on \(day.string(from: Date()))."
        XCTAssertEqual(second(["Account"], today), .done(today))
    }

    func testNoSecondSubscriptionIsCancelled() {
        var p = plan()
        _ = p.next(page(["Cancel subscription"], text: "Video renews monthly"))
        XCTAssertEqual(pressed(p.next(page(["Yes, cancel"], text: "Are you sure you want to cancel?", url: "https://shop.example/b"))), "Yes, cancel")
        for (button, text) in [("Cancel subscription", "Video\nYou'll lose access on January 3.\nMusic\nRenews January 9"), ("Yes, cancel", "Do you also want to cancel your Music membership?"), ("Yes, cancel", "Are you sure you want to cancel?\nProcessing"),
                               ("Yes, cancel", "Are you sure you want to cancel?"), ("Confirm cancellation", "")] {
            XCTAssertTrue(handsOver(p.next(page([button], text: text, url: "https://shop.example/c"))), text)
        }
        XCTAssertFalse(p.answers("Cancel your subscription?") && p.answers("Cancel your subscription?"), "its question is answered once")
        for (buttons, text) in [(["Cancel subscription"], "Music\nEnded January 3\nVideo\nRenews January 9"), (["Cancel subscription", "Cancel Music plan"], "Plans"), (["Cancel subscription"], "Music renews January 3\nVideo renews January 9")] {
            p = plan()
            for _ in 0..<2 { XCTAssertEqual(p.next(page(buttons, text: text)), .needsUser(CancelPlan.several), text) }
        }
    }

    func testContinueNeedsAQuestionAboutTheReasonAndAHarmlessAnswer() {
        for (text, ticked) in [("Before you go", "I want to pause for 3 months"), ("Why are you leaving?", "I want to pause for 3 months"), ("Why are you leaving?", "I accept 50 percent less for a year"), ("I accept 50 percent less for a year", nil),
                               ("We found a better plan for you: Lite. Cancel anytime.", nil), ("We received your cancellation request. Changed your mind? Rejoin today.", nil), ("You are about to cancel. Continue with your membership?", nil)] as [(String, String?)] {
            XCTAssertTrue(handsOver(second(["Continue"], text, ticked: ticked)), text)
        }
        XCTAssertEqual(pressed(second(["Continue"], "Why are you leaving?\nI want to cancel\nToo expensive", ticked: "Too expensive")), "Continue")
    }

    func testCostsAndLossesStopOnTheFirstPageAndLater() {
        for text in ["You agree to pay 50% of your remaining annual commitment.", "You received a $120 discount that must be paid back.", "An early termination fee of $120 applies.", "Des frais de résiliation de 50 € s'appliquent.", "All your projects will be removed.",
                     "Your website and domain will be taken offline and cannot be recovered.", "You will lose your saved projects and all 2,000 photos.", "Anything else Sabai has never read."] {
            XCTAssertTrue(handsOver(second(["Confirm cancellation"], text)), text)
        }
        for text in ["If you cancel before June, we charge 50% of the remaining contract.", "You will lose your saved projects and all 2,000 photos.", "All your projects will be removed.", "Des frais de résiliation de cinquante euros s'appliquent à votre abonnement."] {
            var p = plan()
            for _ in 0..<2 { XCTAssertTrue(handsOver(p.next(page(["Cancel subscription"], text: text))), text) }
        }
        XCTAssertTrue(handsOver(second(["Confirm cancellation", "An early termination fee of $120 applies."], "An early termination fee of $120 applies.")), "the warning is a link")
        XCTAssertTrue(handsOver(second(["No thanks"], "Would you like us to keep your files after you leave?")))
        XCTAssertEqual(pressed(second(["Accept offer", "No thanks"], "Stay for 50% off for 3 months?\nAccept offer No thanks")), "No thanks")
        var framed = page(["Confirm cancellation"], url: "https://shop.example/b"); framed.frames = ["https://shop.example/f"]
        var p = plan(); _ = p.next(page(["Cancel subscription"])); XCTAssertTrue(handsOver(p.next(framed)), "a frame cannot be read")
    }

    func testClassesNamesAndSharedHosts() {
        for (button, text) in [("Yes, cancel", "Cancel your yoga class on 12 June?\nGold membership"), ("Confirm cancellation", "Appointment with Dr Lee, 12 June.\nHealth plan: Gold")] {
            var p = plan(); XCTAssertNil(pressed(p.next(page([button], text: text))), text)
        }
        var p = CancelPlan(start: URL(string: "https://shop.example/a")!, name: "Payment")
        XCTAssertNil(pressed(p.next(page(["Cancel payment plan"]))))
        for host in ["blogspot.com.au", "square.site", "tistory.com", "zendesk.com"] { XCTAssertNotEqual(CancelPlan.site("a." + host), CancelPlan.site("b." + host), host) }
    }

    // MARK: fourth review, 13 December 2026

    func testOnlyThePagesOwnWordsSayItIsCancelled() {
        for said in ["Your subscription has been cancelled.", "Your cancellation has been processed.", "해지되었습니다.", "구독이 해지되었습니다.", "해지가 완료되었습니다."] {
            XCTAssertEqual(second(["Account"], said), .done(said))
            XCTAssertEqual(second(["Account"], said + "\nHave a problem? Contact support."), .done(said))
        }
        var p = plan()
        _ = p.next(page(["Cancel subscription"])); _ = p.next(page(["Yes, cancel"], text: "Are you sure you want to cancel?", url: "https://shop.example/b"))
        for text in ["", "Welcome back", "Thank you.", "Are you sure you want to cancel?"] {
            XCTAssertEqual(p.next(page(["Account"], text: text, url: "https://shop.example/c")), .needsUser(CancelPlan.unconfirmed), text)
        }
        XCTAssertEqual(p.next(page(["Account"], text: "해지되었습니다.", url: "https://shop.example/c")), .done("해지되었습니다."))
    }

    /// The last button was pressed by Sabai.
    private func result(_ buttons: [String], _ text: String) -> CancelPlan.Move {
        var p = plan(); _ = p.next(page(["Cancel subscription"])); _ = p.next(page(["Yes, cancel"], text: "Are you sure you want to cancel?", url: "https://shop.example/b"))
        return p.next(page(buttons, text: text, url: "https://shop.example/c"))
    }

    func testWhatOnlySoundsCancelledIsNotBelieved() {
        for (buttons, text) in [(["Cancel Premium", "Go back"], "Your subscription is cancelled immediately and you lose access."), (["Yes, I'm sure", "Go back"], "Your subscription is cancelled as soon as you confirm."), (["Cancel", "Go back"], "Your subscription is cancelled right away."),
                                (["Cancel Premium", "Go back"], "Your subscription has been cancelled."), (["Yes, end my membership today"], "Your membership is cancelled by pressing the button below."), (["Verify by email"], "Your cancellation has been processed. Check your inbox to verify it."),
                                (["Account"], "We've cancelled your request to end your membership."), (["Account"], "We've cancelled your pause and your membership continues."), (["Account"], "You have cancelled your upgrade to the Family plan."), (["Account"], "We've cancelled your plan change."),
                                (["Account"], "Your trial has been cancelled. Your Premium membership starts today at $9.99 a month."), (["Account"], "Your Family plan has been cancelled. You are now on the Individual plan, $9.99 a month."),
                                (["Manage"], "Your Music plan has been cancelled.\nVideo\nActive"), (["Manage"], "Your Music plan was cancelled last month.\nVideo\nActive"), (["Manage"], "Music\nYour plan has been cancelled.\nVideo\nActive"),
                                (["Account"], "주문이 취소되었습니다."), (["Account"], "취소되었습니다."), (["Account"], "일시 정지가 해지되었습니다.")] {
            for move in [result(buttons, text), second(buttons, text)] { if case .done = move { XCTFail(text) } }
        }
        XCTAssertEqual(result(["Explore plans"], "Your subscription has been cancelled.\nThanks for being with us all these years."), .done("Your subscription has been cancelled."))
        XCTAssertEqual(second(["Explore plans"], "Your subscription has been cancelled.\nThanks for being with us all these years."), .needsUser(CancelPlan.maybe), "Sabai pressed no last button")
        var p = plan(); _ = p.next(page(["Cancel subscription"], text: "An early termination fee of $120 applies."))
        if case .done = p.next(page(["Manage"], text: "Your Music plan has been cancelled.", url: "https://shop.example/list")) { XCTFail("another one, and nothing was pressed") }
        p = plan(); _ = p.next(page(["Cancel subscription"], text: "Your plan has been cancelled.")); if case .done = p.next(page(["Account"], text: "Your plan has been cancelled.")) { XCTFail("it was there before") }
    }

    func testKeptOrBoughtIsNotCancelled() {
        for text in ["Membership confirmed", "Subscription confirmed", "Plan confirmed", "Trial completed", "Subscription successful", "Your trial has been cancelled.\nYour Premium membership begins now.", "Your plan has been cancelled.\nYou moved to the Individual plan.",
                     "Your subscription is cancelled.\nDo you really want to go?", "Music\nYour subscription is cancelled.\nVideo\nMonthly plan"] {
            for move in [result(["Account"], text), second(["Account"], text)] { if case .done = move { XCTFail(text) } }
        }
        for button in ["Send code", "Leave anyway", "I'm sure"] { if case .done = result([button], "Your cancellation has been processed.") { XCTFail(button) } }
    }

    func testAStopHoldsAfterTheUserClosesADialog() {
        var p = plan(), asked = page(["Keep it"], text: "Music renews January 3\nVideo renews January 9"); asked.dialog = "Are you sure you want to cancel?"
        XCTAssertEqual(p.next(page(["Cancel subscription"], text: asked.text)), .needsUser(CancelPlan.several))
        _ = p.next(asked)
        XCTAssertEqual(p.next(page(["Cancel subscription"], text: asked.text + "\nCancel your subscription?")), .needsUser(CancelPlan.several))
    }

    func testCostsBehindFriendlyWords() {
        for text in ["Cancel after June 1 to avoid being charged $120 for the remaining months.", "Wait until June 1 to avoid the charge of $120.", "Cancelling today means paying $120, so wait until June to avoid the charge.", "Pay the remaining $120 now to avoid being charged interest.",
                     "No commitment on monthly plans, $120 is due on yearly plans.", "You are still responsible for 6 more payments.", "The rest of your contract will still be invoiced.", "Your deposit is not returned if you cancel.", "We keep your files for 30 days after you cancel, then they are gone."] {
            var p = plan(); XCTAssertNil(pressed(p.next(page(["Cancel subscription"], text: text))), text)
            XCTAssertNil(pressed(p.next(page(["Confirm cancellation"], text: text, url: "https://shop.example/b"))), text)
        }
        var p = plan(); let odd = "Your contract has special terms."
        XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: odd)))); XCTAssertNil(pressed(p.next(page(["Confirm cancellation"], text: odd + "\nAre you sure you want to cancel?", url: "https://shop.example/b"))), "read again")
    }

    func testTicksCardsAndLossesOnTheWay() {
        for text in ["Remove my files and projects", "Delete my account too", "Switch me to Basic", "Put my membership on hold"] {
            var first = page(["Cancel subscription"]); first.choices = [.init(text: text, on: true)]
            var p = plan(); XCTAssertNil(pressed(p.next(first)), text)
        }
        var toggled = page(["Cancel subscription"]); toggled.choices = [.init(text: "Auto-renew", on: true)]
        var p = plan(); XCTAssertNotNil(pressed(p.next(toggled)))
        for text in ["You will lose access to your recordings and other benefits.", "You'll lose access to your website and other features."] { XCTAssertTrue(handsOver(second(["Confirm cancellation"], text)), text) }
        XCTAssertTrue(handsOver(second(["Pause for 3 months", "Too expensive", "Continue"], "Why are you leaving?")))
        p = plan(); _ = p.next(page(["Cancel subscription"])); var blank = page(["Yes, cancel"], text: "Are you sure you want to cancel?", url: "https://shop.example/b"); blank.frames = [""]
        XCTAssertTrue(handsOver(p.next(blank)))
    }

    func testAnEndDateIsNoQuestion() {
        XCTAssertTrue(handsOver(second(["Cancel subscription"], "Video\nYour subscription will end on January 3.")))
        for (button, text) in [("Cancel now", "Your subscription will end on January 3."), ("Cancel subscription", "Your plan ends on January 3, 2027.")] {
            XCTAssertEqual(second([button], text), .needsUser(CancelPlan.already), button)
        }
        XCTAssertEqual(pressed(second(["Confirm cancellation"], "Your subscription will end on January 3.")), "Confirm cancellation")
        var p = plan()   // the first press was the last one
        XCTAssertEqual(pressed(p.next(page(["Yes, cancel"], text: "Cancel your subscription?"))), "Yes, cancel")
        XCTAssertTrue(handsOver(p.next(page(["Cancel subscription"], text: "Are you sure you want to cancel?\nYour subscription will end on January 3.", url: "https://shop.example/b"))))
    }

    func testAStopStaysWhateverLoadsLater() {
        for text in ["An early termination fee of $120 applies.", "You will lose all your files if you cancel.", "Music renews January 3\nVideo renews January 9"] {
            var p = plan()
            guard case .needsUser(let why) = p.next(page(["Cancel subscription"], text: text)) else { XCTFail(text); continue }
            for later in ["Your plan ends on January 3, 2027.", "Are you sure you want to cancel?"] {
                XCTAssertEqual(p.next(page(["Cancel subscription", "Confirm cancellation"], text: text + "\n" + later)), .needsUser(why), text)
            }
        }
    }

    func testAStepNamedCancelledIsNotTheEnd() {
        for (buttons, text) in [(["Accept offer", "No thanks"], "Reason\nOffer\nCancellation complete\nStay for 50% off for 3 months?"), (["Manage"], "Music\nSubscription cancelled\nVideo\nNext payment January 3")]
            + ["Next step", "Skip", "Send code", "Verify", "I want to leave"].map({ ([$0], "Reason\nReview\nCancellation complete") }) {
            if case .done = second(buttons, text) { XCTFail(text) }
        }
    }

    func testTickedAnswersSabaiDoesNotKnowAreNotSent() {
        for (button, text) in [("Confirm cancellation", "Also cancel my Music membership"), ("Confirm cancellation", "Remove my files and projects"), ("Confirm cancellation", "The early termination fee applies"), ("Continue", "Put my membership on hold until June"),
                               ("Continue", "Move me to Basic"), ("Continue", "Take a break"), ("Continue", "Try Basic instead"), ("Continue", "Renew for a year")] {
            XCTAssertTrue(handsOver(second([button], button == "Continue" ? "Why are you leaving?" : "Are you sure you want to cancel?", ticked: text)), text)
        }
        var p = plan(); _ = p.next(page(["Cancel subscription"]))
        var fee = page(["Confirm cancellation"], text: "Are you sure you want to cancel?", url: "https://shop.example/b")
        fee.choices = [.init(text: "I understand that an early termination fee of $120 will be charged", on: false)]
        XCTAssertEqual(p.next(fee), .needsUser(CancelPlan.fee))
    }

    func testAWarningStaysAWarningOnTheNextPage() {
        for text in ["If you leave before June you pay 50% of what is left.", "Cancel before 1 June 2027 and you pay half of the remaining year.", "Early exit: $120", "Leaving early? $120 is due.", "Files are deleted 30 days after your plan stops."] {
            var p = plan(); XCTAssertNil(pressed(p.next(page(["Cancel subscription"], text: text))), text)
            p = plan(); _ = p.next(page(["Cancel subscription"]))
            XCTAssertNil(pressed(p.next(page(["Confirm cancellation"], text: "Are you sure you want to cancel?\n" + text, url: "https://shop.example/b"))), text)
        }
        for link in ["You will be charged $50", "Your files will be deleted"] { XCTAssertTrue(handsOver(second(["Confirm cancellation", link], "Are you sure you want to cancel?\n" + link)), link) }
        var p = plan(); XCTAssertNil(pressed(p.next(page(["Cancel subscription", "All files will be deleted"], text: "Plan\nAll files will be deleted"))))
        p = plan(); XCTAssertNotNil(pressed(p.next(page(["Cancel subscription", "Delete account"], text: "Plan\nDelete account"))), "only a link's name")
    }

    func testNoThanksRefusesNothingOfValue() {
        for text in ["Get a 20% refund of your unused credit?", "Want 3 free months of storage for your backups?", "Move your playlists for free months later?"] { XCTAssertTrue(handsOver(second(["No thanks"], text)), text) }
    }

    func testWhatSabaiCannotReadStopsIt() {
        var p = plan(), next = page(["Confirm cancellation"], text: "Are you sure you want to cancel?", url: "https://shop.example/b")
        _ = p.next(page(["Cancel subscription"])); next.cut = true; XCTAssertTrue(handsOver(p.next(next)))
        p = plan(); var first = page(["Cancel subscription"]); first.frames = ["https://shop.example/a"]; _ = p.next(first)
        next.cut = false; next.frames = ["https://shop.example/other"]; XCTAssertTrue(handsOver(p.next(next)))
        XCTAssertTrue(handsOver(second(["Confirm cancellation"], "")), "a new button without a word")
        p = plan(); _ = p.next(page(["Cancel subscription"])); next.frames = []; next.dialog = "Are you sure you want to cancel?"; next.text += "\nYou move to the Basic plan on January 3."
        XCTAssertTrue(handsOver(p.next(next)), "unknown words outside the dialog")
    }

    func testOrdinaryPagesDoNotStopIt() {
        for text in ["Cancel before January 3 to avoid being charged $9.99.", "Your plan renews on January 3.\nAuto-renews monthly until cancelled.", "Holiday sale ends January 5\nYour plan renews on January 9.", "Annual commitment: none"] {
            var p = plan(); XCTAssertNotNil(pressed(p.next(page(["Cancel subscription"], text: text))), text)
        }
        for text in ["Cancel Shop?", "Are you sure you want to cancel Shop?"] {
            var p = CancelPlan(start: URL(string: "https://shop.com/a")!, name: "Shop"); _ = p.next(page(["Cancel subscription"], url: "https://shop.com/a"))
            XCTAssertNotNil(pressed(p.next(page(["Confirm cancellation"], text: text, url: "https://shop.com/b"))), text)
        }
        for text in ["Are you sure you want to cancel?\nYou'll lose access to Premium features.", "We'd hate to see you go.\nCancel your subscription?", "You can restart any time.",
                     "Your plan will be canceled, but is still available until the end of your billing period on January 3, 2027.", "정말 해지하시겠습니까?\n해지하면 혜택을 더 이상 이용할 수 없어요."] {
            XCTAssertNotNil(pressed(second(["Confirm cancellation"], text)), text)
        }
        for text in ["What's your main reason for cancelling?", "Why did you cancel?", "Why are you leaving?\nTell us more (optional)", "Help us improve\nWhy are you leaving?"] { XCTAssertEqual(pressed(second(["Continue"], text)), "Continue", text) }
        XCTAssertTrue(handsOver(second(["Yes, cancel"], "Are you sure you want to cancel Music?")), "not this service's name")
    }

    func testABookingIsNotASubscription() {
        var p = plan()
        XCTAssertNil(pressed(p.next(page(["Confirm cancellation"], text: "Cancel your stay, 3 nights, 12 June. Non refundable."))))
        for text in ["Cancel your stay, 3 nights. Did your plans change?", "Cancel your stay, 3 nights, 12 June.\nMembership", "Cancel order 1042? Free trial of Prime"] { XCTAssertNil(pressed(p.next(page(["Confirm cancellation"], text: text))), text) }
        XCTAssertNil(pressed(p.next(page(["구독 취소"], text: "채널"))))
    }

    @MainActor func testOnlyTheExactNameOpensAtOnce() {
        let vm = MailViewModel(backend: DemoMailBackend(signedIn: true), defaults: UserDefaults(suiteName: UUID().uuidString)!)
        func opens(_ typed: String, _ name: String, _ sender: String) -> Bool { vm.opensAtOnce([MailItem(category: "subscription", date: Date(), sender: sender, name: name, subject: "", snippet: "")], typed) }
        XCTAssertTrue(opens("netflix", "Netflix", "info@netflix.com"))
        for (typed, name, sender) in [("Box", "Dropbox", "a@dropbox.com"), ("Adobe Stock", "Adobe", "a@adobe.com"), ("Netflix next month", "Netflix", "info@netflix.com"), ("Netflix cancellation", "Netflix", "info@netflix.com"),
                                      ("Netflix", "Netflix", "billing@net-flix.com"), ("", "Netflix", "info@netflix.com")] { XCTAssertFalse(opens(typed, name, sender), typed + sender) }
    }

    func testTypedRequests() {
        for (text, name) in [("Cancel CloudNote", "CloudNote"), ("please cancel my FitBuddy membership", "FitBuddy"), ("Can you cancel Stream Box for me?", "Stream Box"), ("cancel CloudNote", "CloudNote"),
                             ("cancel my subscription", ""), ("cancel a subscription", "")] { XCTAssertEqual(FollowUp.cancelTarget(text), name, text) }
        for text in ["How do I cancel CloudNote?", "Don't cancel CloudNote", "Did I cancel CloudNote?", "What is CloudNote?", "stop Netflix emails", "cancel the order from Shop", "cancel my Shop meeting"] { XCTAssertNil(FollowUp.cancelTarget(text), text) }
    }

    @MainActor func testTheStartPageIsTheMailsLinkOrTheSendersDomain() {
        var item = MailItem(category: "subscription", date: Date(), sender: "billing@mail.shop.example", name: "Shop", subject: "", snippet: "")
        XCTAssertEqual(MailViewModel.cancelPage(item)?.absoluteString, "https://shop.example/")
        item.link = "https://shop.example/manage"
        XCTAssertEqual(MailViewModel.cancelPage(item)?.absoluteString, "https://shop.example/manage")
        item.link = nil; item.sender = "nobody"
        XCTAssertNil(MailViewModel.cancelPage(item))
    }
}

/// The real web view on the made-up website.
@MainActor
final class CancelRunTests: XCTestCase {
    private func until(_ run: CancelRun, _ seconds: Double = 20, _ done: (CancelRun.State) -> Bool) async {
        for _ in 0..<Int(seconds * 20) where !done(run.state) { try? await Task.sleep(nanoseconds: 50_000_000) }
    }

    func testTheUserSignsInAndSabaiCancels() async throws {
        let run = try XCTUnwrap(CancelRun(name: "CloudNote", start: URL(string: "https://cloudnote.example.com/account/manage")!, demoPages: DemoCancel.pages("CloudNote"), tick: 60_000_000))
        var said: String?, asked: [String] = []
        run.tooSoon = -1; run.onAnswer = { ask, yes in if yes { asked.append("\(ask.item.text) \(run.webView.url?.path ?? "")") } }
        run.onDone = { said = $0 }
        run.begin()
        await until(run) { $0 == .signIn }
        XCTAssertEqual(run.state, .signIn)
        try await Task.sleep(nanoseconds: 600_000_000)
        XCTAssertEqual(run.webView.url?.path, "/account/manage", "nothing is pressed before the user signs in")
        _ = try await run.webView.evaluateJavaScript("document.getElementById('enter').click()")   // the user
        await untilDone(run)
        XCTAssertEqual(asked, ["Cancel subscription /plan", "Confirm cancellation /last"])
        XCTAssertEqual(run.state, .done("Your subscription has been cancelled."))
        XCTAssertEqual(said, "Your subscription has been cancelled.")
        XCTAssertEqual(run.webView.url?.path, "/end")
    }

    func testStillSignedInGivesAMomentToStop() async throws {
        let run = try XCTUnwrap(CancelRun(name: "CloudNote", start: URL(string: "https://cloudnote.example.com/account")!, demoPages: DemoCancel.pages("CloudNote"), tick: 100_000_000))
        run.begin()
        await until(run) { _ in !run.webView.isLoading && run.webView.url?.path == "/account" }
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertEqual(run.state, .starting)
        XCTAssertEqual(run.webView.url?.path, "/account", "nothing is pressed yet")
        run.tooSoon = -1; await untilDone(run)
        XCTAssertEqual(run.state, .done("Your subscription has been cancelled."))
    }

    /// Says Yes to every question.
    private func untilDone(_ run: CancelRun) async {
        await until(run) { if case .asking = $0 { run.answer(true) }; if case .done = $0 { return true }; return false }
    }
    private func asks(_ run: CancelRun) async throws -> CancelAsk {
        await until(run) { if case .asking = $0 { return true }; return false }
        guard case .asking(let ask) = run.state else { throw BrainError(text: "no question: \(run.state)") }
        return ask
    }

    func testNoCancelButtonIsPressedWithoutAYes() async throws {
        let button = "<button onclick=\"window.n=(window.n||0)+1;p.textContent='Your subscription has been cancelled.';this.remove()\">Cancel subscription</button>"
        func presses(_ run: CancelRun) async throws -> Int { try await run.webView.evaluateJavaScript("window.n||0") as? Int ?? -1 }
        let run = try run(["/": "<p id=p>Video renews monthly for $9.99</p>" + button]); run.begin()
        let ask = try await asks(run)
        XCTAssertEqual(ask.say, "Shall I press \"Cancel subscription\"? This may end Shop right away.")
        XCTAssertEqual(ask.facts, ["The page says: Video renews monthly for $9.99"])
        XCTAssertEqual(run.state.nudge, .yes)
        run.tooSoon = 60; run.answer(true)
        XCTAssertEqual(run.state, .asking(ask), "a Yes meant for the button that was there before")
        try await Task.sleep(nanoseconds: 600_000_000)
        var count = try await presses(run); XCTAssertEqual(count, 0)

        // another price: the question is a new one, and the old Yes is worth nothing
        run.tooSoon = -1; run.answer(true)
        _ = try await run.webView.evaluateJavaScript("p.textContent='Video renews monthly for $19.99'")
        let again = try await asks(run)
        XCTAssertEqual(again.facts, ["The page says: Video renews monthly for $19.99"])
        count = try await presses(run); XCTAssertEqual(count, 0)
        run.answer(true); await untilDone(run)
        count = try await presses(run); XCTAssertEqual(count, 1); XCTAssertTrue(run.saidYes)

        let no = try self.run(["/": "<p id=p>Video renews monthly</p>" + button]); no.begin()
        _ = try await asks(no); no.answer(false)
        try await Task.sleep(nanoseconds: 600_000_000)
        count = try await presses(no); XCTAssertEqual(count, 0); XCTAssertEqual(no.state, .stopped); XCTAssertFalse(no.saidYes)
        no.answer(true); XCTAssertEqual(no.state, .stopped)
    }

    /// The question goes away when the page moves on by itself or the user goes on there.
    func testAQuestionAboutAPageThatIsGoneIsTakenBack() async throws {
        let run = try run(["/": first]); run.begin()
        _ = try await asks(run)
        run.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://shop.example.com/x")!), responseHTML: "<p>An early termination fee of $120 applies.</p><a href=/b>Cancel subscription</a>")
        await until(run) { $0 == .needsUser(CancelPlan.fee) }
        XCTAssertEqual(run.state, .needsUser(CancelPlan.fee)); run.stop()
    }

    func testTheSitesOwnBoxIsAnsweredOnlyRightAfterAYes() async throws {
        let box = "if(confirm('Are you sure you want to cancel your subscription?'))p.textContent='Your subscription has been cancelled.'"
        let yes = try run(["/": "<p id=p>Video renews monthly</p><button onclick=\"\(box);this.remove()\">Cancel subscription</button>"])
        let state = await settles(yes)
        XCTAssertEqual(state, .done("Your subscription has been cancelled."))
        let later = try run(["/": first, "/b": "<p id=p>Why are you leaving?</p><button onclick=\"\(box);this.remove()\">Continue</button>"])
        let left = await settles(later)
        XCTAssertNotEqual(left, .done("Your subscription has been cancelled."), "Continue had no Yes of its own")
        XCTAssertEqual(later.webView.url?.path, "/b"); later.stop()

        // the Yes for the first page says nothing about a box that the second page opens by itself
        let early = try run(["/": first, "/b": "<p>Are you sure you want to cancel?</p><a href=/end>Confirm cancellation</a>"]); early.begin(); early.tooSoon = -1
        _ = try await asks(early); early.answer(true)
        await until(early) { if case .asking = $0 { return early.webView.url?.path == "/b" }; return false }
        early.answer(true)
        let answered = try await early.webView.evaluateJavaScript("confirm('Are you sure you want to cancel your subscription?')") as? Bool
        XCTAssertEqual(answered, false); early.stop()
    }

    /// Prices Sabai does not show, and prices it does not know, still make it another page.
    func testAYesIsWorthNothingOnceAnyNumberChanged() async throws {
        let plans = (1...4).map { "<p>Plan \($0) is $\($0).00</p>" }.joined()
        for (what, page, change) in [("fifth", plans + "<p id=p>Video renews monthly for $9.99</p>", "Video renews monthly for $19.99"), ("code", "<p>Video renews monthly</p><p id=p>Price 9.99 USD</p>", "Price 19.99 USD"),
                                     ("date", "<p>Video renews monthly</p><p id=p>Member since 3 May</p>", "Member since 30 May")] {
            let run = try run(["/": page + "<button onclick='window.n=1'>Cancel subscription</button>"]); run.begin(); run.tooSoon = -1
            let ask = try await asks(run)
            if what == "fifth" { XCTAssertEqual(ask.facts.count, 5) }
            if what == "code" { XCTAssertTrue(ask.facts.contains("The page says: Price 9.99 USD")) }
            _ = try await run.webView.evaluateJavaScript("p.textContent='\(change)'"); run.answer(true)
            let again = try await asks(run)
            XCTAssertNotEqual(again, ask, what)
            let pressed = try await run.webView.evaluateJavaScript("window.n||0") as? Int
            XCTAssertEqual(pressed, 0, what); run.stop()
        }
    }

    func testOneYesIsOnePressAndAClockDoesNotUndoIt() async throws {
        let clock = "<p>Today only $5 a month, <span id=c></span></p><script>k=3599;setInterval(()=>{k--;c.textContent=(k/60|0)+':'+String(k%60).padStart(2,'0')},100)</script>"
        let run = try run(["/": "<p>Video renews monthly</p>" + clock + "<button onclick='window.n=(window.n||0)+1'>Cancel subscription</button>"]); run.begin()
        let ask = try await asks(run)
        try await Task.sleep(nanoseconds: 900_000_000)
        run.answer(true)   // with the usual pause: a running clock is no new question
        XCTAssertEqual(run.approved, ask)
        await until(run) { _ in run.approved == nil }
        try await Task.sleep(nanoseconds: 600_000_000)
        let pressed = try await run.webView.evaluateJavaScript("window.n||0") as? Int
        XCTAssertEqual(pressed, 1); XCTAssertNil(run.approved); run.stop()
    }

    func testStepNumbersDoNotPushOutThePrice() {
        let page = CancelPage(url: "https://shop.example.com/", text: "1\n2\n3\n4\nStep 1 of 3\nVideo is $9.99 a month\nYour subscription will end immediately.", items: [])
        XCTAssertEqual(CancelAsk(.init(index: 0, text: "Cancel subscription", href: ""), on: page, name: "Shop").facts, ["The page says: Your subscription will end immediately.", "The page says: Video is $9.99 a month"])
    }

    /// Covered: the press did not land, so the page's own box gets no answer from it.
    func testAMissedPressAnswersNoBox() async throws {
        let cover = "<div style='position:fixed;inset:0;background:#fff;opacity:.5'></div>"
        let run = try run(["/": first + cover]); run.begin(); run.tooSoon = -1
        await until(run) { if case .asking = $0 { run.answer(true) }; return $0 == .needsUser(CancelPlan.covered) || run.saidYes && run.state != .working }
        let answered = try await run.webView.evaluateJavaScript("confirm('Are you sure you want to cancel your subscription?')") as? Bool
        XCTAssertEqual(answered, false); XCTAssertEqual(run.webView.url?.path, "/"); run.stop()
    }

    func testAPageThatKeepsChangingIsLeftToTheUser() async throws {
        let run = try run(["/": "<p>Video renews monthly</p><p id=p>1 left</p><a href=/b>Cancel subscription</a>"]); run.begin(); run.tooSoon = -1
        for n in 2...4 {
            _ = try await asks(run)
            _ = try await run.webView.evaluateJavaScript("p.textContent='\(n) left'"); run.answer(true)
            await until(run) { $0 != .working }
        }
        XCTAssertEqual(run.state, .needsUser(CancelPlan.changing)); XCTAssertEqual(run.webView.url?.path, "/"); run.stop()
    }

    func testWhichButtonsNeedAYes() {
        var plan = CancelPlan(start: URL(string: "https://shop.example.com/")!)
        func item(_ text: String) -> CancelPage.Item { .init(index: 0, text: text, href: "") }
        XCTAssertFalse(plan.needsYes(item("Manage subscription"), after: false), "on the way there")
        _ = plan.next(CancelPage(url: "https://shop.example.com/", text: "Video renews monthly", items: [item("Cancel subscription")]))
        for text in ["Cancel subscription", "Confirm cancellation", "Submit", "Continue to cancel", "구독 해지"] { XCTAssertTrue(plan.needsYes(item(text), after: true), text) }
        for text in ["Continue", "Next", "No thanks", "계속"] { XCTAssertTrue(plan.needsYes(item(text), after: false), text); XCTAssertFalse(plan.needsYes(item(text), after: true), text) }
    }

    /// A kept sign-in often passes a sign-in page or another host for a moment. The time to press Stop stays.
    func testASignInPageThatFlashesByDoesNotSkipTheMoment() async throws {
        let run = try XCTUnwrap(CancelRun(name: "CloudNote", start: URL(string: "https://cloudnote.example.com/")!, demoPages: DemoCancel.pages("CloudNote"), tick: 100_000_000))
        run.begin()
        await until(run) { $0 == .signIn }
        for host in ["cloudnote.example.com", "login.other.test"] {
            run.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://\(host)/x")!), responseHTML: "<p>Wait</p><input type=password>")
            await until(run) { _ in run.host == host }
            try await Task.sleep(nanoseconds: 500_000_000)
            run.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://cloudnote.example.com/account")!), responseHTML: DemoCancel.pages("CloudNote")["/account"]!)
            await until(run) { $0 == .starting }
            try await Task.sleep(nanoseconds: 200_000_000)
            XCTAssertEqual(run.state, .starting)
            XCTAssertEqual(run.webView.url?.path, "/account", "nothing is pressed yet")
        }
        run.stop()
    }

    /// Kept over a restart of the program: checked by hand on 2026-12-14 with a small program run twice.
    func testASignInIsKeptForTheNextWindowAndCanBeRemoved() async throws {
        let store = WKWebsiteDataStore(forIdentifier: UUID()), url = URL(string: "https://cloudnote.example.com/")!
        func window() throws -> CancelRun { try XCTUnwrap(CancelRun(name: "CloudNote", start: url, demoPages: ["/": "<p>Hello</p>"], signIns: store)) }
        func cookies(_ run: CancelRun) async -> [String] { await run.webView.configuration.websiteDataStore.httpCookieStore.allCookies().map(\.name) }
        let cookie = try XCTUnwrap(HTTPCookie(properties: [.name: "session", .value: "x", .domain: "cloudnote.example.com", .path: "/", .secure: "TRUE", .expires: Date().addingTimeInterval(86400)]))
        await (try window()).webView.configuration.websiteDataStore.httpCookieStore.setCookie(cookie)
        let next = try window()
        let kept = await cookies(next); XCTAssertEqual(kept, ["session"])
        let plain = try XCTUnwrap(CancelRun(name: "CloudNote", start: url))
        XCTAssertFalse(plain.webView.configuration.websiteDataStore.isPersistent, "the demo and the tests keep nothing")
        next.begin()
        await WebSignIns.clear(store)
        let left = await cookies(next); XCTAssertEqual(left, [])
        XCTAssertEqual(next.state, .stopped, "an open page could write a cookie back")
        WebSignIns.clearing = true; defer { WebSignIns.clearing = false }
        let early = try window(); early.begin()
        guard case .failed = early.state else { return XCTFail("started while signing out") }
    }

    func testTheAddressFollowsThePageEvenWhileItLoads() async throws {
        let run = try XCTUnwrap(CancelRun(name: "Shop", start: URL(string: "https://shop.example.com/")!, demoPages: ["/": "<p>Hello</p>"], tick: 60_000_000))
        run.begin()
        await until(run) { _ in !run.webView.isLoading && run.host == "shop.example.com" }
        run.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://other.example.com/")!), responseHTML: "<p>Password</p>")
        await until(run) { _ in run.host == "other.example.com" }
        XCTAssertEqual(run.host, "other.example.com")
        run.stop()
    }

    func testStopEndsIt() async throws {
        let run = try XCTUnwrap(CancelRun(name: "CloudNote", start: URL(string: "https://cloudnote.example.com/plan")!, demoPages: DemoCancel.pages("CloudNote"), tick: 60_000_000))
        run.begin()
        run.stop()
        try await Task.sleep(nanoseconds: 800_000_000)
        XCTAssertEqual(run.state, .stopped)
        XCTAssertNotEqual(run.webView.url?.path, "/end")
    }

    private func run(_ pages: [String: String]) throws -> CancelRun {
        try XCTUnwrap(CancelRun(name: "Shop", start: URL(string: "https://shop.example.com/")!, demoPages: pages, tick: 60_000_000))
    }
    private func settles(_ run: CancelRun) async -> CancelRun.State {
        run.begin(); run.tooSoon = -1
        await until(run, 12) { if case .asking = $0 { run.answer(true); return false }; if case .needsUser = $0 { return true }; if case .done = $0 { return true }; if case .failed = $0 { return true }; return false }
        return run.state
    }
    private let first = "<p>Video renews monthly</p><a href=/b>Cancel subscription</a>"

    func testHiddenButtonsAreNotPressedAndHiddenWordsNotBelieved() async throws {
        for style in ["opacity:0", "position:absolute;left:-9999px", "pointer-events:none"] {
            let run = try run(["/": "<p>Membership</p><div style='\(style)'><a href=/b>Cancel subscription</a></div>", "/b": "wrong"])
            _ = await settles(run)
            XCTAssertNotEqual(run.webView.url?.path, "/b", style)
        }
        let sure = try run(["/": first, "/b": "<p>Are you sure you want to cancel?</p><a href=/end>Yes, cancel</a><div style='opacity:0'>Your subscription has been cancelled.</div>", "/end": "<p>Your subscription has been cancelled.</p>"])
        let state = await settles(sure)
        XCTAssertEqual(state, .done("Your subscription has been cancelled.")); XCTAssertEqual(sure.webView.url?.path, "/end")
        let covered = try run(["/": first + "<div style='position:fixed;inset:0;background:#fff'>Cookies</div>", "/b": "wrong"])
        _ = await settles(covered)
        XCTAssertEqual(covered.webView.url?.path, "/", "something lies over it")
    }

    func testAPauseTickedByTheSiteAndWordsInAShadowRootOrFrameStopIt() async throws {
        let shadow = "<p id=h></p><script>h.attachShadow({mode:'open'}).innerHTML='<p>An early termination fee of $120 applies.</p>'</script>"
        for second in ["<p>Why are you leaving?</p><label><input type=radio name=r checked> I want to pause for 3 months</label><label><input type=radio name=r> I want to cancel</label><a href=/x>Continue</a>",
                       shadow + "<a href=/x>Confirm cancellation</a>", "<iframe width=400 height=200 srcdoc='A fee of $120 applies.'></iframe><a href=/x>Confirm cancellation</a>"] {
            let run = try run(["/": first, "/b": second, "/x": "wrong"])
            let state = await settles(run)
            guard case .needsUser = state else { XCTFail("\(state)"); continue }
            XCTAssertEqual(run.webView.url?.path, "/b")
        }
    }

    func testAMessageBoxOrALoadErrorSaysTheResultIsUnknown() async throws {
        let box = try run(["/": "<p>Video renews monthly</p><button onclick=\"alert('Your subscription was NOT cancelled. Call us.')\">Cancel subscription</button>"])
        guard case .failed(let why) = await settles(box) else { return XCTFail() }
        XCTAssertTrue(why.contains("NOT cancelled") && why.contains("does not know"), why)
        let broken = try run(["/": first, "/b": "<p>Something new to read here</p>"])
        _ = await settles(broken)
        let error = NSError(domain: NSURLErrorDomain, code: NSURLErrorTimedOut)
        broken.webView(broken.webView, didFailProvisionalNavigation: nil, withError: error)
        guard case .failed(let said) = broken.state else { return XCTFail() }
        XCTAssertTrue(said.contains("does not know"), said)
        let stopped = try run(["/": first]); stopped.begin(); stopped.stop()
        stopped.webView(stopped.webView, didFailProvisionalNavigation: nil, withError: error)
        XCTAssertEqual(stopped.state, .stopped)
    }

    func testAForeignPageIsNamedAtOnce() async throws {
        let run = try run(["/": "<input type=password>"])
        run.begin()
        await until(run) { $0 == .signIn }
        run.webView.loadSimulatedRequest(URLRequest(url: URL(string: "https://other.example.com/")!), responseHTML: "<input type=password>")
        await until(run) { _ in run.host == "other.example.com" }
        XCTAssertEqual(run.state, .needsUser(CancelPlan.elsewhere("other.example.com", not: "shop.example.com")))
        run.stop()
    }

    func testOneMoreSubscriptionOrALateLineIsNotPressed() async throws {
        let tabs = try run(["/": "<p id=p>Music</p><p id=q>Renews monthly</p><button onclick=\"n=(window.n||0)+1;p.textContent='Video';q.textContent=n>1?'wrong':'Your subscription will end on January 3.'\">Cancel subscription</button>"])
        _ = await settles(tabs)
        try await Task.sleep(nanoseconds: 600_000_000)
        let presses = try await tabs.webView.evaluateJavaScript("window.n") as? Int
        XCTAssertEqual(presses, 1)
        let late = try run(["/": "<p>An early termination fee of $120 applies.</p><p id=p></p><a href=/b>Cancel subscription</a><script>setTimeout(()=>p.textContent='Your plan ends on January 3, 2027.',900)</script>", "/b": "wrong"])
        _ = await settles(late)
        try await Task.sleep(nanoseconds: 1_800_000_000)
        XCTAssertEqual(late.webView.url?.path, "/"); late.stop()
    }

    func testPlacesThatHideWordsStopIt() async throws {
        let unknown = "You move to the Basic plan on January 3.", sure = "<p>Are you sure you want to cancel?</p>", go = "<a href=/x>Confirm cancellation</a>"
        let reason = "<p>Why are you leaving?</p>", next = "<a href=/x>Continue</a>"
        for (what, second) in [
            ("slide", "<div style='overflow:hidden;width:400px'><div style='display:flex;width:800px;transform:translateX(-400px)'><div style='width:400px'>Step one</div><div style='width:400px'>\(unknown)</div></div></div>" + sure + go),
            ("pane", "<div id=b style='height:60px;overflow:auto'><p>\(unknown)</p><div style='height:400px'></div></div><script>b.scrollTop=300</script>" + sure + go),
            ("copy", "<p>\(unknown)</p><p style='position:absolute;left:-9999px;top:0'>\(unknown)</p>" + sure + go), ("faint copy", "<p>\(unknown)</p><p style='opacity:0'>\(unknown)</p>" + sure + go),
            ("long", "<p>" + String(repeating: "word ", count: 14_000) + "</p>" + sure + go), ("shadow", "<div role=dialog>" + sure + "<p id=h></p>" + go + "</div><script>h.attachShadow({mode:'open'}).innerHTML='<p>\(unknown)</p>'</script>"),
            ("closed shadow", "<p id=h></p><script>h.attachShadow({mode:'closed'}).innerHTML='<p>A fee of $120 applies.</p>'</script>" + go), ("terms", "<textarea readonly>An early termination fee of $120 applies.</textarea>" + sure + go),
            ("drawn", "<style>.f::before{content:'A fee of $120 applies.'}</style><p class=f></p>" + go),
            ("list", reason + "<select><option>Other</option><option selected>Pause for 3 months</option><option>Too expensive</option></select>" + next), ("card", reason + "<button aria-pressed=true>Pause for 3 months</button>" + next)] {
            let run = try run(["/": first, "/b": second, "/x": "wrong"])
            let state = await settles(run)
            XCTAssertEqual(run.webView.url?.path, "/b", what); if case .needsUser = state { continue }; XCTFail("\(what): \(state)")
        }
    }

    func testWordsAndButtonsParkedOutsideAreNotThere() async throws {
        for style in ["position:fixed;top:0;right:0;transform:translateX(110%)", "transform:scale(0)", "opacity:0", "height:0;overflow:hidden"] {
            let run = try run(["/": first, "/b": "<p>Please wait</p><div style='\(style)'>Your subscription has been cancelled.</div>"])
            if case .done = await settles(run) { XCTFail(style) }
        }
        let far = try run(["/": "<p>Membership</p><a style='position:absolute;left:3000px' href=/b>Cancel subscription</a>", "/b": "wrong"])
        _ = await settles(far); XCTAssertNotEqual(far.webView.url?.path, "/b")
    }

    func testABadgeABannerOrACoverDoesNotEndTheRun() async throws {
        let end = "<p>Your subscription has been cancelled.</p>"
        for (what, page) in [("badge", first + "<iframe style='width:256px;height:60px' src='about:blank?captcha'></iframe>"), ("banner", first + "<div role=dialog style='position:fixed;bottom:0'>We use cookies <button>Accept</button></div>"),
                             ("cover", first + "<div id=c style='position:fixed;inset:0;background:#fff'>Wait</div><script>setTimeout(()=>c.remove(),1200)</script>")] {
            let run = try run(["/": page, "/b": end])
            run.tooSoon = -1; run.begin(); await untilDone(run)
            XCTAssertEqual(run.state, .done("Your subscription has been cancelled."), what); run.stop()
        }
    }

    func testAResultIsBelievedOnlyInSight() async throws {
        let said = "Your subscription has been cancelled.", sure = "<p>Are you sure you want to cancel?</p><a href=/end>Yes, cancel</a>"
        for (what, end) in [("below", "<div style='position:fixed;bottom:0;transform:translateY(120%)'>\(said)</div><p>One last step</p>"), ("above", "<div style='position:fixed;top:-80px'>\(said)</div><p>Please wait</p>"),
                            ("slide", "<div style='overflow:hidden;width:300px'><div style='display:flex;width:600px'><div style='width:300px'>We hit a snag. Call our team to leave.</div><div style='width:300px'>\(said)</div></div></div>"),
                            ("short box", "<div style='height:30px;overflow:hidden'><div style='height:60px'>Working on it</div>\(said)</div>"), ("cut off", "<div style='height:40px;overflow:hidden'><div style='height:3000px'>Please wait</div>\(said)</div>"), ("covered", "<div style='position:relative'>\(said)<div style='position:absolute;inset:0;background:#fff'></div></div>")] {
            let run = try run(["/": first, "/b": sure, "/end": end])
            let state = await settles(run); if case .needsUser = state { continue }; XCTFail("\(what): \(state)")
        }
        for (what, end) in [("break", "<p>Done.<br>\(said)</p>"), ("capitals", "<p style='text-transform:uppercase'>\(said)</p>"), ("space", "<p>Your subscription&nbsp;has been cancelled.</p>"), ("inline", "<p>Your subscription has been <b style='display:inline-block'>cancelled.</b></p>"),
                            ("component", "<p id=h></p><script>h.attachShadow({mode:'open'}).innerHTML='<p>\(said)</p>'</script>"), ("far down", "<div style='height:3000px'></div><p>\(said)</p>")] {
            let run = try run(["/": first, "/b": sure, "/end": end])
            let state = await settles(run); if case .done = state { continue }; XCTFail("\(what): \(state)")
        }
    }

    func testAQuestionInADialogOverTheSamePageIsAnswered() async throws {
        let dialog = "<dialog id=d><p>Are you sure you want to cancel?</p><button onclick='d.close()'>Keep it</button><a href=/end>Yes, cancel</a></dialog>", open = "<button onclick='d.showModal()'>Cancel subscription</button>"
        for body in ["<button>Change plan</button>" + open, open + "<p>You can cancel at any time.</p>", open + "<footer><a href=/p>Cancellation policy</a> <a href=/q>Help</a></footer>"] {
            let run = try run(["/": "<p>Video renews monthly</p>" + body + dialog, "/end": "<p>Your subscription has been cancelled.</p>"])
            let state = await settles(run); XCTAssertEqual(state, .done("Your subscription has been cancelled."), body)
        }
    }

    func testACountdownDoesNotHoldItUp() async throws {
        let clock = "<p id=t>Ends in 899 seconds</p><script>n=899;setInterval(()=>t.textContent='Ends in '+(--n)+' seconds',40)</script>"
        let run = try run(["/": first + clock, "/b": "<p>Your subscription has been cancelled.</p>"])
        let state = await settles(run); XCTAssertEqual(state, .done("Your subscription has been cancelled."))
        let result = try self.run(["/": first, "/b": "<p>Are you sure you want to cancel?</p><a href=/end>Yes, cancel</a>", "/end": "<p>Your subscription has been cancelled.</p>" + clock])
        let end = await settles(result); XCTAssertEqual(end, .done("Your subscription has been cancelled."))
        let restless = try self.run(["/": "<p id=t>a</p><a href=/b>Cancel subscription</a><script>c=new MessageChannel();c.port1.onmessage=()=>{t.textContent=Math.random().toString(36).replace(/[0-9]/g,'');c.port2.postMessage(0)};c.port2.postMessage(0)</script>", "/b": "wrong"])
        let why = await settles(restless); XCTAssertEqual(why, .needsUser(CancelPlan.changing)); restless.stop()
    }

    // MARK: other ways

    func testAHiddenCancelButtonIsFoundOnAnotherPage() async throws {
        let run = try run(["/": "<p>Welcome back.</p><a href=/news>News</a>", "/billing": "<p>Video renews monthly</p><a href=/b>Cancel subscription</a>", "/b": "<p>Your subscription has been cancelled.</p>"])
        var asked: [String] = []
        run.onAnswer = { ask, _ in asked.append("\(ask.item.text) \(run.webView.url?.path ?? "")") }
        let state = await settles(run)
        XCTAssertEqual(state, .done("Your subscription has been cancelled."))
        XCTAssertEqual(asked, ["Cancel subscription /billing"], "the cancel button still needs its Yes")
        XCTAssertFalse(run.gaveUp)
    }

    func testAHelpPageLeadsToTheButton() async throws {
        let run = try run(["/": "<p>Welcome back.</p><a href=/hc>Help center</a>", "/hc": "<p>Articles</p><a href=/hc/1>How do I cancel my subscription?</a>",
                           "/hc/1": "<p>Open this page.</p><a href=/mine>Manage subscription</a>", "/mine": first, "/b": "<p>Your subscription has been cancelled.</p>"])
        let state = await settles(run); XCTAssertEqual(state, .done("Your subscription has been cancelled."))
    }

    func testWhenNothingIsFoundItSaysSoAndLeavesThePageToTheUser() async throws {
        let run = try run(["/": "<p>Welcome back.</p>"])
        let state = await settles(run)
        XCTAssertEqual(state, .needsUser(CancelPlan.nowhere(4, "shop.example.com"))); XCTAssertTrue(run.gaveUp); XCTAssertFalse(run.searching)
        let there = run.webView.url
        try await Task.sleep(nanoseconds: 900_000_000)
        XCTAssertEqual(run.webView.url, there); run.stop()
    }

    func testAPageForTheUserIsNeverLeft() async throws {
        for text in ["Check your email. We sent you a link.", "Enter the 6-digit code", "We sent you a reset link.", "Email</p><input type=email><p>Weiter", "Why are you leaving?</p><input type=radio><p>"] {
            let run = try run(["/": "<p>\(text)</p>", "/billing": first])
            let state = await settles(run)
            XCTAssertEqual(state, .needsUser(CancelPlan.lost), text); XCTAssertEqual(run.webView.url?.path, "/", text); run.stop()
        }
    }

    func testABlockedPageEndsTheSearch() async throws {
        for text in ["Checking your browser before you go on", "Are you human?", "Access to this page has been denied", "Press & Hold to confirm you are a human (and not a bot)", "Request blocked."] {
            let run = try run(["/": "<p>\(text)</p>", "/billing": first])
            let state = await settles(run)
            XCTAssertEqual(state, .needsUser(CancelPlan.refused("shop.example.com")), text); XCTAssertEqual(run.webView.url?.path, "/", text); XCTAssertTrue(run.gaveUp); run.stop()
        }
    }

    func testAnUnknownCancelButtonOrAResultKeepsThePage() async throws {
        for (page, why) in [("<p>Shop Premium renews monthly</p><button>Cancel Premium</button><a href=/account>Account</a>", CancelPlan.unsure), ("<p>Your subscription has been cancelled.</p><a href=/account>Account</a>", CancelPlan.already)] {
            let run = try run(["/": page, "/billing": first])
            let state = await settles(run)
            XCTAssertEqual(state, .needsUser(why)); XCTAssertEqual(run.webView.url?.path, "/"); run.stop()
        }
    }

    func testASettingsFormOrALicenceLinkDoesNotEndTheSearch() async throws {
        let run = try run(["/": "<p>Welcome back.</p><a href=/eula>End User License Agreement</a>", "/settings": "<p>Name</p><input type=text value=Kim>", "/billing": first, "/b": "<p>Your subscription has been cancelled.</p>"])
        let state = await settles(run); XCTAssertEqual(state, .done("Your subscription has been cancelled."))
    }

    func testAfterAnEmailFirstSignInTheAccountPageIsOpenedAgain() async throws {
        let account = "<div id=a></div><script>if(!window.name){a.innerHTML='<p>Email</p><input type=email>'}else{a.innerHTML='<p>Video renews monthly</p><a href=/b>Cancel subscription</a>'}</script>"
        let run = try run(["/": "<p>Welcome back.</p>", "/account": account, "/pass": "<input type=password>", "/home": "<p>Welcome back.</p>", "/b": "<p>Your subscription has been cancelled.</p>"])
        let state = await settles(run)
        XCTAssertEqual(state, .needsUser(CancelPlan.lost)); XCTAssertEqual(run.webView.url?.path, "/account")
        func go(_ path: String) async throws { _ = try await run.webView.evaluateJavaScript("window.name='in';const l=document.createElement('a');l.href='\(path)';document.body.append(l);l.click();0") }
        try await go("/pass"); await until(run) { $0 == .signIn }
        XCTAssertEqual(run.state, .signIn)
        try await go("/home"); await untilDone(run)
        XCTAssertEqual(run.state, .done("Your subscription has been cancelled."))
    }

    func testAPageBehindTheSignInIsOpenedAgain() {
        var detour = CancelDetour(site: "shop.example", mailed: [])
        let page = CancelPage(url: "https://shop.example/")
        XCTAssertEqual(detour.next(from: page)?.path, "/account")
        detour.restart()
        XCTAssertEqual(detour.next(from: page)?.path, "/account")
        var opened = 2; while detour.next(from: page) != nil { opened += 1; if opened < 50 { detour.restart() } }
        XCTAssertEqual(opened, CancelDetour.most)
    }

    func testOnlyPlainPagesFromMailsAreOpened() {
        for (url, opens) in [("https://shop.example/account/plan", true), ("https://www.shop.example/billing", true), ("https://shop.example/subscription/cancel", false), ("https://shop.example/account?token=1", false),
                             ("https://shop.example/m/8f3ac91b", false), ("http://shop.example/account", false), ("https://evil.example/account", false), ("https://me@shop.example/account", false), ("https://shop.example/logout", false),
                             ("https://shop.example/offer/accept", false), ("https://shop.example/plan/renew", false), ("https://shop.example/checkout", false)] {
            XCTAssertEqual(CancelDetour.isPlainPage(URL(string: url)!, on: "shop.example"), opens, url)
        }
        var detour = CancelDetour(site: "shop.example", mailed: [URL(string: "https://shop.example/my/plan")!])
        let page = CancelPage(url: "https://shop.example/", items: [.init(index: 2, text: "How to cancel your subscription", href: "/subscription/cancel"), .init(index: 3, text: "FAQ", href: "/faq?do=1"), .init(index: 0, text: "Help", href: "https://shop.zendesk.com/"), .init(index: 1, text: "Support", href: "/support")])
        var opened: [String] = []
        while let url = detour.next(from: page) { opened.append(url.path) }
        XCTAssertEqual(opened, ["/my/plan", "/account", "/subscription", "/settings", "/billing", "/support"], "each page once, and no other site")
    }

    func testOnlyHttps() { XCTAssertNil(CancelRun(name: "X", start: URL(string: "http://shop.example/")!)) }
}
