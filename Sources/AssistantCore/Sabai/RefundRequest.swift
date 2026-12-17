import Foundation

extension MailItem {
    /// A payment mail from the last 30 days that Gmail can answer. Older payments are rarely refunded, so no button is offered for them.
    public func canAskRefund(now: Date = Date()) -> Bool {
        ["subscription", "receipt"].contains(category) && !id.isEmpty && now.timeIntervalSince(arrived) <= 30 * 86400
    }
}

/// A refund request written by code from what the mail says. It asks; it never claims a refund is owed.
enum RefundRequest {
    /// Where a person may read the answer: the mail's reply address, else its sender. Nil when both refuse replies.
    /// The note is shown when the reply address is on another site than the sender.
    static func address(_ source: ReplySource) -> (address: String, note: String?)? {
        if takesReplies(source.replyTo) {
            let (reply, from) = (host(source.replyTo), host(source.address))
            let known = ManageLink.sameSite(host: reply, origin: from) || ManageLink.sameSite(host: from, origin: reply)
            return (source.replyTo, known ? nil : "Check this address. It is the reply address in the mail, but the mail came from \(WatchText.clean(source.address, max: 100)).")
        }
        return takesReplies(source.address) ? (source.address, nil) : nil
    }

    static func takesReplies(_ address: String) -> Bool {
        address.matches(#"^[^@\s]+@[^@\s]+\z"#) && !address.matches(#"(no|not|never|dont)[._-]?repl(y|ies)|mailer-daemon|^bounces?\b"#, .caseInsensitive)
    }

    static func body(_ item: MailItem, to name: String, from me: String, timeZone: TimeZone) -> String {
        let paid = item.amount.map { "the payment of \($0)" } ?? "the payment"
        return ReplyMessage.letter("I am writing about \(paid) in your mail of \(day(item.date, timeZone)). I would like to ask for a refund.\n\n"
            + "Please tell me if this is possible and what you need from me.", to: name, from: me)
    }

    /// Asks the company to end the subscription. It does not say that it is cancelled.
    static func cancelBody(_ item: MailItem, to name: String, from me: String, timeZone: TimeZone) -> String {
        ReplyMessage.letter("I am writing about my subscription in your mail of \(day(item.date, timeZone)). I would like to cancel it. Please do not renew it or charge me again.\n\n"
            + "Please confirm the cancellation and tell me the day it ends.", to: name, from: me)
    }

    private static func day(_ date: Date, _ timeZone: TimeZone) -> String {
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.timeZone = timeZone; day.dateFormat = "MMMM d, yyyy"
        return day.string(from: date)
    }

    private static func host(_ address: String) -> String { address.split(separator: "@").last.map { $0.lowercased() } ?? "" }
}
