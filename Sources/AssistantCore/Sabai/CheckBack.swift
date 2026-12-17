import Foundation

/// After something was sent or cancelled on a website: shall Sabai look later whether mail came about it?
public struct CheckBack: Equatable, Identifiable {
    public let id = UUID()
    public let title: String   // the user's own words, or "Cancel CloudNote"
    let subject: TaskSubject
    let at: Date   // when it was done; mail after this counts
    public let days: Int
    public static let choices = [3, 7, 14, 30]
    public static func text(_ days: Int) -> String { days == 7 ? "In a week" : days == 14 ? "In 2 weeks" : "In \(days) days" }
    public var question: String { "Shall I check your mail about this later?" }
    public var detail: String { "I look for mail from \(subject.inSentence) and tell you what I find. If Sabai is closed that day, I do it when you next open it in the daytime." }
}

extension MailTask {
    public var lookedBack: Bool { once.map { (lastRun ?? created) >= $0 } ?? false }

    /// "On Dec 21", "Checked Dec 21", or the schedule.
    public func when(_ calendar: Calendar = .current) -> String {
        guard let once else { return schedule.text }
        return (lookedBack ? "Checked " : "On ") + WatchEvents.shortDay(WatchEvents.iso(lookedBack ? lastRun ?? once : once, calendar))
    }
}

extension MailViewModel {
    func offerCheckBack(_ words: String, _ subject: TaskSubject, days: Int, since: Date) {
        guard !subject.key.isEmpty else { return }
        let title = Self.short(words)
        checkBacks.append(CheckBack(title: title.isEmpty || MemoryText.isSecret(words) ? subject.label : title, subject: subject, at: since, days: days))
    }

    /// The first sentence, cut between words.
    static func short(_ words: String) -> String {
        let first = words.range(of: #"[.!?](?=\s)|\n"#, options: .regularExpression).map { String(words[..<$0.lowerBound]) } ?? words
        let clean = WatchText.clean(first, max: 200)
        guard clean.count > 60 else { return clean }
        let cut = clean.prefix(59)
        return (cut.lastIndex(of: " ").map { String(cut[..<$0]) } ?? String(cut)) + "…"
    }

    public func keep(_ back: CheckBack, in days: Int) {
        guard checkBacks.contains(back), let once = morning(in: days), addTask(back.subject, .daily, back: back, once: once) != nil else { return }
        decline(back)
        addEntries([ChatEntry(role: .assistant, text: "Noted in my trunk. I check your mail about “\(back.title)” on \(day(once)).")])
    }

    public func decline(_ back: CheckBack) { checkBacks.removeAll { $0.id == back.id } }

    /// Again later: mail since the beginning still counts.
    public func checkAgain(_ id: String, in days: Int) {
        guard let once = morning(in: days) else { return }
        updateTasks { state in state.tasks.indices.filter { state.tasks[$0].id == id && state.tasks[$0].once != nil }.forEach { state.tasks[$0].once = once; state.tasks[$0].paused = false }; return true }
    }

    /// The date is worked out here, never by the AI.
    private func morning(in days: Int) -> Date? {
        calendar.date(byAdding: .day, value: days, to: calendar.startOfDay(for: now())).flatMap { calendar.date(bySettingHour: 9, minute: 0, second: 0, of: $0) }
    }

    private func day(_ date: Date) -> String { WatchEvents.shortDay(WatchEvents.iso(date, calendar)) }

    /// What was found, without guessing: a mail can be about something else, and no mail can show that money arrived.
    func checkBackText(_ task: MailTask, _ found: String, _ at: Date) -> String {
        let head = task.once.map { $0 > at ? "I check this again on \(day($0)). Until now:" : "You asked me to check back on “\(task.title)”." } ?? ""
        return "\(head)\n\n\(found) If you are waiting for money, please check your bank or card too."
    }
}
