import Foundation

/// A company that takes the money for other services. Such a subscription ends on the store's own page, not on the service's website.
public enum BillingStore: Equatable {
    case appStore, googlePlay, payPal

    static func of(_ sender: String) -> BillingStore? {
        switch sender {
        case "no_reply@email.apple.com": return .appStore
        case "googleplay-noreply@google.com": return .googlePlay
        default: return sender.matches(#"[@.]paypal\.[a-z]{2,3}(\.[a-z]{2})?$"#) ? .payPal : nil   // also paypal.de, paypal.com.au
        }
    }

    public var name: String {
        switch self { case .appStore: return "App Store"; case .googlePlay: return "Google Play"; case .payPal: return "PayPal" }
    }

    /// From the companies' own help pages, checked 2026-12-14: Apple 118428, Google Play 7018481, PayPal help240.
    public var page: URL {
        switch self {
        case .appStore: return URL(string: "https://account.apple.com/account/manage/section/subscriptions")!
        case .googlePlay: return URL(string: "https://play.google.com/store/account/subscriptions")!
        case .payPal: return URL(string: "https://www.paypal.com/myaccount/autopay/")!
        }
    }
}

extension MailItem {
    public var store: BillingStore? { BillingStore.of(sender) }

    /// Who was paid: PayPal names the shop in the subject. Otherwise the sender.
    public var service: String {
        guard store == .payPal, let to = subject.range(of: "payment to ", options: .caseInsensitive) else { return name }
        let shop = subject[to.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " .!\"'"))
        return shop.isEmpty ? name : shop
    }

    /// One subscription: the sender, and for a store also the shop, or the price when the shop is not named.
    /// ponytail: two App Store subscriptions at the same price count as one; read the app's name once real receipts were checked.
    public var subscriptionKey: String {
        guard store != nil else { return sender }
        return sender + "|" + (service == name ? amount ?? "" : service.lowercased())
    }

    /// The mail says a subscription has ended, not that it will, may or could not.
    var saysCancelled: Bool {
        guard ["subscription", "receipt"].contains(category), subject.matches("cancel|해지|취소", .caseInsensitive) else { return false }   // the AI may have relabelled it
        return subject.matches(#"\b(subscription|membership)\b.{0,25}\bcancell?(ed\b|ation (is )?(complete|confirm))|(구독|멤버십|결제).{0,10}(해지|취소)(가|이)?\s*(완료|되었|됐)"#, .caseInsensitive)
            && !subject.matches(#"\b(will|may|can|not|never|fail\w*|if|unless|be|about|how)\b|예정|실패|불가"#, .caseInsensitive)
    }

    var isPayment: Bool { ["subscription", "receipt"].contains(category) && !saysCancelled }

    private static let renewal = try! NSRegularExpression(pattern: #"\b(?:renews?|renewal|next (?:payment|billing|charge|invoice)|(?:be|get) (?:charged|billed))\b|다음 (?:결제|청구)|갱신(?:일| ?예정)"#, options: .caseInsensitive)

    /// yyyy-MM-dd: the one day written right after words like "renews" or "next payment"; nil when none or several.
    static func renewalDay(_ text: String, mailed: Date) -> String? {
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let ns = text as NSString
        let days = renewal.matches(in: text, range: NSRange(location: 0, length: ns.length)).flatMap { m -> [Date] in
            let start = m.range.location + m.range.length
            let near = ns.substring(with: NSRange(location: start, length: min(60, ns.length - start)))
            let whole = start + 60 < ns.length ? near.split(separator: " ", omittingEmptySubsequences: false).dropLast().joined(separator: " ") : near   // never half a date
            return WatchEvents.candidates(in: whole, today: mailed, calendar: utc, within: 400).filter { $0 > mailed }
        }
        return Set(days).count == 1 ? WatchEvents.iso(days[0], utc) : nil
    }
}

/// A payment that repeats, as far as the mail shows. Dates and amounts are read by code, never by the AI.
public struct Subscription: Equatable {
    public let mail: MailItem      // the latest payment mail
    public let cadence: String     // Weekly, Monthly, Yearly
    public let next: String        // yyyy-MM-dd
    public let estimated: Bool     // the mail did not name the day: last payment plus one period
    public let cancelledOn: String?   // yyyy-MM-dd: a later mail says it was cancelled. Shown, not believed: it may be about another plan, or forged
    static let lateDays = 10       // a payment mail later than this means the subscription has probably stopped

    init(_ found: MoneyReport.Recurring, goodbyes: [MailItem] = [], _ calendar: Calendar) {
        mail = found.mail
        cadence = found.cadence
        next = found.mail.renews ?? WatchEvents.iso(Self.after(found.last, found.cadence, calendar), calendar)
        estimated = found.mail.renews == nil
        cancelledOn = goodbyes.filter { $0.arrived > found.mail.arrived && $0.subscriptionKey == found.mail.subscriptionKey }
            .max { $0.arrived < $1.arrived }.map { WatchEvents.iso($0.arrived, calendar) }
    }

    static func after(_ last: Date, _ cadence: String, _ calendar: Calendar) -> Date {
        let (unit, count): (Calendar.Component, Int) = cadence == "Weekly" ? (.day, 7) : cadence == "Yearly" ? (.year, 1) : (.month, 1)
        return calendar.date(byAdding: unit, value: count, to: last) ?? last
    }

    /// No payment mail although one was due.
    func ended(asOf: Date, _ calendar: Calendar) -> Bool {
        guard let due = WatchEvents.parseISO(next, calendar), let late = calendar.date(byAdding: .day, value: Self.lateDays, to: due) else { return false }
        return asOf > late
    }

    public var line: String {
        let day = WatchEvents.shortDay(next)
        return "\(cadence), " + (cancelledOn.map { "but a mail from \(WatchEvents.shortDay($0)) says it was cancelled." }
            ?? (estimated ? "next payment about \(day) (estimate)." : "next payment \(day), the mail says."))
            + (mail.store.map { " Paid through \($0 == .appStore ? "the " : "")\($0.name)." } ?? "")
    }
}
