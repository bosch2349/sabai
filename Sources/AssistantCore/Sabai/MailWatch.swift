import Foundation

public struct WatchHistoryPage: Equatable {
    public let ids: [String]
    public let next: String?
    public let historyId: String?
    public init(ids: [String], next: String?, historyId: String?) { self.ids = ids; self.next = next; self.historyId = historyId }
}

/// What the watch needs from a mailbox. GmailClient implements it; tests fake it.
public protocol WatchMailbox {
    func profileHistoryId() async throws -> String
    func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage
    /// nil: the mail is gone or too large.
    func rawMessage(_ id: String) async throws -> Data?
    func importantMails() async throws -> [MailHit]
}

public struct WatchBriefing: Equatable {
    public let text: String
    public let mails: [MailHit]
    public let summary: String   // counts only, for the notification
}

public struct WatchOutcome: Equatable {
    public var alerts: [WatchAlert] = []
    public var briefing: WatchBriefing?
    public var signInEnded = false
    public var notice: String?   // something to tell the user, not an alert
    public init(alerts: [WatchAlert] = [], briefing: WatchBriefing? = nil, signInEnded: Bool = false, notice: String? = nil) {
        self.alerts = alerts; self.briefing = briefing; self.signInEnded = signInEnded; self.notice = notice
    }
}

/// Port of watch.py's deciding part: new mail since the last check, trial reminders, quiet hours, a daily cap, the morning briefing.
public struct MailWatch {
    static let maxNew = 200, batchSize = 5, dailyCap = 5, quietFrom = 22, quietUntil = 8, briefFrom = 8, briefUntil = 12
    static let remindDays = [3, 1], moneyDays = 7, topMails = 3, perDomain = 3, seedDays = 30, maxWaiting = 10

    let store: WatchStore
    let calendar: Calendar

    public init(dataDir: URL, calendar: Calendar = .current) {
        store = WatchStore(dir: dataDir)
        self.calendar = calendar
    }

    // MARK: muted senders

    public func muted(account: String) -> [String] { store.load(account: account).muted.sorted() }

    @discardableResult
    public func mute(_ text: String, account: String) throws -> String {
        guard let domain = WatchDomain.normalized(text) else {
            throw MailError("Use a company domain such as netflix.com. Shared domains such as gmail.com cannot be muted.")
        }
        try store.update(account: account, strict: true) { state in
            if !state.muted.contains(domain) { state.muted.append(domain) }
            state.queue.removeAll { $0.domain == domain }
        }
        return domain
    }

    public func unmute(_ domain: String, account: String) throws {
        try store.update(account: account, strict: true) { $0.muted.removeAll { $0 == domain } }
    }

    // MARK: one check

    /// Reads new mail and decides what to say. The state is saved before this returns, so nothing is repeated after a crash.
    /// Throws on network trouble (the mail stays for the next check); a sign-in that ended is reported in the outcome.
    /// `todayEvents`: nil without the calendar permission (the briefing then says nothing about it); it may throw (the briefing says so).
    /// `seed`: the trial mails the money scan found. The watch only sees mail that arrives from now on, so these are its start.
    public func check(account: String, mailbox open: () async throws -> WatchMailbox, now: Date,
                      todayEvents: (() async throws -> [CalendarEvent]?)? = nil, seed: [MailItem]? = nil) async throws -> WatchOutcome {
        do { return try await run(account, open, now, todayEvents, seed) } catch let error as MailError where error.kind != .other {
            _ = try? store.update(account: account) { $0.stopped = true }
            return WatchOutcome(signInEnded: true)
        }
    }

    private func run(_ account: String, _ open: () async throws -> WatchMailbox, _ now: Date,
                     _ todayEvents: (() async throws -> [CalendarEvent]?)?, _ seed: [MailItem]?) async throws -> WatchOutcome {
        let moved = store.quarantineIfDamaged()
        var state = store.load(account: account)
        let mailbox = try await open()
        if state.stopped { state.stopped = false; state.history = nil }   // signed in again: start from now
        var fresh = WatchEvents.Found()
        var hits: [String: MailHit] = [:]
        try await readNew(mailbox, &state, &fresh, &hits, now, seeded: seed != nil)
        let unread = Self.plant(seed, &state, &hits, now, calendar)
        let known = Self.knownDomains(seed)
        let due = briefingDue(state, now)
        let important = due ? try? await mailbox.importantMails() : nil
        let events = due ? await Self.load(todayEvents) : nil
        var outcome = try store.update(account: account) { disk in
            let muted = disk.muted   // a mute made while the network was busy wins
            disk = state
            disk.muted = muted
            return decide(&disk, fresh.alerts, hits, due, important, events, unread, known, now)
        }
        if moved != nil { outcome.notice = "I could not read Sabai's alert settings, so I started them again. Your old settings were kept in the Sabai data folder as app_watch.damaged-…json." }
        return outcome
    }

    /// The trial mails of the money scan become reminders when the mail names one end date that is still ahead, however old the mail is.
    /// Returns the keys of those with no single date that are recent or name a day still ahead. A trial whose date has passed is not mentioned.
    private static func plant(_ seed: [MailItem]?, _ state: inout WatchState, _ hits: inout [String: MailHit], _ now: Date, _ calendar: Calendar) -> Set<String> {
        let recent = calendar.date(byAdding: .day, value: -seedDays, to: now) ?? now
        let today = WatchEvents.iso(now, calendar)
        var unread = Set<String>()
        for item in (seed ?? []) where item.category == "trial_ending" {
            guard let day = item.trialEnd else { if item.arrived >= recent || (item.trialLast ?? "") >= today { unread.insert(WatchEvents.unreadKey(item)) }; continue }
            guard let end = WatchEvents.parseISO(day, calendar), end >= calendar.startOfDay(for: now) else { continue }
            let found = WatchEvents.trialReminder(item, day: day)
            if !state.upcoming.contains(where: { $0.key == found.reminder.key }) { state.upcoming.append(found.reminder); hits[found.reminder.key] = found.hit }
        }
        return unread
    }

    /// Companies the user pays: their notices come before those of companies nobody knows.
    /// Known only after payments in two months: one mail that looks like a receipt is easy to send.
    private static func knownDomains(_ seed: [MailItem]?) -> Set<String> {
        var months: [String: Set<String>] = [:]
        for item in seed ?? [] where ["receipt", "subscription"].contains(item.category) && item.amount != nil {
            guard let domain = WatchDomain.normalized(item.sender) else { continue }
            months[domain, default: []].insert(String(WatchEvents.iso(item.arrived, Calendar(identifier: .gregorian)).prefix(7)))
        }
        return Set(months.filter { $0.value.count > 1 }.keys)
    }

    private func readNew(_ mailbox: WatchMailbox, _ state: inout WatchState, _ fresh: inout WatchEvents.Found, _ hits: inout [String: MailHit], _ now: Date,
                         seeded: Bool) async throws {
        let ids = state.backlog + (try await newIds(mailbox, &state, now, seeded))
        state.backlog = Array(ids.dropFirst(Self.maxNew))
        for id in ids.prefix(Self.maxNew) {
            guard let raw = try await fetch(mailbox, id) else { continue }
            let found = WatchEvents.events(from: raw, today: now, calendar: calendar)
            fresh.alerts += found.alerts
            if let key = found.unreadTrial { state.unreadTrials = Array((state.unreadTrials + [WatchEvents.iso(now, calendar) + "|" + key]).suffix(200)) }
            for (reminder, hit) in found.reminders where !state.upcoming.contains(where: { $0.key == reminder.key }) {
                state.upcoming.append(reminder)
                hits[reminder.key] = hit
            }
        }
    }

    /// Ids added since the last check. The first check (or a history gap, a 404) only sets the starting point.
    private func newIds(_ mailbox: WatchMailbox, _ state: inout WatchState, _ now: Date, _ seeded: Bool) async throws -> [String] {
        let gap = state.history != nil
        if let since = state.history {
            do {
                var ids: [String] = [], page: String?
                repeat {
                    let found = try await mailbox.historyPage(since: since, pageToken: page)
                    ids += found.ids
                    page = found.next
                    if page == nil { state.history = found.historyId ?? since }
                } while page != nil
                var seen = Set<String>()
                return ids.filter { seen.insert($0).inserted }
            } catch let error as MailError where error.status == 404 {}
        }
        state.history = try await mailbox.profileHistoryId()
        state.since = gap || !seeded ? WatchEvents.iso(now, calendar) : ""   // "": the money scan covers all mail before the watch began
        return []
    }

    /// A mail that can never be read (gone, too large, refused) is skipped and never retried; network trouble throws.
    private func fetch(_ mailbox: WatchMailbox, _ id: String) async throws -> Data? {
        do { return try await mailbox.rawMessage(id) } catch let error as MailError where (400..<500).contains(error.status ?? 0) && ![408, 429].contains(error.status ?? 0) {
            return nil
        }
    }

    // MARK: deciding

    private func decide(_ state: inout WatchState, _ fresh: [WatchAlert], _ hits: [String: MailHit], _ briefingDue: Bool, _ important: [MailHit]?, _ events: [CalendarEvent]??, _ unread: Set<String>, _ known: Set<String>, _ now: Date) -> WatchOutcome {
        let muted = Set(state.muted)
        func allowed(_ alert: WatchAlert) -> Bool { alert.domain.map { !muted.contains($0) } ?? true }
        state.queue = state.queue.filter(allowed)
        let reminders = dueReminders(&state, hits, now).filter(allowed)
        let batch = release(&state, fresh.filter(allowed), reminders, known, now)
        guard briefingDue else { return WatchOutcome(alerts: batch) }
        state.briefed = WatchEvents.iso(now, calendar)   // set first: a failing part is not retried every run until noon
        return WatchOutcome(alerts: batch, briefing: briefing(state, important, events, muted, unread, now))
    }

    private func daysLeft(_ day: String, _ now: Date) -> Int? {
        WatchEvents.parseISO(day, calendar).flatMap { calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: $0).day }
    }

    /// D-3 and D-1 alerts for trial ends; rebuilt every run so "in N days" is never stale. A reminder is dropped once its day has passed.
    private func dueReminders(_ state: inout WatchState, _ hits: [String: MailHit], _ now: Date) -> [WatchAlert] {
        var keep: [WatchReminder] = [], alerts: [WatchAlert] = []
        for r in state.upcoming {
            guard let left = daysLeft(r.day, now), left >= 0 else { continue }
            keep.append(r)
            guard let stage = Self.remindDays.filter({ left <= $0 }).min() else { continue }   // 2 days left -> D-3, 0 or 1 -> D-1
            alerts.append(WatchAlert(key: "\(r.key)|D-\(stage)", text: WatchEvents.trialText(name: r.name, daysLeft: left, day: r.day, amount: r.amount),
                                     domain: r.domain.isEmpty ? nil : r.domain, hit: hits[r.key]))
        }
        state.upcoming = keep
        return alerts
    }

    private func quiet(_ now: Date) -> Bool {
        Self.isQuiet(hour: calendar.component(.hour, from: now))
    }

    static func isQuiet(hour: Int) -> Bool { hour >= quietFrom || hour < quietUntil }

    /// New alerts wait in the queue (quiet hours, daily cap); at most one batch of five is released per check, reminders first.
    private func release(_ state: inout WatchState, _ fresh: [WatchAlert], _ reminders: [WatchAlert], _ known: Set<String>, _ now: Date) -> [WatchAlert] {
        let today = WatchEvents.iso(now, calendar)
        if state.day != today { state.day = today; state.count = 0 }
        let sent = Set(state.sent)
        var queued = Set(state.queue.map(\.key))
        for alert in fresh where !sent.contains(alert.key) && !queued.contains(alert.key) {   // two mails with one key alert once
            if let domain = alert.domain, state.queue.filter({ $0.domain == domain && $0.more == nil }).count >= Self.perDomain {
                // a price change or trial takes the place of a waiting payment of that company; a payment waits as "and N more"
                guard Self.important(alert), let i = state.queue.lastIndex(where: { $0.domain == domain && $0.more == nil && !Self.important($0) }) else { Self.leaveOut(domain, &state.queue); continue }
                state.queue.remove(at: i)
                Self.leaveOut(domain, &state.queue)
            }
            if Self.important(alert), !known.contains(alert.domain ?? ""), state.queue.filter({ Self.important($0) && !known.contains($0.domain ?? "") }).count >= Self.maxWaiting {
                Self.leaveOutNotices(alert, &state.queue); continue   // past the limit, one line says how many wait
            }
            state.queue.append(alert)
            queued.insert(alert.key)
        }
        let ranked = state.queue.enumerated().sorted { (Self.rank($0.element, known), $0.offset) < (Self.rank($1.element, known), $1.offset) }.map(\.element)
        let ready = reminders.filter { !sent.contains($0.key) } + ranked
        guard !ready.isEmpty, !quiet(now), state.count < Self.dailyCap else { return [] }
        let batch = Array(ready.prefix(Self.batchSize))
        let taken = Set(batch.map(\.key))
        state.queue.removeAll { taken.contains($0.key) }
        state.sent = Array((state.sent + batch.map(\.key)).suffix(2000))
        state.count += 1
        return batch
    }

    /// Price changes and trials first, ordinary payments after, the "and N more" lines last: cheap mail cannot hold back the important ones.
    private static func rank(_ alert: WatchAlert, _ known: Set<String>) -> Int {
        alert.more != nil ? 3 : important(alert) ? (known.contains(alert.domain ?? "") ? 0 : 1) : 2
    }

    private static func important(_ alert: WatchAlert) -> Bool { alert.more == nil && (alert.key.contains("|price|") || alert.key.contains("|trial|")) }

    private static func leaveOutNotices(_ alert: WatchAlert, _ queue: inout [WatchAlert]) {
        let kind = alert.key.contains("|trial|") ? "trial" : "price", key = "more|\(kind)"
        let n = (queue.first { $0.key == key }?.more ?? 0) + 1
        queue.removeAll { $0.key == key }
        queue.append(WatchAlert(key: key, text: "\(n) more \(kind) notice\(n == 1 ? "" : "s"). To see them, ask: \((kind == "trial" ? FollowUp.trials : .priceChanges).question)", domain: nil, more: n))
    }

    private static func leaveOut(_ domain: String, _ queue: inout [WatchAlert]) {
        let key = "more|\(domain)"
        let n = (queue.first { $0.key == key }?.more ?? 0) + 1
        queue.removeAll { $0.key == key }
        queue.append(WatchAlert(key: key, text: "and \(n) more from \(domain)", domain: domain, more: n))
    }

    // MARK: morning briefing

    private func briefingDue(_ state: WatchState, _ now: Date) -> Bool {
        let hour = calendar.component(.hour, from: now)
        return state.briefed != WatchEvents.iso(now, calendar) && (Self.briefFrom..<Self.briefUntil).contains(hour)
    }

    /// The sentence about trials says "none" only when every input is known: the money scan seeded the list, no trial lacked a readable
    /// date, none is hidden by a mute, and the watch did not start (or lose its place) less than a week ago.
    private func trialSection(_ state: WatchState, _ muted: Set<String>, _ seedUnread: Set<String>, _ now: Date) -> (text: String, count: Int, hasNotes: Bool) {
        let recent = calendar.date(byAdding: .day, value: -Self.seedDays, to: now).map { WatchEvents.iso($0, calendar) } ?? ""
        let watched = state.unreadTrials.filter { $0 >= recent }.map { String($0.drop { $0 != "|" }.dropFirst()) }   // mail that came after the scan
        let unread = seedUnread.union(watched).count
        let soon = state.upcoming.filter { r in daysLeft(r.day, now).map { (0...Self.moneyDays).contains($0) } ?? false }
        let shown = soon.filter { !muted.contains($0.domain) }
        let trials = shown.sorted { $0.day < $1.day }.map { r in WatchEvents.trialText(name: r.name, daysLeft: daysLeft(r.day, now) ?? 0, day: r.day, amount: r.amount) }
        let hidden = soon.count - shown.count
        var notes: [String] = []
        if unread > 0 { notes.append("\(unread) trial mail\(unread == 1 ? " has" : "s have") no end date I could read.") }
        if hidden > 0 { notes.append("\(hidden) from a muted sender \(hidden == 1 ? "is" : "are") not shown.") }
        if let since = state.since, !since.isEmpty, let start = WatchEvents.parseISO(since, calendar),
           (calendar.dateComponents([.day], from: start, to: calendar.startOfDay(for: now)).day ?? 0) < Self.moneyDays {
            notes.append("I have only watched new mail since \(WatchEvents.shortDay(since)).")
        }
        let head = !trials.isEmpty ? "Trials ending within \(Self.moneyDays) days:\n" + trials.map { "- \($0)" }.joined(separator: "\n")
            : notes.isEmpty ? "No trials ending within \(Self.moneyDays) days." : "No trials to show within \(Self.moneyDays) days."
        return (([head] + notes).joined(separator: "\n"), trials.count, !notes.isEmpty)
    }

    private func briefing(_ state: WatchState, _ important: [MailHit]?, _ events: [CalendarEvent]??, _ muted: Set<String>, _ unread: Set<String>, _ now: Date) -> WatchBriefing {
        let (money, trialCount, hasNotes) = trialSection(state, muted, unread, now)
        let mails = (important ?? []).filter { hit in
            let host = hit.address.split(separator: "@").last.map(String.init) ?? ""
            return !muted.contains(ManageLink.baseDomain(host))
        }.prefix(Self.topMails).map { $0 }
        let mail = important == nil ? "I could not check your important mail." : mails.isEmpty ? "No important new mail." : "Important new mail:"
        let today = events.map { ($0.map { Self.eventsText($0, calendar: calendar) } ?? "Today:\nI could not check your calendar.") + "\n\n" } ?? ""
        return WatchBriefing(text: "Good morning.\n\n\(today)\(money)\n\n\(mail)", mails: mails,
                             summary: "Good morning. \(hasNotes ? "" : Self.count(trialCount, "trial", " ending soon") + ", ")"
                                 + (important == nil ? "could not check important mail." : Self.count(mails.count, "important mail", "") + "."))
    }

    /// nil: no calendar permission. .some(nil): the calendar could not be read.
    private static func load(_ events: (() async throws -> [CalendarEvent]?)?) async -> [CalendarEvent]?? {
        guard let events else { return nil }
        do { guard let list = try await events() else { return nil }; return .some(list) } catch { return .some(nil) }
    }

    /// At most five events, time and title, from the event text of the calendar (untrusted, so cleaned).
    static func eventsText(_ events: [CalendarEvent], calendar: Calendar) -> String {
        guard !events.isEmpty else { return "Today:\nNo events today." }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX"); clock.timeZone = calendar.timeZone; clock.dateFormat = "h:mm a"
        let lines = events.sorted { $0.start < $1.start }.prefix(5).map { "- \($0.allDay ? "All day" : clock.string(from: $0.start)) \(WatchText.clean($0.title, max: 60))" }
        return "Today:\n" + lines.joined(separator: "\n")
    }

    private static func count(_ n: Int, _ noun: String, _ tail: String) -> String { "\(n) \(noun)\(n == 1 ? "" : "s")\(tail)" }
}
