import Foundation
import NaturalLanguage

/// The words of cancelling, in English and Korean. Everything here only compares text.
extension CancelPlan {
    /// The whole label must say it: "End trial and charge my card" also starts like a cancel button. "End trial" alone may start the paid plan, so it does not count.
    static func isCancel(_ text: String, name: String = "") -> Bool {
        let label = name.isEmpty ? text : text.replacingOccurrences(of: name + " ", with: "", options: .caseInsensitive)
        return !isRefused(text) && [
            #"^(yes,? |confirm |finish |complete |continue (to |with )?|proceed (to |with )?)?(cancel(l?ing)? (my |your |the |this )?((free |current |monthly |annual |yearly |paid )?(subscription|membership|plan)|(free )?trial)|(end|terminate) (my |your |the |this )?(subscription|membership)|turn off auto-?renew(al)?)( now| anyway)?$"#,
            #"^(confirm|finish|complete|continue( to| with)?|proceed( to| with)?|yes,?)( my| the)? cancel(lation)?$"#,
            #"^(yes,? )?cancel( it)? (anyway|now)$"#,
            #"^(구독|멤버십|정기\s*결제|자동\s*결제)(을|를)?\s*(해지|취소)\s*(하기|신청|확인)?$|^해지\s*(하기|신청|신청하기|확인)?$"#,
        ].contains { label.matches($0, .caseInsensitive) }
    }

    /// "Confirm cancellation" may also be about a hotel room.
    static func namesSubscription(_ text: String) -> Bool { text.matches(#"\b(subscriptions?|memberships?|plans?|trial|auto-?renew\w*)\b|구독|멤버십|(정기|자동)\s*결제"#, .caseInsensitive) }

    static func isBooking(_ text: String) -> Bool { text.matches(#"\b(stay|nights?|booking|reservation|order|flight|tickets?|room|delivery|appointments?|class|classes|lessons?|sessions?|visits?|events?|doctor|dr)\b|예약|주문|진료"#, .caseInsensitive) }

    static func aboutLeaving(_ sentence: String) -> Bool { sentence.matches(#"cancel|\bends?\b|end of|you(.ll| will) lose|will be (removed|deleted|erased|wiped|taken)|해지|종료"#, .caseInsensitive) && !sentence.matches(#"cancel any ?time"#, .caseInsensitive) }

    static func isDeletion(_ sentence: String) -> Bool {
        sentence.matches(#"\b(delet\w*|eras\w*|permanently|wiped|clos\w* (your|the) account|account (will be|is) (closed|terminated)|(files|data|photos|documents|content|projects|playlists|website|domain|history)\b.{0,30}\bremoved|cannot be (recovered|undone|restored)|taken offline|(lose|remove)\b(?! access).{0,60}\b(files|data|photos|documents|content|projects|playlists|website|domain|history)|(keep|files|data|photos|projects)\b.{0,60}\b(gone|lost))\b|탈퇴|삭제|파기"#, .caseInsensitive) && !isDenied(sentence)
    }

    /// "Your files will not be deleted", "We won't charge you again": said without a condition.
    static func isDenied(_ sentence: String) -> Bool {
        sentence.matches(#"\b(never|not|won.t)( be)? (delet|eras|charg)|(삭제|청구|결제)되지 않|발생하지 않|(위약금|수수료).{0,12}없"#, .caseInsensitive)
            && !sentence.matches(#"\b(but|except|unless|until|if|once|after|fee of|fee is)\b|않으면|없으면|지만|;"#, .caseInsensitive)
    }

    /// Never pressed, whatever else the button says.
    static func isRefused(_ text: String) -> Bool {
        text.matches(#"\b(keep|stay|don.?t|do not|never ?mind|go back|undo|pause|upgrade|downgrade|switch|offer|discount|save|free months?|buy|pay|purchase|order|delete|close|newsletter|policy|terms|help|how to|learn|plan change)\b|%|(stop|undo|end|cancel|withdraw|abort)( the| my| this)? cancel|유지|탈퇴|삭제|철회|변경|혜택|할인"#, .caseInsensitive)
    }

    /// "Cancel Premium": perhaps the right button, under a name Sabai does not know. The user decides.
    static func looksLikeCancel(_ text: String) -> Bool {
        text.matches(#"^cancel \S|^(end|terminate) .*\b(subscription|membership|plan|trial|premium|plus|pro)\b|해지|(구독|멤버십|이용권|요금제|결제)\S*\s*취소"#, .caseInsensitive) && !text.matches(#"\b(policy|agreement|licen[sc]e|search|upload|changes|anytime|any time|order|booking|reservation)\b|방법|안내|정책|예약|주문"#, .caseInsensitive)
    }

    static let declines = #"^no,? (thanks|thank you)$"#
    static let goesOn = #"^(continue|next|submit|계속|다음)$"#
    static let signInWords = #"^(sign|log) ?in$|^로그인$"#
    static let menus = [
        #"^(manage |view |edit )?(my |your )?(subscription|membership)s?( settings| details)?$|^manage (my |your )?plan$|^구독\s*(관리|정보)?$|^멤버십\s*(관리)?$"#,
        #"^((subscriptions?|plans?|payments?) (&|and) )?billing( (&|and) (payments?|plans?|subscriptions?)| settings| details)?$|^결제\s*관리$"#,
        #"^(manage |my |your )?account( settings| (&|and) settings)?$|^settings$|^(my )?profile$|^계정(\s*설정)?$|^내\s*정보$|^설정$|^마이\s*페이지$"#,
    ]

    /// The page's own "Are you sure?" box after Sabai pressed a cancel button: this one question and no more.
    static func isCancelQuestion(_ message: String) -> Bool {
        message.trimmingCharacters(in: .whitespacesAndNewlines).matches(#"^((are you sure( that)? you (want|wish|would like) to|do you( really)? want to) )?cancel (your|my|the|this) (subscription|membership|plan)\?\z|^(정말 )?((구독|멤버십)을 )?해지하시겠습니까\?\z"#, .caseInsensitive)
    }

    /// Paid once: an end date for the service itself, and not a word about renewing. A "Renew now" button is the user's own choice, so it does not count.
    static func endsByItself(_ lines: [String]) -> Bool {
        let renews = #"\b(renews|renewed|renewals?|auto-?(matic(ally)?|renew\w*|pay)|recurring|next (billing|payment|charge|invoice)|auto[- ]?renew\w*|bill(s|ed|ing)?|charged|monthly|(a|per) month|will renew)\b|\brenew: ?on\b|then [$€£]|다음\s*청구|매월|연장|갱신|자동|정기\s*결제|다음\s*결제"#
        let ends = #"\b(expires?|expired|expiry|expiration|valid (until|through)|(membership|subscription|plan|access) ends)\b.{0,20}\d|만료.{0,10}\d"#
        let other = #"\b(card|visa|mastercard|offer|coupon|code|session|password|link|trial|credits?|points?)\b|카드|쿠폰|체험|포인트|비밀번호"#
        return lines.contains { $0.matches(ends, .caseInsensitive) && !$0.matches(other, .caseInsensitive) } && !lines.contains { $0.matches(renews, .caseInsensitive) }
    }

    /// A price for leaving. On the first page it is the reason to stop; a normal renewal price there is not.
    static func isFee(_ sentence: String) -> Bool {
        sentence.matches(#"\b(fees?|penalty|(remaining|outstanding|unpaid) balance|balance due|amount due|due today|owe|must pay|you.ll owe|will be billed|final payment|payable|(termination|cancell?ation) charges?|remaining (months|payments|contract|term|commitment|annual commitment)|(paid|pay) back|commitment|responsible for|more payments|still be invoiced|deposit)\b|\bavoid\b.{0,20}\bcharge|\bcancel\w*\b.{0,30}\bcosts? [$€£]\s?\d|위약금|수수료|미납|정산|반환금|약정\s*금액|배상"#, .caseInsensitive) && !isExempt(sentence) && !sentence.matches(#"\b(membership|subscription|monthly|annual|yearly) fee is\b|\btaxes and fees\b"#, .caseInsensitive)
    }

    static let price = #"\p{Sc}\s?\d|\d\s?(\p{Sc}|원)|\b(usd|eur|gbp|chf|inr|jpy|krw)\s?\d"#

    /// Money on a page of leaving. An offer to stay costs nothing when it is passed by.
    static func namesPrice(_ sentence: String) -> Bool {
        sentence.matches(price, .caseInsensitive) && !isExempt(sentence) && !sentence.matches(#"^(stay|get|save|enjoy)\b|\b(offer|discount|\d+% off)\b"#, .caseInsensitive)
    }

    static func isCharge(_ sentence: String) -> Bool {
        sentence.matches(#"\b(charged?|you.ll pay|pay now|total|one-time payment|(will|we.ll) bill)\b|청구|결제됩니다"#, .caseInsensitive) && !isExempt(sentence)
    }

    /// "No fee for monthly plans, annual plans pay $50" names an amount, so it clears nothing.
    static func isExempt(_ sentence: String) -> Bool {
        if sentence.matches(#"^you (will not|won.t|will no longer|will never) be charged\b(?!.*\b(but|except|unless|until|once|after|if|fee)\b)"#, .caseInsensitive) { return true }
        if sentence.matches(#"^cancel (by|before) \#(when) to avoid (being |getting )?(charged|a charge|renewal)( (\#(price))[\d.,]*)?\.?$|^(annual )?commitment: ?(none|no)\.?$|^no (annual |long-term )?(commitments?|contracts?)( required)?(, cancel any ?time)?\.?$"#, .caseInsensitive) { return true }
        let noFee = sentence.matches(#"\b(no|without( an?y?)?|zero) ((early|extra|additional|hidden|termination|cancell?ation) ){0,2}(fees?|charges?|penalty)\b(?!.*\b(but|except|unless|applies|apply)\b)"#, .caseInsensitive)
        return (noFee || isDenied(sentence)) && !sentence.matches(price, .caseInsensitive)
    }

    /// "Your subscription has been cancelled.", "해지되었습니다.": the whole sentence, with nothing else in it. Only this ends a run.
    static func isConfirmation(_ line: String) -> Bool {
        let after = #"( (today|immediately|successfully|as requested|on \#(when)))?( and (it )?(will not|won.t) (be )?(auto-?)?renew(ed)?( again)?| and you can (still )?(use it|watch|listen|keep (your )?access) until \#(when)| and ends (on|after) \#(when))?[.!]?$"#
        return [#"^(your |the )?(\#(service)|auto-?renewal) (has (now )?been|is now) (successfully )?(cancell?ed|turned off)"# + after, #"^your \#(service) (is cancell?ed|was cancell?ed on \#(when))[.!]?$"#,
                #"^(you|we)(.ve| have) (successfully )?cancell?ed (your|the) \#(service)"# + after,
                #"^(your )?cancell?ation (is |was |has been )(now )?(confirmed|complete|completed|successful|processed)[.!]?$"#,
                #"^((고객님의 )?(구독|멤버십|정기\s*결제)(이|가|을|를)?\s*)?(정상적으로 |성공적으로 )?(해지|취소)\s*(신청|처리)?(가|이|를|을)?\s*(정상적으로 |성공적으로 )?(완료되었습니다|완료됐습니다|완료했습니다|되었습니다|됐습니다)[.!]?$"#,
        ].contains { line.matches($0, .caseInsensitive) } && !line.matches("^취소", .caseInsensitive) && !isOld(line) || isHeading(line)
    }

    /// Next to a confirmation these say that it is not over, or that something else was cancelled.
    static let speaksAgainst = failures + #"|\b(active|starts?|started|begins?|begun|moved to|welcome to|enter (the|your|a) code|press below|really want|monthly|yearly|annual|you are now on|you.re now on|verify|one (last|more) step|please wait|not (yet )?(done|finished|complete)|still (have to|need))\b|확인해 주세요|"# + price

    /// Something was cancelled, perhaps something else. The user reads it.
    static func mentionsCancelled(_ sentence: String) -> Bool {
        let thing = #"(subscription|membership|plan|trial|auto-?renewal)"#
        let said = sentence.replacingOccurrences(of: #",? and (it )?(will not|won.t) (be )?(auto-?)?renew\w*( again)?"#, with: "", options: [.regularExpression, .caseInsensitive])
        return [#"^(your |the )?([\w'’&.+-]+ ){0,2}\#(thing) (has been|has now been|is now|is|was) (successfully )?(cancell?ed|turned off)\b"#,
                #"^\#(thing) (successfully )?cancell?ed[.!]?$"#,
                #"^(your )?cancell?ation (is |was |has been )?(confirmed|complete|completed|successful|processed)\b"#,
                #"^(you|we)(.ve| have)? (successfully )?cancell?ed (your|the)\b.{0,40}\b\#(thing)\b"#,
                #"해지\s*(신청|처리)?(가|이|를|을)?\s*(완료되었습니다|완료됐습니다|완료했습니다|되었습니다|됐습니다)|(구독|멤버십)(이|가)?\s*(해지|취소)(되었|됐)습니다"#].contains { said.matches($0, .caseInsensitive) }
            && !said.matches(#"^(no|none|until|after|before|is|was|has)\b|\b(if|once|when|unless|almost|not|call|after you|pending|only|steps?|restarted|started|previous|old|add-on|payment plan|by mistake|turned .{0,8}back|reactivated)\b|cancell?ed (at|in|within)\b|\?|이전|받아야|않|못|면 "#, .caseInsensitive)
            && !isOld(said)
    }

    /// "Your plan was cancelled on 3 May": history, unless it is today. A date Sabai cannot read counts as history.
    static func isOld(_ sentence: String) -> Bool {
        guard let cut = sentence.range(of: #"cancell?ed on "#, options: [.regularExpression, .caseInsensitive]) else {
            let year = sentence.range(of: #"\b20\d\d\b"#, options: .regularExpression).flatMap { Int(sentence[$0]) }
            return year.map { $0 < Calendar(identifier: .gregorian).component(.year, from: Date()) } ?? false
        }
        let rest = String(sentence[cut.upperBound...])
        let found = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.date.rawValue).firstMatch(in: rest, range: NSRange(rest.startIndex..., in: rest))
        return found?.date.map { abs($0.timeIntervalSinceNow) > 2 * 86_400 } ?? true
    }

    static let stepsLeft = #"^(cancel|yes|verify|go back|send (the |a |me )?(a )?code|leave|i.m sure|i am sure|end)\b|^(continue|proceed|next|submit|confirm|finish|complete)( (to |with )?((my|the|your) )?cancel\w*)?$|^keep\b|\bstill want\b|^(해지|신청)\s*(하기|완료|확인|신청)?$|^(계속|다음|확인|제출)$|유지"#
    static let failures = #"went wrong|try again|could ?n.t|could not|unable|\berror\b|failed|\bproblem (with|processing)|there (was|is) a problem|not (been |yet )?cancell?ed|^to (finish|complete|confirm)\b|\bconfirm by\b|\blink in (our|the|your|an) e-?mail\b|실패|오류|다시 시도"#

    // MARK: sentences Sabai knows, whole

    static let when = #"(the end of (your|the|this) (current )?(billing )?(period|cycle|term|month|year)( on [a-z]{3,9}\.? \d{1,2}(, \d{4})?)?|[a-z]{3,9}\.? \d{1,2}(, \d{4})?|\d{1,2} [a-z]{3,9}( \d{4})?|\d{4}[-./]\d{1,2}[-./]\d{1,2}|\d{1,2}/\d{1,2}(/\d{2,4})?)"#
    static let service = #"(subscription|membership|plan|trial)"#

    /// "Are you sure you want to cancel your subscription?" With "also" or another name in it, it is a different question.
    static func isQuestion(_ line: String) -> Bool {
        line.matches(#"^(before you go, )?(are you sure( that)? |do )?(you )?(really )?((want|wish|would like) to )?cancel( (your|my|the|this))?( \#(service))?( now| anyway)?\?$|^(are you|really) sure\?$|^leave us\?$|^(정말(로)?\s*)?((구독|멤버십|정기\s*결제)(을|를)?\s*)?해지하시겠(습니까|어요)\?$"#, .caseInsensitive)
    }

    static func isReason(_ line: String) -> Bool {
        line.matches(#"^(before you go, )?((please )?(tell us|let us know),? )?why (are you|do you|you.re|you are)( want to)? (leaving|cancell?ing|leave|cancel)( us)?( (your|the) \#(service))?[?.:]?$|^(what.s|what is|select|choose|please select|please choose) (the|your|a) (main )?reason( for (leaving|cancell?ing|your cancell?ation))?[?.:]?$|^why did you cancel\?$|^reason for (leaving|cancell?ing|cancell?ation):?$|^((구독|멤버십|정기\s*결제)(을|를)?\s*)?해지(하는|하시는)?\s*(이유|사유)(를|을)?(\s*(알려|선택해)\s*주세요)?[.?]?$"#, .caseInsensitive)
    }

    /// "Your subscription will be cancelled on January 3."
    static func isEnding(_ line: String) -> Bool {
        line.matches(#"^(if you (cancel|go on|continue)( now)?, )?your \#(service) (will (be cancell?ed|end|not renew|expire)|ends)(,? but is still available)?( immediately| (on|at|after|until) \#(when))?\.?$"#, .caseInsensitive)
    }

    static func isUnderstood(_ line: String) -> Bool {
        isQuestion(line) || isReason(line) || isEnding(line) || [
            #"^(if you (cancel|go on|continue)( now)?, )?you(.ll| will| can)? (still )?((keep|have|lose) (your )?access|(keep )?(use|using|watch|watching|listen|listening)( it)?) (until|on|at|after) \#(when)\.?$"#,
            #"^(you (will not|won.t|will no longer) be charged|we (will not|won.t) charge you)( again| anymore| after that| \p{Sc}\d+([.,]\d\d)? on \#(when))?\.?$|^(there is )?no (cancell?ation )?fee\.?$"#,
            #"^your (files|data|account) will not be (deleted|closed)\.?$|^you can (come back|resubscribe|rejoin|restart) (at )?any ?time\.?$|^you(.ll| will) lose access to ((your|all|the) )?(\w+ ){0,2}(features|benefits)\.?$"#,
            #"^(we.re |we are )?sorry to see you go[.!]?$|^(done|thank you|thanks|you.re all set)[.!]?$|^see you( soon)?[.!]?$|^(we.ve |we have )?(sent|e-?mailed) you (an e-?mail|a confirmation( e-?mail)?)[.!]?$|^have a (problem|question)\?$|^contact (us|support)[.!]?$|^need help\?$|^before you go[.:…]*$|^we.d hate to see you go[.!]?$|^your feedback helps us( improve)?\.?$|^help us improve[.!]?$|^tell us more( \(optional\))?[.:]?$|^\(?optional\)?$|^step \d( (of|/) \d)?$|^\d$"#,
            #"^(cancel|end|confirm) (your |my |the )?(\#(service)|cancell?ation)$|^cancell?ation$|^feedback$"#,
            #"^(더 이상 )?(요금|비용)(이|은) 청구되지 않습니다\.?$|^해지해도 데이터는 삭제되지 않습니다\.?$|^해지하면 혜택을 더 이상 (이용|사용)할 수 (없어요|없습니다)\.?$|^(구독|멤버십) 해지$"#,
        ].contains { line.matches($0, .caseInsensitive) }
    }

    /// An offer to stay, and nothing about files, refunds, charges or another subscription: there "No thanks" costs nothing.
    static func isOffer(_ line: String) -> Bool {
        line.matches(#"^(stay|save|get|enjoy|take|special|how about|want)\b.*(\d+ ?% off|\b(half price|discount|free months?|months? (free|on us))\b|\p{Sc}\s?\d.{0,12}\b(month|year)\b)|^(we have |here is )?a special offer( for you)?[.:!]?$|할인"#, .caseInsensitive)
            && !line.matches(#"\b(files?|data|photos?|account|cancel\w*|delet\w*|los[et]|remov\w*|also|another|charg\w*|fees?|pay|paid|owe|keep|membership for|commitment|contract|refund\w*|credits?|storage|back-?ups?|export|move|playlists?|projects?|later)\b|삭제|해지|위약금|결제|환불"#, .caseInsensitive)
    }

    /// The only ticked answers Sabai sends on. Anything else may take a pause, a plan or a second cancellation.
    static func isPlainReason(_ text: String) -> Bool {
        text.matches(#"^((it.s |it is )?too expensive|(it )?costs too much|(i.m |i am )?not using it( enough)?|i (don.t|do not) use it( enough| anymore)?|i use it too little|(i )?found (another|a better|a different) (service|app|alternative)|(i want to |i.d like to )?switch to another service|technical (issues|problems)|missing features|i no longer need it|no longer needed|just testing|i want to cancel|other( reasons?)?|prefer not to say|(please )?(select|choose)( a reason| one| an option)?|-*|비싸서|가격이 비싸서|잘 사용하지 않아서|기타)[.…]?$"#, .caseInsensitive)
    }

    /// "Cancellation complete", "Subscription cancelled": words without a verb, also used as the name of a step.
    static func isHeading(_ line: String) -> Bool { line.matches(#"^((your )?cancell?ation (successfully )?(confirmed|complete|completed|successful|processed)|\#(service) (successfully )?cancell?ed)[.!]?$"#, .caseInsensitive) }
    static let leads = #"^((back to |go to |my )?(account|home|dashboard|homepage)|done|close|ok|got it|sign out|log ?out|resubscribe|restart (subscription|membership)|help|contact( us| support)?|홈으로|닫기)$"#

    /// A tick or a card that takes something else than a cancellation.
    static let deals = #"\b(pause|hold|switch|move|basic|lite|remove|downgrade|months?|discount|cancel\w*)\b|% off|해지|일시\s*정지|변경"#

    static func isLastStep(_ text: String) -> Bool { text.matches(#"^(yes|confirm|finish|complete)\b|\b(anyway|now)$"#, .caseInsensitive) }

    /// Said by the page, not by the name of a link: "Your files will be deleted", not "Delete account".
    static func warnsOfLoss(_ line: String) -> Bool { isDeletion(line) && (aboutLeaving(line) || line.matches(#"\b(are|is|will|be|get)\b|됩니다"#, .caseInsensitive)) }

    /// "If you leave before June you pay half of what is left."
    static func isExitCost(_ line: String) -> Bool {
        line.matches("^\\W*(" + price + #").{0,12} (is|are) due\.?$"#, .caseInsensitive) || line.matches(#"\b(leav\w+|early|exit|before|half|rest|remaining|what is left)\b"#, .caseInsensitive) && line.matches(#"\b(pay|pays|due|owe|costs?)\b|%|"# + price, .caseInsensitive)
            && !isExempt(line) && !isOffer(line) && line.matches(#"\b(leav\w+|exit|cancel\w*|early|end(ing)?)\b"#, .caseInsensitive)
    }

    /// Read again on every page, though it was there from the start. A normal price or renewal is not.
    static func isWeighty(_ line: String) -> Bool {
        !isExempt(line) && !line.matches(#"\bcancel (at )?any ?time\b(?!.*\b(but|fee|after|if)\b)"#, .caseInsensitive) && (line.matches(#"\b(cancel\w*|contract|payments|deposit|refund\w*|invoice\w*|files)\b|해지"#, .caseInsensitive) || isDeletion(line) && warnsOfLoss(line) || isFee(line) || isExitCost(line) || line.matches(#"\b(penalty|owe|half of|leav(e|ing) (early|before))\b|위약금"#, .caseInsensitive))
    }

    // MARK: the first page

    static func isRenewal(_ line: String) -> Bool { line.matches(#"\brenews\b|\bnext (payment|bill|charge)"#, .caseInsensitive) }

    /// One ended and one that renews, or two that renew: the one cancel button may be for either.
    static func showsSeveral(_ lines: [String]) -> Bool {
        let renewing = lines.filter { $0.matches(#"\brenews\b"#, .caseInsensitive) }, dated = renewing.filter { $0.matches(#"\d"#) }
        let ended = lines.contains { $0.matches(#"^(ended|expired|cancell?ed|inactive)\b|\b(ended|ends|expired)( on)? \S*\s?\d|\#(service) (ended|expired|was cancell?ed|has been cancell?ed)\b"#, .caseInsensitive) && !$0.matches(#"\b(sale|offer|promo\w*|deal|trial|card|visa|ends in \d+)\b"#, .caseInsensitive) }
        return dated.count > 1 || ended && !renewing.isEmpty
    }

    /// Warnings are known in English and Korean only.
    static func isForeign(_ lang: String, _ lines: [String]) -> Bool {
        let own = ["en", "ko"]
        if !lang.isEmpty, !own.contains(String(lang.lowercased().prefix(2))) { return true }
        return lines.contains { line in
            guard line.split(separator: " ").count >= 5 else { return false }
            let guess = NLLanguageRecognizer(); guess.processString(line)
            return guess.languageHypotheses(withMaximum: 1).contains { !own.contains($0.key.rawValue) && $0.value > 0.9 }
        }
    }

    static func sentences(_ text: String) -> [String] {
        text.replacingOccurrences(of: "\u{00a0}", with: " ").replacingOccurrences(of: #"([.!?])\s+"#, with: "$1\n", options: .regularExpression)
            .split(whereSeparator: \.isNewline).map { $0.trimmingCharacters(in: .whitespaces) }.filter { !$0.isEmpty }
    }

    /// Hosts where every name belongs to someone else. `example.com` is here for the made-up services; nobody can register it.
    static let shared: Set = ["github.io", "gitlab.io", "vercel.app", "netlify.app", "pages.dev", "workers.dev", "web.app", "firebaseapp.com", "herokuapp.com", "myshopify.com", "blogspot.com",
                                      "wordpress.com", "wixsite.com", "webflow.io", "onrender.com", "fly.dev", "substack.com", "azurewebsites.net", "notion.site", "appspot.com", "framer.website", "replit.app", "asso.fr", "blogspot.com.au", "blogspot.co.uk", "square.site", "tistory.com", "zendesk.com", "wixstudio.io", "weebly.com", "carrd.co", "gitbook.io", "amazonaws.com", "cloudfront.net", "example.com"]

    /// The part of a host name one company owns. `x.co.uk` and `x.com.au` keep three labels; short names such as `app.fly.io` do too, which only makes Sabai stricter.
    static func site(_ host: String) -> String {
        let labels = host.lowercased().split(separator: ".").map(String.init)
        guard labels.count >= 2 else { return "" }
        let two = labels.suffix(2).joined(separator: ".")
        let three = labels.suffix(3).joined(separator: ".")
        if shared.contains(three), labels.count >= 4 { return labels.suffix(4).joined(separator: ".") }
        if shared.contains(two), labels.count >= 3 { return labels.suffix(two == "amazonaws.com" ? labels.count : 3).joined(separator: ".") }
        return labels.suffix(labels.count >= 3 && labels[labels.count - 1].count == 2 && labels[labels.count - 2].count <= 3 ? 3 : 2).joined(separator: ".")
    }

    /// "Netflix" and netflix.com, exactly. A mail can carry any name, and net-flix.com or netflix.xyz may be anyone's, so those show the address first.
    static func owns(_ name: String, host: String) -> Bool {
        let words = name.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init)
        guard words.joined().count >= 3 else { return false }
        return [words.joined(), words.joined(separator: "-")].contains { ["\($0).com", "\($0).example.com"].contains(site(host)) }
    }
}
