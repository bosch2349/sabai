import Foundation

/// One mail that looks like money news (payment, trial ending, price change, refund, expiring points).
public struct MailItem: Equatable {
    public var category: String
    public var date: Date
    public var sender: String
    public var name: String
    public var subject: String
    public var amount: String?
    public var snippet: String
    public var link: String?
    public var received: Date?   // when Gmail received it (internalDate); the Date header is the sender's word
    public var trialEnd: String?   // yyyy-MM-dd: the one end date the first 5,000 characters of a trial mail name; nil when none or several
    public var trialLast: String?  // yyyy-MM-dd: the last date it names, so an unclear mail is not forgotten while that day is ahead
    public var renews: String?     // yyyy-MM-dd: the next payment, when the mail names one day for it
    public var id = ""   // the Gmail message id; empty when the mail was not read from Gmail

    /// When the mail reached the inbox, as far as is known.
    public var arrived: Date { received ?? date }

    /// nil when the subject matches no category or the Date header is missing or invalid.
    public static func parse(_ raw: Data) -> MailItem? {
        let message = MimeParser.parse(raw)
        let subject = HeaderDecoding.decode(message.header("subject"))
        guard let category = MailRules.classify(subject), let date = MailDate.parse(message.header("date")) else { return nil }
        let from = MailAddress.parseHeader(message.header("from"))
        let body = PyText.prefix(bodyText(message), 5000)
        let sender = from.address.lowercased()
        var item = MailItem(category: category, date: date, sender: sender, name: from.name.isEmpty ? from.address : from.name,
                            subject: subject, amount: MailRules.findAmount(subject) ?? MailRules.findAmount(body),
                            snippet: PyText.prefix(PyText.flatten(body), 300), link: ManageLink.find(in: message, sender: sender))
        if category == "trial_ending" { (item.trialEnd, item.trialLast) = endDays(subject + " " + body, mailed: date) }
        if item.isPayment { item.renews = renewalDay(PyText.prefix(subject, 500) + " " + body, mailed: date) }
        return item
    }

    /// Counted from the day the mail was written, in UTC: a day is a day wherever the Mac is.
    private static func endDays(_ text: String, mailed: Date) -> (only: String?, last: String?) {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let days = Set(WatchEvents.candidates(in: text, today: mailed, calendar: utc)).map { WatchEvents.iso($0, utc) }
        return (days.count == 1 ? days.first : nil, days.max())
    }

    /// The plain-text part, else the first text part (HTML is stripped to its visible text).
    static func bodyText(_ message: MimePart) -> String {
        let texts = message.walk().filter { $0.mainType == "text" }
        guard let part = texts.first(where: { $0.subType == "plain" }) ?? texts.first else { return "" }
        return part.subType == "html" ? HTMLText.toText(part.text()) : PyText.collapse(part.text())
    }
}
