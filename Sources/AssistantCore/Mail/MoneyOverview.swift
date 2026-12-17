import Foundation

/// The numbers on the money card, computed by code from the scanned mails (never by the AI).
public struct MoneyOverview: Equatable {
    public let paidThisMonth: [String]   // one entry per currency, e.g. "$24.98"
    public let subscriptions: [Subscription]   // likely, and still running as far as the mail shows
    public let ended: Int   // repeated payments that stopped coming
    public var recurringMails: [MailItem] { subscriptions.map(\.mail) }   // the latest mail from each
    public var recurringCount: Int { recurringMails.count }
    public let trials: [MailItem]
    public let priceChanges: [MailItem]
    public let refunds: [MailItem]
    public let paidWithoutAmount: Int   // paid mails this month with no amount in a currency Sabai reads ($, ₩)
    public let skipped: Int   // mails too large to read: not counted
    public let asOf: Date   // the mail was read up to here
    let builtAt: Date
    public let items: [MailItem]         // every mail behind the numbers, newest first

    public init(items: [MailItem], now: Date = Date(), calendar: Calendar = .current, skipped: Int = 0, asOf: Date? = nil) {
        self.skipped = skipped
        self.asOf = asOf ?? now
        builtAt = now
        paidWithoutAmount = items.filter { $0.isPayment && calendar.isDate($0.date, equalTo: now, toGranularity: .month) && MailRules.money($0.amount) == nil }.count
        let thisMonth = MoneyReport.spending(items) { calendar.isDate($0.date, equalTo: now, toGranularity: .month) ? "now" : "" }
            .first { $0.key == "now" }?.total
        paidThisMonth = [thisMonth?.usd.map { Self.format($0, symbol: "$", places: 2) }, thisMonth?.won.map { Self.format($0, symbol: "₩", places: 0) }].compactMap { $0 }
        let repeated = MoneyReport.recurring(items).map { [goodbyes = items.filter(\.saysCancelled)] in Subscription($0, goodbyes: goodbyes, calendar) }
        subscriptions = repeated.filter { !$0.ended(asOf: asOf ?? now, calendar) }
        ended = repeated.count - subscriptions.count
        trials = items.filter { $0.category == "trial_ending" }
        priceChanges = items.filter { $0.category == "price_change" }
        refunds = items.filter { $0.category == "refund" }
        self.items = items.sorted { $0.date > $1.date }
    }

    /// The same mail, counted for the month of `date`.
    func forMonth(of date: Date, calendar: Calendar) -> MoneyOverview {
        calendar.isDate(builtAt, equalTo: date, toGranularity: .month) ? self : MoneyOverview(items: items, now: date, calendar: calendar, skipped: skipped, asOf: asOf)
    }

    static func format(_ value: Decimal, symbol: String, places: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.groupingSeparator = ","
        f.usesGroupingSeparator = true
        f.minimumFractionDigits = places
        f.maximumFractionDigits = places
        return symbol + (f.string(from: value as NSDecimalNumber) ?? "\(value)")
    }
}
