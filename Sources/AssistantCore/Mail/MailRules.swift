import Foundation

/// Categories, amounts and cadence. Patterns keep matching Korean and English mail.
enum MailRules {
    static let categories: [(name: String, pattern: String)] = [   // first match wins
        ("trial_ending", #"(무료\s*)?체험.{0,12}(종료|만료)|trial.{0,20}(end|expir)"#),
        ("price_change", #"(가격|요금|이용료).{0,6}(인상|변경)|price (increase|change)"#),
        ("refund", #"환불|refund"#),
        ("points_expiring", #"(포인트|마일리지|적립금|쿠폰).{0,12}(소멸|만료)|points?.{0,10}expir"#),
        ("subscription", #"정기\s*결제|자동\s*결제|구독|멤버십|갱신|renew|subscription|membership"#),
        ("receipt", #"결제\s*(완료|내역|확인|안내)|영수증|구매\s*내역|주문\s*(완료|확인)|청구서|receipt|invoice|your (order|payment)"#),
    ]
    /// What Gmail is asked for, so the scan never opens the rest of the mailbox. `classify` then decides by the subject.
    /// ponytail: Gmail matches whole words, so Korean words count anywhere in the mail; a mail with none of these words is missed.
    static let gmailQuery = "{category:purchases "
        + ["trial", "price", "refund", "refunded", "points", "renew", "renews", "renewal", "renewed", "subscription", "membership",
           "receipt", "invoice", "order", "payment"].map { "subject:\($0) " }.joined()
        + "체험 가격 요금 이용료 환불 포인트 마일리지 적립금 쿠폰 결제 정기결제 자동결제 구독 멤버십 갱신 영수증 구매내역 주문 청구서}"

    static let labels: [(id: String, text: String)] = [
        ("subscription", "Subscriptions"), ("trial_ending", "Trials ending"), ("price_change", "Price changes"),
        ("refund", "Refunds"), ("points_expiring", "Points and coupons expiring"), ("receipt", "Other payments"),
    ]
    static func label(_ id: String) -> String? { labels.first { $0.id == id }?.text }

    private static let compiled = categories.map { ($0.name, try! NSRegularExpression(pattern: $0.pattern)) }
    private static let amount = try! NSRegularExpression(pattern: #"(?:₩|KRW)\s?([\d,]{3,})|(?<![\d,])([\d,]{3,})\s?원|(?:(?<![A-Za-z])(?<!\b(?:AU|CA|NZ|HK|SG|MX|TW)\s)\$|(?<=\bUS)\$|\bUSD\s?)(\d[\d,]*+(?:\.\d{2})?+)(?!\s?(?:CAD|AUD|HKD|SGD|NZD|MXN|TWD)\b)"#)

    /// An amount in another dollar currency anywhere: the bare "$2.60" next to it is in that currency too.
    private static let otherDollar = try! NSRegularExpression(pattern: #"(?<![A-Za-z])(?:A|AU|C|CA|NZ|HK|S|SG|MX|TW)\s?\$\s?\d|\b(?:CAD|AUD|HKD|SGD|NZD|MXN|TWD)\s?\$?\s?\d|\d\s?(?:CAD|AUD|HKD|SGD|NZD|MXN|TWD)\b"#)

    static func classify(_ text: String) -> String? {
        let lowered = text.lowercased()
        let range = NSRange(lowered.startIndex..., in: lowered)
        return compiled.first { $0.1.firstMatch(in: lowered, range: range) != nil }?.0
    }

    /// First currency-looking number wins: "₩17,000" or "$9.99".
    static func findAmount(_ text: String) -> String? {
        let ns = text as NSString
        guard let m = amount.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) else { return nil }
        func group(_ i: Int) -> String? { m.range(at: i).location == NSNotFound ? nil : ns.substring(with: m.range(at: i)) }
        if let usd = group(3) { return otherDollar.firstMatch(in: text, range: NSRange(location: 0, length: ns.length)) == nil ? "$" + usd : nil }
        return (group(1) ?? group(2)).map { "₩" + $0 }
    }

    /// "₩12,000" -> (.won, 12000); "$12.99" -> (.usd, 12.99); nil when absent or unreadable.
    static func money(_ amount: String?) -> (currency: Currency, value: Decimal)? {
        guard let amount, let first = amount.first else { return nil }
        let digits = String(amount.dropFirst()).replacingOccurrences(of: ",", with: "")
        guard !digits.isEmpty, digits.count <= 18, digits.allSatisfy({ $0.isASCII && ($0.isNumber || $0 == ".") }), let value = Decimal(string: digits, locale: nil) else { return nil }
        return first == "$" ? (.usd, value) : first == "₩" ? (.won, value) : nil
    }
    enum Currency { case won, usd }

    /// Median gap between sorted dates, in whole days per gap, as weekly / monthly / yearly.
    static func cadence(_ dates: [Date]) -> String? {
        guard dates.count >= 2 else { return nil }
        let sorted = dates.sorted()
        let gaps = zip(sorted, sorted.dropFirst()).map { floor($1.timeIntervalSince($0) / 86400) }.sorted()
        let gap = gaps.count % 2 == 1 ? gaps[gaps.count / 2] : (gaps[gaps.count / 2 - 1] + gaps[gaps.count / 2]) / 2
        for (name, low, high) in [("Weekly", 6.0, 8.0), ("Monthly", 25.0, 35.0), ("Yearly", 350.0, 380.0)] where low <= gap && gap <= high { return name }
        return nil
    }
}
