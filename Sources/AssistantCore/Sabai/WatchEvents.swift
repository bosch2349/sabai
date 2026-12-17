import Foundation

/// Mail text is untrusted: no control or format characters (bidi overrides), no line breaks, capped.
enum WatchText {
    static func clean(_ text: String, max: Int) -> String {
        var view = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            switch s.properties.generalCategory {
            case .control, .format, .lineSeparator, .paragraphSeparator: view.append(" ")
            default: view.append(s)
            }
        }
        return PyText.strip(PyText.prefix(PyText.flatten(String(view)), max))
    }
}

public enum WatchDomain {
    /// Muting these would silence everyone who mails from them.
    static let shared: Set<String> = ["gmail.com", "naver.com", "daum.net", "hanmail.net", "kakao.com", "nate.com", "outlook.com",
                                      "hotmail.com", "yahoo.com", "icloud.com", "me.com", "github.io"]

    /// 'netflix.com', 'info@mail.netflix.com' or 'https://netflix.com/x' -> 'netflix.com'; nil for a shared domain or no domain.
    public static func normalized(_ text: String) -> String? {
        let lowered = PyText.strip(text).lowercased().replacingOccurrences(of: #"^[a-z]+://"#, with: "", options: .regularExpression)
        let host = lowered.split(separator: "/", omittingEmptySubsequences: false).first.flatMap { $0.split(separator: "@", omittingEmptySubsequences: false).last }.map(String.init) ?? ""
        guard host.matches(#"^[a-z0-9-]+(\.[a-z0-9-]+)+$"#) else { return nil }
        let domain = ManageLink.baseDomain(host)
        return ManageLink.isUsableDomain(domain) && !shared.contains(domain) ? domain : nil
    }
}

/// Port of watch.py's reading part: what one new mail means.
enum WatchEvents {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let numeric = try! NSRegularExpression(pattern: #"(20\d\d)\s*[.\-/년]\s*(\d{1,2})\s*[.\-/월]\s*(\d{1,2})"#)
    private static let korean = try! NSRegularExpression(pattern: #"(?<![\d.])(\d{1,2})월\s*(\d{1,2})일"#)
    private static let english = try! NSRegularExpression(pattern: #"\b(jan|feb|mar|apr|may|jun|jul|aug|sep|oct|nov|dec)[a-z]*\.?\s+(\d{1,2})(?!\d)(?:,\s*(20\d\d))?"#, options: .caseInsensitive)

    static func day(_ y: Int, _ m: Int, _ d: Int, _ calendar: Calendar) -> Date? {
        guard let date = calendar.date(from: DateComponents(year: y, month: m, day: d)) else { return nil }
        let back = calendar.dateComponents([.year, .month, .day], from: date)
        return back.year == y && back.month == m && back.day == d ? date : nil   // Feb 30 is not March 2
    }

    static func iso(_ date: Date, _ calendar: Calendar) -> String {
        let c = calendar.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", c.year ?? 0, c.month ?? 0, c.day ?? 0)
    }

    static func parseISO(_ text: String, _ calendar: Calendar) -> Date? {
        let parts = text.split(separator: "-").compactMap { Int($0) }
        return parts.count == 3 ? day(parts[0], parts[1], parts[2], calendar) : nil
    }

    private static func numbers(_ re: NSRegularExpression, _ text: String) -> [[Int?]] {
        let ns = text as NSString
        return re.matches(in: text, range: NSRange(location: 0, length: ns.length)).map { m in
            (1..<m.numberOfRanges).map { i in m.range(at: i).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: i))) }
        }
    }

    /// The date in the mail on or after today and within 120 days: 2026-12-20, 2026.12.20, 2026년 12월 20일, 12월 20일, Dec 20(, 2026).
    /// Only when the mail holds exactly one such date: "Sent on Dec 13. Trial ends Dec 20" does not say which one is the end.
    static func endDate(in text: String, today: Date, calendar: Calendar) -> Date? {
        let all = Set(candidates(in: text, today: today, calendar: calendar))
        return all.count == 1 ? all.first : nil
    }

    /// Every such date, in the order they appear.
    static func candidates(in text: String, today: Date, calendar: Calendar, within days: Int = 120) -> [Date] {
        var found: [(year: Int?, month: Int, day: Int)] = numbers(numeric, text).compactMap { n in
            guard let y = n[0], let m = n[1], let d = n[2] else { return nil }
            return (y, m, d)
        }
        found += numbers(korean, text).compactMap { n in n[0].flatMap { m in n[1].map { (nil, m, $0) } } }
        let ns = text as NSString
        for m in english.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            guard let month = months.firstIndex(of: ns.substring(with: m.range(at: 1)).lowercased()), let d = Int(ns.substring(with: m.range(at: 2))) else { continue }
            found.append((m.range(at: 3).location == NSNotFound ? nil : Int(ns.substring(with: m.range(at: 3))), month + 1, d))
        }
        let received = calendar.startOfDay(for: today)
        let thisYear = calendar.component(.year, from: received)
        let limit = calendar.date(byAdding: .day, value: days, to: received) ?? received
        return found.compactMap { (y, m, d) -> Date? in
            guard var date = day(y ?? thisYear, m, d, calendar) else { return nil }
            if y == nil, date < received { guard let next = day(thisYear + 1, m, d, calendar) else { return nil }; date = next }
            return received <= date && date <= limit ? date : nil
        }
    }

    static func when(daysLeft: Int) -> String {
        daysLeft == 0 ? "today" : "in \(daysLeft) day\(daysLeft == 1 ? "" : "s")"
    }

    static func mention(_ amount: String?) -> String { amount.map { " — the mail mentions \($0)" } ?? "" }

    /// "Dec 15" from "2026-12-15".
    static func shortDay(_ iso: String) -> String {
        let parts = iso.split(separator: "-").compactMap { Int($0) }
        guard parts.count == 3, (1...12).contains(parts[1]) else { return iso }
        return "\(months[parts[1] - 1].capitalized) \(parts[2])"
    }

    static func trialText(name: String, daysLeft: Int, day: String, amount: String?) -> String {
        "\(name) free trial ends \(when(daysLeft: daysLeft)) (\(shortDay(day)))\(mention(amount))"
    }

    struct Found {
        var alerts: [WatchAlert] = []
        var reminders: [(reminder: WatchReminder, hit: MailHit)] = []
        var unreadTrial: String?   // set for a trial mail with no single end date: its key
    }

    /// How a mail's sender is shown. The domain comes from the whole host; only the shown text is shortened, from the left,
    /// so a long host cannot make "aaaa….netflix.com" out of "aaaa.netflix.com.evil.test".
    private static func who(_ item: MailItem) -> (name: String, domain: String?, hit: MailHit) {
        let address = item.sender.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? ""
        let tooLong = address.count > 253
        let full = WatchText.clean(address, max: 255)
        let host = tooLong ? full.prefix(39) + "…" : full.count > 40 ? "…" + full.suffix(39) : full   // not a real host: no domain, nothing that ends like a company
        let hit = MailHit(sender: WatchText.clean(item.name, max: 60), address: WatchText.clean(item.sender, max: 100), date: item.date,
                          subject: WatchText.clean(item.subject, max: 120), snippet: "")
        return ("\(WatchText.clean(item.name, max: 30)) (\(host.isEmpty ? "unknown sender" : host))",   // display names are spoofable
                full.isEmpty || tooLong ? nil : ManageLink.baseDomain(full), hit)
    }

    /// The same mail has the same key in the money scan and in the watch, so it is counted once.
    static func unreadKey(_ item: MailItem) -> String { "\(WatchText.clean(item.sender, max: 100)) \(WatchText.clean(item.subject, max: 120))" }

    /// The reminder for a trial that ends on `day` (yyyy-MM-dd).
    static func trialReminder(_ item: MailItem, day: String) -> (reminder: WatchReminder, hit: MailHit) {
        let w = who(item)
        return (WatchReminder(key: "\(w.name)|trial|\(day)", name: w.name, day: day, amount: item.amount, domain: w.domain ?? ""), w.hit)
    }

    /// Alerts to tell now, and trial ends to remind about later, for one new mail.
    static func events(from raw: Data, today: Date, calendar: Calendar) -> Found {
        guard let item = MailItem.parse(raw) else { return Found() }
        let (name, domain, hit) = who(item)
        var utc = Calendar(identifier: .gregorian)
        utc.timeZone = TimeZone(identifier: "UTC") ?? .current
        let received = iso(item.date, utc)
        let price = item.amount.map { " — \($0)" } ?? ""
        func alert(_ key: String, _ text: String) -> Found { Found(alerts: [WatchAlert(key: key, text: text, domain: domain, hit: hit)]) }
        switch item.category {
        case "trial_ending":
            guard let day = item.trialEnd, let end = parseISO(day, calendar), end >= calendar.startOfDay(for: today) else {
                var notice = alert("\(name)|trial|\(received)", "\(name) free trial ending notice arrived\(price)")
                notice.unreadTrial = item.trialEnd == nil ? unreadKey(item) : nil
                return notice
            }
            return Found(reminders: [trialReminder(item, day: day)])
        case "price_change": return alert("\(name)|price|\(received)", "\(name) price change notice\(price)")
        case "subscription", "receipt": return alert("\(name)|paid|\(received)|\(item.amount ?? "")", "New payment: \(name)\(price)")
        default: return Found()
        }
    }
}
