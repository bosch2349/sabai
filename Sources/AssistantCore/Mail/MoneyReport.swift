import Foundation

/// Totals and the report text. Same structure and numbers as the Python report, in English.
public enum MoneyReport {
    static let spendNote = "Simple sum of the amounts written in the mails; two mails for one payment count twice; refunds not deducted"

    /// Text from a mail (name, sender, subject, domain) made safe for the Markdown report: control and bidi characters
    /// dropped, bare URLs broken, and Markdown characters escaped, so a sender cannot plant a link, image or table cell.
    static func safe(_ text: String) -> String {
        var out = ""
        for scalar in text.unicodeScalars {
            switch scalar.value {
            case 0..<0x20, 0x7F...0x9F, 0x200E, 0x200F, 0x202A...0x202E, 0x2066...0x2069: continue
            case _ where "\\|[]<>*_`".unicodeScalars.contains(scalar): out += "\\"; out.unicodeScalars.append(scalar)
            default: out.unicodeScalars.append(scalar)
            }
        }
        return out.replacingOccurrences(of: "://", with: ": //").replacingOccurrences(of: "www.", with: "www. ", options: .caseInsensitive)
    }

    /// A validated link, with the characters Markdown reads as syntax percent-encoded.
    static func safeURL(_ url: String) -> String {
        url.unicodeScalars.map { "\\|[]<>*`()".unicodeScalars.contains($0) ? String(format: "%%%02X", $0.value) : String($0) }.joined()
    }

    struct Total { var won: Decimal?; var usd: Decimal? }

    /// Paid mail (subscription, receipt) amounts summed per key, in first-seen order.
    static func spending(_ items: [MailItem], key: (MailItem) -> String) -> [(key: String, total: Total)] {
        var out: [(key: String, total: Total)] = []
        for item in items where item.isPayment {
            guard let paid = MailRules.money(item.amount) else { continue }
            let k = key(item)
            let i = out.firstIndex { $0.key == k } ?? { out.append((k, Total())); return out.count - 1 }()
            if paid.currency == .won { out[i].total.won = (out[i].total.won ?? 0) + paid.value }
            else { out[i].total.usd = (out[i].total.usd ?? 0) + paid.value }
        }
        return out
    }

    private static func grouped(_ value: Decimal, places: Int) -> String {
        let f = NumberFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.numberStyle = .decimal
        f.usesGroupingSeparator = true
        f.groupingSeparator = ","
        f.groupingSize = 3
        f.minimumFractionDigits = places
        f.maximumFractionDigits = places
        f.roundingMode = .halfEven
        return f.string(from: value as NSDecimalNumber) ?? "\(value)"
    }

    static func spendCells(_ total: Total) -> String {
        "\(total.won.map { "₩" + grouped($0, places: 0) } ?? "-") | \(total.usd.map { "$" + grouped($0, places: 2) } ?? "-")"
    }

    static func manageLinks(_ items: [MailItem]) -> [(domain: String, url: String)] {
        var links: [String: (String, String)] = [:]
        for item in stableSorted(items, by: { $0.date < $1.date }) where item.link != nil {   // latest mail wins
            links[item.sender] = (item.sender.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? "", item.link!)
        }
        return links.values.sorted { $0.0 == $1.0 ? PyText.less($0.1, $1.1) : PyText.less($0.0, $1.0) }.map { (domain: $0.0, url: $0.1) }
    }

    static func stableSorted<T>(_ items: [T], by less: (T, T) -> Bool) -> [T] {
        items.enumerated().sorted { less($0.element, $1.element) || (!less($1.element, $0.element) && $0.offset < $1.offset) }.map(\.element)
    }

    struct Recurring { var name, sender, cadence: String; var count: Int; var amount: String; var last: Date; var mail: MailItem }

    /// Weekly, monthly or yearly, from the payment dates, else from a renewal date the latest mail names. Two mails for one payment count once.
    /// Receipts alone need a price that comes back: three orders of different prices are shopping.
    private static func rhythm(_ group: [MailItem], _ last: MailItem) -> String? {
        var dates: [Date] = []
        for date in group.map(\.date).sorted() where date.timeIntervalSince(dates.last ?? .distantPast) > 36 * 3600 { dates.append(date) }
        let repeats = group.contains { $0.category == "subscription" } || Set(group.map(\.amount)).count < group.count
        if repeats, let found = MailRules.cadence(dates) { return found }
        // One mail is enough only for a year: the next one is not due yet. A monthly one would have come again.
        return last.renews.flatMap { WatchEvents.parseISO($0, .current) }.flatMap { MailRules.cadence([last.date, $0]) == "Yearly" ? "Yearly" : nil }
    }

    /// Repeated subscription/receipt mails on a weekly, monthly or yearly rhythm, newest first: one row per subscription.
    static func recurring(_ items: [MailItem]) -> [Recurring] {
        var order: [String] = [], groups: [String: [MailItem]] = [:]
        for item in items where item.isPayment {
            if groups[item.subscriptionKey] == nil { order.append(item.subscriptionKey) }
            groups[item.subscriptionKey, default: []].append(item)
        }
        let rows: [Recurring] = order.compactMap { key in
            let group = groups[key]!
            var last = group[0]
            for item in group where item.date > last.date { last = item }
            return rhythm(group, last).map { Recurring(name: last.service, sender: last.sender, cadence: $0, count: group.count, amount: last.amount ?? "-", last: last.date, mail: last) }
        }
        return stableSorted(rows) { $0.last > $1.last }
    }

    private static func day(_ date: Date, _ format: String, _ zone: TimeZone) -> String {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.calendar = Calendar(identifier: .gregorian)
        f.timeZone = zone
        f.dateFormat = format
        return f.string(from: date)
    }

    public static func report(account: String, total: Int, items: [MailItem], method: String = "rules",
                              generated: Date = Date(), timeZone: TimeZone = .current, skipped: Int = 0) -> String {
        let utc = TimeZone(identifier: "UTC")!
        var lines = ["# Mail scan result — \(account)",
                     "Generated: \(day(generated, "yyyy-MM-dd HH:mm", timeZone)), \(total) messages checked, \(items.count) candidates, classification: \(method)"]
                     + (skipped > 0 ? ["Skipped: \(skipped) messages over 5 MB were not read"] : []) + [""] + [
                     "## Likely recurring payments (same sender, repeated)", "| Name | Sender | Cadence | Count | Last amount | Last date |", "|---|---|---|---|---|---|"]
        lines += recurring(items).map { "| \(safe($0.name)) | \(safe($0.sender)) | \($0.cadence) | \($0.count) | \($0.amount) | \(day($0.last, "yyyy-MM-dd", utc)) |" }
        let byMonth = spending(items) { day($0.date, "yyyy-MM", utc) }.sorted { PyText.less($1.key, $0.key) }
        lines += ["", "## Monthly payment totals (\(spendNote))", "| Month | KRW | USD |", "|---|---|---|"]
        lines += byMonth.map { "| \($0.key) | \(spendCells($0.total)) |" }
        let byName = stableSorted(spending(items) { $0.name }) { a, b in
            let (aw, bw) = (a.total.won ?? 0, b.total.won ?? 0)
            return aw != bw ? aw > bw : (a.total.usd ?? 0) > (b.total.usd ?? 0)
        }
        lines += ["", "## Payment totals by service (\(spendNote))", "| Name | KRW | USD |", "|---|---|---|"]
        lines += byName.map { "| \(safe($0.key)) | \(spendCells($0.total)) |" }
        lines += ["", "## Cancel/manage links (only https links on the sender's own domain)"]
        lines += manageLinks(items).map { "- \(safe($0.domain)) · \(safeURL($0.url))" }
        for (id, label) in MailRules.labels {
            let group = stableSorted(items.filter { $0.category == id }) { $0.date > $1.date }
            lines += ["", "## \(label) (\(group.count))"]
            lines += group.map { "- \(day($0.date, "yyyy-MM-dd", utc)) · \(safe($0.name)) · \(safe($0.subject)) · \($0.amount ?? "no amount")" }
        }
        return lines.joined(separator: "\n") + "\n"
    }
}
