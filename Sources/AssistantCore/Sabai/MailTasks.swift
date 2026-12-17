import Foundation

/// What a task is about: a sender, the names in a typed question, or a money topic. Text from mail is cleaned and capped.
public struct TaskSubject: Codable, Equatable {
    public enum Kind: String, Codable { case sender, names, topic, site }
    public var kind: Kind
    public var key: String
    public var label: String

    public static func sender(name: String, address: String) -> TaskSubject {
        let label = WatchText.clean(name, max: 40)
        let key = WatchText.clean(address, max: 100).lowercased()
        return TaskSubject(kind: .sender, key: key.isEmpty ? label.lowercased() : key, label: label.isEmpty ? key : label)
    }

    public static func names(_ names: [String]) -> TaskSubject? {
        let label = WatchText.clean(names.joined(separator: " "), max: 40)
        return label.isEmpty ? nil : TaskSubject(kind: .names, key: label.lowercased(), label: label)
    }

    /// Every mail from one website's domain.
    static func site(_ domain: String) -> TaskSubject { TaskSubject(kind: .site, key: domain, label: domain) }

    static func topic(_ followUp: FollowUp) -> TaskSubject? {
        guard let label = followUp.topicLabel else { return nil }
        return TaskSubject(kind: .topic, key: label.lowercased(), label: label)
    }

    /// The same person can be a button (address) and a typed name.
    func isSame(as other: TaskSubject) -> Bool {
        key == other.key || (kind != .topic && other.kind != .topic && label.lowercased() == other.label.lowercased())
    }

    var followUp: FollowUp? { kind != .topic ? nil : FollowUp.topics.first { $0.topicLabel?.lowercased() == key } }

    /// What the AI is told to search for.
    var searchTerm: String { label }

    /// The Gmail search for a sender or typed names.
    var query: String { kind == .site ? "from:\(key)" : kind == .sender ? FollowUp.query(sender: label, address: key.contains("@") ? key : "") : label }

    /// "Mina", "free trials": how it reads inside a sentence.
    var inSentence: String { kind == .topic ? label.lowercased() : kind == .site ? label : FollowUp.shown(label) }
}

/// A weekday (Calendar numbering, nil = every day) and an hour. Nothing else is needed for "Every day 8:00 AM".
public struct TaskSchedule: Codable, Equatable, Hashable {
    public var weekday: Int?
    public var hour: Int
    public static let daily = TaskSchedule(weekday: nil, hour: 8)
    public static let mondays = TaskSchedule(weekday: 2, hour: 9)
    static let days = ["Sundays", "Mondays", "Tuesdays", "Wednesdays", "Thursdays", "Fridays", "Saturdays"]

    public init(weekday: Int?, hour: Int) { self.weekday = weekday; self.hour = min(max(hour, 0), 23) }

    public static func hourText(_ hour: Int) -> String { "\(hour % 12 == 0 ? 12 : hour % 12):00 \(hour < 12 ? "AM" : "PM")" }
    public static func dayText(_ weekday: Int?) -> String { weekday.flatMap { (1...7).contains($0) ? days[$0 - 1] : nil } ?? "Every day" }
    public var text: String { "\(Self.dayText(weekday)) \(Self.hourText(hour))" }

    /// The latest planned time that is not after `now`. A time that does not exist (spring forward) moves to the next one;
    /// a time that happens twice (fall back) is the first one, so a task never runs twice for one day.
    func lastSlot(before now: Date, _ calendar: Calendar) -> Date? {
        for back in 0..<8 {
            guard let day = calendar.date(byAdding: .day, value: -back, to: calendar.startOfDay(for: now)),
                  weekday == nil || calendar.component(.weekday, from: day) == weekday,
                  let slot = calendar.date(bySettingHour: hour, minute: 0, second: 0, of: day, matchingPolicy: .nextTime, repeatedTimePolicy: .first),
                  slot <= now else { continue }
            return slot
        }
        return nil
    }
}

/// Saved in tasks.json: ids, titles, subjects, schedules and times. Never mail subjects, snippets or bodies.
public struct MailTask: Codable, Equatable, Identifiable {
    public var id: String
    public var title: String
    public var subject: TaskSubject
    public var schedule: TaskSchedule
    public var created: Date
    public var lastRun: Date?
    public var checkedThrough: Date?   // mail up to here has been looked at; a topic is only as new as its last scan, so this can be older than lastRun
    public var paused = false
    public var review = false   // a result nobody has looked at yet
    public var once: Date?   // look back one time, then; the schedule does not count

    /// At most once, however many planned times were missed.
    func isDue(now: Date, _ calendar: Calendar) -> Bool {
        guard !paused, let slot = once ?? schedule.lastSlot(before: now, calendar), slot <= now else { return false }
        return slot > (lastRun ?? created)
    }
}

extension MailTask {
    /// A file from an older version, or one with a key missing, still loads.
    public init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decode(String.self, forKey: .id); title = try c.decode(String.self, forKey: .title)
        subject = try c.decode(TaskSubject.self, forKey: .subject); schedule = try c.decode(TaskSchedule.self, forKey: .schedule)
        created = try c.decode(Date.self, forKey: .created)
        lastRun = try c.decodeIfPresent(Date.self, forKey: .lastRun); checkedThrough = try c.decodeIfPresent(Date.self, forKey: .checkedThrough)
        paused = try c.decodeIfPresent(Bool.self, forKey: .paused) ?? false; review = try c.decodeIfPresent(Bool.self, forKey: .review) ?? false
        once = try c.decodeIfPresent(Date.self, forKey: .once)
    }
}

struct TaskState: AccountState, Equatable {
    var account: String?
    var tasks: [MailTask] = []
    var declined: [TaskSubject] = []
}

extension TaskState {
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        account = try c.decodeIfPresent(String.self, forKey: .account)
        tasks = try c.decodeIfPresent([MailTask].self, forKey: .tasks) ?? []
        declined = try c.decodeIfPresent([TaskSubject].self, forKey: .declined) ?? []
    }
}

extension AccountStore where State == TaskState {
    init(dir: URL) { self.init(dir: dir, name: "tasks", fresh: { TaskState(account: $0) }) }
}

public enum MailSelection: Equatable { case mail, task(String), code, room(String) }

/// "You've asked about Mina twice." The two question and answer pairs come along if the user keeps it.
public struct TaskOffer: Equatable {
    public let subject: TaskSubject
    let bring: [ChatEntry]
    public var text: String { "You've asked about \(subject.inSentence) twice. Keep this as its own task?" }
}

extension FollowUp {
    var subject: TaskSubject? {
        if case .sender(let name, let address) = self { return .sender(name: name, address: address) }
        return .topic(self)
    }

    var topicLabel: String? {
        switch self {
        case .trials: return "Free trials"
        case .subscriptions: return "Subscriptions"
        case .priceChanges: return "Price changes"
        case .refunds: return "Refunds"
        case .sender: return nil
        }
    }
}

/// One task's own conversation: its results, and questions about its subject. Separate from the Mail chat, with its own AI session.
@MainActor
public final class TaskThread: ObservableObject {
    @Published public internal(set) var entries: [ChatEntry] = []
    @Published public private(set) var replying = false {
        didSet { if !replying { entries += later; later = [] } }
    }
    @Published public private(set) var chatError: String?
    @Published public internal(set) var checking = false
    public internal(set) var broughtOver = 0
    public var canAsk: Bool { engine != nil }
    private let term: String
    private let overview: () -> MoneyOverview?
    private let failed: (Error) -> Void
    private var engine: MailChatEngine?
    private var uses: [ChatAttachment] = []
    private var looked = false   // the AI searched for this answer, even if nothing was found
    private var later: [ChatEntry] = []
    private var current = 0
    private var task: Task<Void, Never>?

    init(term: String, overview: @escaping () -> MoneyOverview?, search: @escaping @Sendable (String) async throws -> [MailHit],
         makeEngine: (MailChatTools) -> MailChatEngine?, failed: @escaping (Error) -> Void) {
        self.term = term
        self.overview = overview
        self.failed = failed
        engine = makeEngine(MailChatTools(search: { [weak self] query in
            let hits = try await search(query)
            await self?.record(hits)
            return hits
        }))
    }

    private func record(_ hits: [MailHit]) {
        guard !Task.isCancelled else { return }
        looked = true
        if !hits.isEmpty, !uses.contains(.mails(hits)) { uses.append(.mails(hits)) }
    }

    /// A result that arrives while an answer is pending goes after the answer.
    func addResult(_ entry: ChatEntry) {
        if replying { later.append(entry) } else { entries.append(entry) }
    }

    public func send(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !replying, !question.isEmpty, let engine else { return }
        current += 1
        let id = current
        entries.append(ChatEntry(role: .user, text: question))
        chatError = nil
        if let (text, attachment) = answered(question) { return show(text, attachment) }
        replying = true
        uses = []; looked = false
        if !FollowUp.refersBack(question) { engine.startOver() }
        let prompt = question + "\n(Use search_mail for: \(term))"
        task = Task { await self.reply(prompt, engine, id) }
    }

    private func answered(_ question: String) -> (String, ChatAttachment?)? {
        if MemoryRequest(question) != nil { return (MemoryText.elsewhere, nil) }
        if let topic = FollowUp.topic(question), let overview = overview() {
            let mails = topic.mails(in: overview)
            return (topic.answer(count: mails.count), .items(mails))
        }
        return FollowUp.answered(question, overview())
    }

    private func show(_ text: String, _ attachment: ChatAttachment?) {
        entries.append(ChatEntry(role: .assistant, text: text, attachments: attachment.map { [$0] } ?? []))
    }

    private func reply(_ prompt: String, _ engine: MailChatEngine, _ id: Int) async {
        defer { if id == current { replying = false } }
        do {
            let raw = try await ChatReply.ask(prompt, engine, searched: { self.looked }, reset: { if id == self.current { self.uses = []; self.looked = false } })
            try Task.checkCancellation()
            guard id == current else { return }
            entries.append(ChatReply.entry(raw: raw, uses: uses, looked: looked, overview: overview(), previous: entries.last { !$0.hits.isEmpty }?.hits ?? []))
        } catch { fail(error, id) }
    }

    private func fail(_ error: Error, _ id: Int) {
        if Task.isCancelled || error is CancellationError || id != current { return }
        if let kind = (error as? MailError)?.kind, kind != .other { return failed(error) }
        chatError = "Sorry, I could not answer that. \((error as? MailError)?.message ?? "Try asking in other words.")"
    }

    public func stop() {
        current += 1
        task?.cancel()
        replying = false
    }

    func showError(_ text: String?) { chatError = text }
}
