import Foundation

/// RFC 2822 dates, following Python's email.utils.parsedate_to_datetime.
enum MailDate {
    private static let months = ["jan", "feb", "mar", "apr", "may", "jun", "jul", "aug", "sep", "oct", "nov", "dec"]
    private static let days: Set<String> = ["mon", "tue", "wed", "thu", "fri", "sat", "sun"]
    private static let zones: [String: Int] = ["UT": 0, "UTC": 0, "GMT": 0, "Z": 0, "AST": -400, "ADT": -300, "EST": -500, "EDT": -400,
                                               "CST": -600, "CDT": -500, "MST": -700, "MDT": -600, "PST": -800, "PDT": -700]

    /// nil when the date is missing or invalid. A date with no usable zone is read as local time, as Python's astimezone does.
    static func parse(_ text: String?) -> Date? {
        guard let text, let fields = fields(text) else { return nil }
        var calendar = Calendar(identifier: .gregorian)
        calendar.timeZone = fields.offset == nil ? TimeZone.current : TimeZone(identifier: "UTC")!   // offsets applied by hand: TimeZone caps at 18 h
        var parts = DateComponents(year: fields.year, month: fields.month, day: fields.day, hour: fields.hour, minute: fields.minute, second: fields.second)
        parts.calendar = calendar
        guard let date = calendar.date(from: parts),
              calendar.dateComponents([.year, .month, .day, .hour, .minute, .second], from: date) == parts.normalized else { return nil }
        return date.addingTimeInterval(-Double(fields.offset ?? 0))
    }

    private struct Fields { var year, month, day, hour, minute, second: Int; var offset: Int? }

    private static func fields(_ text: String) -> Fields? {
        var data = text.split(whereSeparator: { $0.unicodeScalars.allSatisfy(PyText.isSpace) }).map(String.init)
        guard let first = data.first else { return nil }
        if first.hasSuffix(",") || days.contains(first.lowercased()) { data.removeFirst() }
        else if let comma = first.lastIndex(of: ",") { data[0] = String(first[first.index(after: comma)...]) }
        if data.count == 3, case let stuff = data[0].split(separator: "-", omittingEmptySubsequences: false).map(String.init), stuff.count == 3 {
            data = stuff + data.dropFirst()
        }
        if data.count == 4 { splitZone(&data) }
        guard data.count >= 5 else { return nil }
        return build(day: data[0], month: data[1], year: data[2], time: data[3], zone: data[4])
    }

    private static func splitZone(_ data: inout [String]) {
        let s = data[3]
        let at = s.firstIndex(of: "+") ?? s.firstIndex(of: "-")
        if let at, at != s.startIndex { data[3] = String(s[..<at]); data.append(String(s[at...])) } else { data.append("") }
    }

    private static func build(day: String, month: String, year: String, time: String, zone: String) -> Fields? {
        var day = day, month = month.lowercased(), year = year
        if !months.contains(String(month.prefix(3))) || month.count < 3 { swap(&day, &month); month = month.lowercased() }
        guard let m = months.firstIndex(of: String(month.prefix(3))), month.count >= 3 else { return nil }
        day = day.trimmingCharacters(in: CharacterSet(charactersIn: ","))
        guard let d = Int(day), var y = Int(year.trimmingCharacters(in: CharacterSet(charactersIn: ","))) else { return nil }
        if y < 100 { y += y > 68 ? 1900 : 2000 }
        let t = time.replacingOccurrences(of: ".", with: ":").split(separator: ":", omittingEmptySubsequences: false).compactMap { Int($0) }
        guard t.count == 2 || t.count == 3, t.count == time.replacingOccurrences(of: ".", with: ":").split(separator: ":", omittingEmptySubsequences: false).count else { return nil }
        guard let zoneOffset = offset(zone) else { return nil }
        return Fields(year: y, month: m + 1, day: d, hour: t[0], minute: t[1], second: t.count == 3 ? t[2] : 0, offset: zoneOffset.seconds)
    }

    /// nil: the zone is out of range, so the whole date is invalid (Python drops that mail).
    /// seconds nil: no usable zone (unknown name or "-0000"), read as local time.
    private static func offset(_ zone: String) -> (seconds: Int?, Void)? {
        let upper = zone.uppercased()
        var value = zones[upper] ?? Int(upper)
        if value == nil, upper.dropFirst(upper.hasPrefix("+") || upper.hasPrefix("-") ? 1 : 0).allSatisfy(\.isASCIINumber), upper.contains(where: \.isASCIINumber) { return nil }   // a number too big for Int
        if let v = value, !(-2399...2399).contains(v) { return nil }
        if value == 0, upper.hasPrefix("-") { value = nil }
        guard let v = value else { return (nil, ()) }
        let seconds = (v < 0 ? -1 : 1) * ((abs(v) / 100) * 3600 + (abs(v) % 100) * 60)
        return abs(seconds) < 86400 ? (seconds, ()) : nil
    }
}

private extension DateComponents {
    /// Same fields without the calendar, for comparing against a round trip.
    var normalized: DateComponents { DateComponents(year: year, month: month, day: day, hour: hour, minute: minute, second: second) }
}

private extension Character {
    var isASCIINumber: Bool { isASCII && isNumber }
}
