import Foundation

/// A date and time found in a mail, only when it is unambiguous. Always made by code, never by the AI.
enum EventGuess {
    private static let twelveHour = try! NSRegularExpression(pattern: #"\b(\d{1,2})(?::(\d{2}))?\s?([ap])\.?m\b"#, options: .caseInsensitive)
    private static let twentyFourHour = try! NSRegularExpression(pattern: #"\b([01]?\d|2[0-3]):([0-5]\d)\b"#)

    /// Korean time words (오전, 오후, 3시), a time zone or a UTC offset: a clock time next to these is not the Mac's local time.
    private static let unsure = try! NSRegularExpression(pattern: #"오전|오후|\d\s?시|\b(UTC|GMT|[ECMP][SD]?T|KST|JST|CES?T|BST|IST|SGT|HKT|PHT|AE[SD]T|AC[SD]T|AWST|NZ[SD]T|MSK|EEST?|WES?T|PKT|WIB|AKST|AKDT|HST)\b|\b(Pacific|Eastern|Central|Mountain|Atlantic|Alaska|Hawaii)\b|\d\s?(?:[ap]\.?m\.?)?\s+(?:in\s+)?[A-Za-z]+(?:\s[A-Za-z]+)?\s(?:standard\s|daylight\s)?time\b|\d:\d{2}\s?(?:[ap]\.?m\.?)?\s?(?:Z\b|[+-]\d{2}:?\d{2}\b)"#, options: .caseInsensitive)
    private static let weekdays = ["sunday", "monday", "tuesday", "wednesday", "thursday", "friday", "saturday"]

    /// The line before a quoted mail ("On … wrote:", "… 님이 작성:"). It and everything after it is an older mail, whose dates are not this mail's.
    private static let quote = #"\bOn (?:(?!\bOn ).){5,200}?\bwrote:|\d{4}년 \d{1,2}월 \d{1,2}일(?:(?!\d{4}년).){1,200}?작성:"#

    /// The start time when the text holds exactly one date (from today on) and exactly one time of day, and says nothing about zones.
    /// With exactly one weekday and no date ("Thursday at 3 PM"): the next such day after the mail arrived, if that is still ahead.
    static func find(in mail: String, now: Date, received: Date? = nil, calendar: Calendar) -> Date? {
        let text = mail.range(of: quote, options: .regularExpression).map { String(mail[..<$0.lowerBound]) } ?? mail
        guard unsure.firstMatch(in: text, range: NSRange(location: 0, length: (text as NSString).length)) == nil else { return nil }
        let times = clockTimes(in: text)
        guard times.count == 1, let time = times.first, let day = day(in: text, now: now, received: received, calendar: calendar),
              let start = calendar.date(bySettingHour: time / 60, minute: time % 60, second: 0, of: day) else { return nil }
        return start
    }

    private static func day(in text: String, now: Date, received: Date?, calendar: Calendar) -> Date? {
        let days = Set(WatchEvents.candidates(in: text, today: now, calendar: calendar))
        if days.count == 1 { return days.first }
        let named = Set(weekdays.indices.filter { text.range(of: "\\b\(weekdays[$0])\\b", options: [.regularExpression, .caseInsensitive]) != nil })
        guard days.isEmpty, named.count == 1, let weekday = named.first, let received else { return nil }
        let first = calendar.startOfDay(for: received)
        let next = (1...7).compactMap { calendar.date(byAdding: .day, value: $0, to: first) }.first { calendar.component(.weekday, from: $0) == weekday + 1 }
        return next.flatMap { $0 >= calendar.startOfDay(for: now) ? $0 : nil }   // the time of day is checked against now by the caller's card
    }

    /// Minutes after midnight.
    private static func clockTimes(in text: String) -> Set<Int> {
        var found = Set<Int>()
        let mutable = NSMutableString(string: text)
        for m in twelveHour.matches(in: text, range: NSRange(location: 0, length: mutable.length)).reversed() {
            let hour = Int(mutable.substring(with: m.range(at: 1))) ?? 0
            let minute = m.range(at: 2).location == NSNotFound ? 0 : Int(mutable.substring(with: m.range(at: 2))) ?? 0
            let pm = mutable.substring(with: m.range(at: 3)).lowercased() == "p"
            if (1...12).contains(hour), minute < 60 { found.insert((hour % 12 + (pm ? 12 : 0)) * 60 + minute) }
            mutable.replaceCharacters(in: m.range, with: " ")
        }
        let rest = mutable as String
        for m in twentyFourHour.matches(in: rest, range: NSRange(location: 0, length: (rest as NSString).length)) {
            found.insert(((Int((rest as NSString).substring(with: m.range(at: 1))) ?? 0) * 60) + (Int((rest as NSString).substring(with: m.range(at: 2))) ?? 0))
        }
        return found
    }

    static func nextHour(after date: Date, calendar: Calendar) -> Date {
        calendar.dateInterval(of: .hour, for: date)?.end ?? date.addingTimeInterval(3600)
    }

    /// The subject without "Re:" and "Fwd:", cleaned like every title made from mail text.
    static func title(from subject: String) -> String {
        var title = WatchText.clean(subject, max: 100)
        while let range = title.range(of: #"^(re|fwd?)\s*:\s*"#, options: [.regularExpression, .caseInsensitive]) { title.removeSubrange(range) }
        return title.isEmpty ? "New event" : title
    }
}
