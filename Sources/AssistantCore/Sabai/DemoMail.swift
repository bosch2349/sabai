import Foundation

/// Synthetic mailbox for `--demo`: example.com senders and made-up App Store receipts, dates relative to today. Never touches Google or the Keychain.
public struct DemoMailBackend: MailBackend {
    public let isDemo = true
    let signedIn: Bool
    let now: Date
    let pinned: String?   // lets a screenshot show the "different account" question
    let store = DemoActions()   // drafts and events live in memory only
    public init(signedIn: Bool = false, now: Date = Date(), pinned: String? = nil) { self.signedIn = signedIn; self.now = now; self.pinned = pinned }

    public func pinnedAccount() -> String? { pinned ?? account() }

    public func actions() throws -> MailActions {
        guard store.allowed else { throw MailError("Demo: permission not given yet.", kind: .noSavedLogin) }
        store.hits = allHits
        return store
    }

    public func allowActions() async throws -> String { store.allowed = true; return "demo@example.com" }

    public func account() -> String? { signedIn ? "demo@example.com" : nil }
    public func connect() async throws -> String { "demo@example.com" }

    public func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] {
        progress("Checking… 240 messages (15 candidates)")
        return moneyMails
    }

    public func search(_ query: String) async throws -> [MailHit] {
        if let address = query.range(of: "from:").map({ String(query[$0.upperBound...]) }), address.contains("@") || address.contains(".") && !address.contains("\"") {   // an exact sender, or a whole domain
            return allHits.filter { $0.address.hasSuffix(address) }
        }
        let words = query.lowercased().replacingOccurrences(of: "from:", with: "").split { !$0.isLetter && !$0.isNumber }.map(String.init)
        let hits = allHits.filter { hit in
            let text = "\(hit.sender) \(hit.subject) \(hit.snippet)".lowercased()
            return words.contains { text.contains($0) }
        }
        return Array(hits.sorted { $0.date > $1.date }.prefix(GmailClient.searchLimit))
    }

    var allHits: [MailHit] {
        (moneyMails.map { MailHit(sender: $0.name, address: $0.sender, date: $0.date, subject: $0.subject, snippet: $0.snippet, id: $0.id) }) + [
            MailHit(sender: "Mina", address: "mina@example.com", date: ago(days: 1), subject: "Plans this week?",
                    snippet: "Are you free to meet Thursday at 3 PM? Let me know and I will book a table.", id: "demo-mina"),
            MailHit(sender: "Netflix", address: "billing.notifications.account-security@netflix-members-support.long-company-name.example.com", date: ago(days: 3),
                    subject: "Your account needs attention", snippet: "Please confirm your details so your plan is not paused.", id: "demo-nf1"),
            MailHit(sender: "Stride Shop", address: "orders@strideshop.example.com", date: ago(days: 5), subject: "Delivered: blue running shoes", snippet: "Free returns for 30 days.", id: "demo-stride"),
            MailHit(sender: "Netflix", date: ago(days: 4), subject: "Welcome back", snippet: "We saved your list.", id: "demo-nf2"),
        ]
    }

    public func demoWatch(now: Date) -> WatchOutcome? {
        let end = WatchEvents.iso(now.addingTimeInterval(2 * 86400), .current)
        let trial = WatchEvents.trialText(name: "StreamBox (streambox.example.com)", daysLeft: 2, day: end, amount: nil)
        let trialMail = MailHit(sender: "StreamBox", address: "billing@streambox.example.com", date: ago(days: 2), subject: "Your StreamBox free trial is ending", snippet: "")
        let mails = [MailHit(sender: "Mina", address: "mina@example.com", date: ago(days: 0.3), subject: "Plans this week?", snippet: ""),
                     MailHit(sender: "Dr. Park", address: "reception@parkclinic.example.com", date: ago(days: 0.6), subject: "Your appointment on Friday", snippet: "")]
        let brief = WatchBriefing(text: "Good morning.\n\nTrials ending within 7 days:\n- \(trial)\n\nImportant new mail:", mails: mails,
                                  summary: "Good morning. 1 trial ending soon, 2 important mails.")
        return WatchOutcome(alerts: [WatchAlert(key: "demo", text: trial, domain: "streambox.example.com", hit: trialMail)], briefing: brief)
    }

    private func ago(days: Double) -> Date { now.addingTimeInterval(-days * 86400) }

    /// Never earlier than the start of this month, so "paid this month" is stable on any day.
    private func thisMonth(daysAgo: Double) -> Date {
        max(ago(days: daysAgo), Calendar.current.dateInterval(of: .month, for: now)?.start ?? now)
    }

    var moneyMails: [MailItem] {
        let cloud = thisMonth(daysAgo: 3), gym = thisMonth(daysAgo: 6)
        func mail(_ category: String, _ date: Date, _ name: String, _ host: String, _ subject: String, _ amount: String?, _ snippet: String, link: String? = nil) -> MailItem {
            MailItem(category: category, date: date, sender: (name == "FitBuddy" ? "no-reply@" : "billing@") + host, name: name, subject: subject, amount: amount, snippet: snippet, link: link)
        }
        let mails = [
            mail("receipt", cloud, "CloudNote", "cloudnote.example.com", "Your receipt from CloudNote", "$9.99", "Thanks for your payment of $9.99 for CloudNote Plus.", link: "https://cloudnote.example.com/account/manage"),
            mail("receipt", cloud.addingTimeInterval(-30 * 86400), "CloudNote", "cloudnote.example.com", "Your receipt from CloudNote", "$9.99", "Thanks for your payment of $9.99 for CloudNote Plus."),
            mail("receipt", cloud.addingTimeInterval(-60 * 86400), "CloudNote", "cloudnote.example.com", "Your receipt from CloudNote", "$9.99", "Thanks for your payment of $9.99 for CloudNote Plus."),
            mail("subscription", gym, "FitBuddy", "fitbuddy.example.com", "Your FitBuddy membership renewed", "$14.99", "Your monthly membership renewed for $14.99.", link: "https://fitbuddy.example.com/membership"),
            mail("subscription", gym.addingTimeInterval(-30 * 86400), "FitBuddy", "fitbuddy.example.com", "Your FitBuddy membership renewed", "$14.99", "Your monthly membership renewed for $14.99."),
            mail("subscription", gym.addingTimeInterval(-60 * 86400), "FitBuddy", "fitbuddy.example.com", "Your FitBuddy membership renewed", "$14.99", "Your monthly membership renewed for $14.99."),
            mail("trial_ending", ago(days: 2), "StreamBox", "streambox.example.com", "Your StreamBox free trial is ending", nil, "Your free trial ends soon. After that your plan renews at the regular price."),
            mail("price_change", ago(days: 5), "CloudNote", "cloudnote.example.com", "CloudNote price change", nil, "Starting next month the CloudNote Plus price will change."),
            mail("refund", ago(days: 8), "MapleCart", "maplecart.example.com", "Your MapleCart refund is on its way", "$23.50", "We refunded $23.50 for order 1042 to your original payment method."),
        ]
        func store(_ amount: String, _ last: Date) -> [MailItem] {
            [0, 30, 60].map { MailItem(category: "receipt", date: last.addingTimeInterval(-$0 * 86400), sender: "no_reply@email.apple.com", name: "Apple", subject: "Your receipt from Apple.", amount: amount, snippet: "Total \(amount)") }
        }
        return (mails + store("$4.99", thisMonth(daysAgo: 4)) + store("$2.99", thisMonth(daysAgo: 9))).enumerated().map { var item = $1; item.id = "demo-m\($0)"; return item }
    }
}

/// What `--demo` promises: no real data folder, no Keychain, and screenshots only on request.
public enum DemoMode {
    /// A scratch folder unless the caller named another one; the real data folder is never used.
    public static func dataDir(requested: String?, real: URL) -> URL {
        if let requested, !requested.isEmpty {
            let asked = URL(fileURLWithPath: requested).resolvingSymlinksInPath().standardizedFileURL
            if asked.path != real.resolvingSymlinksInPath().standardizedFileURL.path { return URL(fileURLWithPath: requested, isDirectory: true) }
        }
        return FileManager.default.temporaryDirectory.appendingPathComponent("sabai-demo-\(UUID().uuidString)", isDirectory: true)
    }

    /// `--snapshot <dir>` counts only together with `--demo`.
    public static func snapshotDir(_ args: [String]) -> URL? {
        guard args.contains("--demo"), let i = args.firstIndex(of: "--snapshot"), i + 1 < args.count else { return nil }
        return URL(fileURLWithPath: args[i + 1])
    }
}

/// `--demo`: drafts and events kept in memory. Nothing is read from or written to Google.
final class DemoActions: MailActions {
    var allowed = false
    var hits: [MailHit] = []
    private var made: [(kind: ActionKind, id: String, event: CalendarEvent?)] = []

    func replySource(_ id: String) async throws -> ReplySource {
        guard let hit = hits.first(where: { $0.id == id }), !hit.address.isEmpty else { throw MailError("I could not read who sent this mail, so I can't reply to it.") }
        return ReplySource(address: hit.address, name: hit.sender, replyTo: "", subject: hit.subject, messageID: "<\(id)@example.com>", references: "", threadID: id)
    }

    func mailText(_ id: String) async throws -> String { hits.first { $0.id == id }?.snippet ?? "" }

    func createDraft(raw: Data, threadID: String) async throws -> String { add(.draft, nil) }

    func createEvent(_ event: EventRequest) async throws -> String {
        add(.event, CalendarEvent(title: event.title, start: event.start, end: event.end, allDay: false))
    }

    /// One event is always close to the time asked for, so the overlap warning can be seen.
    func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        let near = CalendarEvent(title: "Team sync", start: from.addingTimeInterval(-1800), end: from.addingTimeInterval(1800), allDay: false)
        return [near] + made.compactMap(\.event).filter { $0.start < to && $0.end > from }
    }

    func delete(_ kind: ActionKind, id: String) async throws { made.removeAll { $0.id == id } }
    func exists(_ kind: ActionKind, id: String) async -> Bool? { made.contains { $0.id == id } }

    private func add(_ kind: ActionKind, _ event: CalendarEvent?) -> String {
        let id = "demo-\(kind.rawValue)-\(made.count + 1)"
        made.append((kind, id, event))
        return id
    }
}
