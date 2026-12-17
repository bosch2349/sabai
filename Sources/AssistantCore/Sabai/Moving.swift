import Foundation

/// What Sabai offers when the mail says the user is moving. Picked by number, like every list in the Mail chat.
public enum MoveStep: Int, CaseIterable, Equatable {
    case calendar, companies
    public var title: String { self == .calendar ? "Set aside time to register the new address" : "Find companies that may need the new address" }
    public var line: String { self == .calendar ? "I look for a free hour in your calendar. You check it before it is saved." : "Shops that sent you something, and companies you pay." }
}

/// The day of a move, read from a mail by code. Only when the mail names one day, from today on.
enum Moving {
    static let query = #"{"moving day" "your move" "move-in date" "moving appointment" movers 이사 입주} newer_than:90d"#
    static let parcels = "subject:(delivered OR shipped OR 배송) newer_than:1y"
    static let chore = "Register the new address"
    private static let words = #"\bmoving (day|appointment|date|booking|crew)\b|\byour move (is|on|date|with|has|booking)\b|\bmove-in (date|day)\b|\b(your|the) movers\b|이사 ?(날|일정|예약|짐|견적)|입주 ?(일|예정|안내)"#

    static func day(_ hit: MailHit, now: Date, calendar: Calendar) -> Date? {
        let text = hit.subject + "\n" + FixedAnswers.withoutQuote(hit.snippet)
        return text.matches(words, .caseInsensitive) ? WatchEvents.endDate(in: text, today: now, calendar: calendar) : nil
    }

    static func asks(_ question: String) -> Bool {
        question.matches(#"\b(i'?m|i am|we'?re|we are) moving\b(?! (my|the|this|that|it|on from)\b)|\bhelp\b.*\b(my|our) move\b"#, .caseInsensitive)
    }

    /// The first free hour on the first working day from the move on. Without a free hour, 10 AM: the card then says what is in the way.
    static func slot(_ day: Date, _ events: [CalendarEvent], calendar: Calendar) -> Date {
        let hours = [10, 11, 13, 14, 15, 16].compactMap { calendar.date(bySettingHour: $0, minute: 0, second: 0, of: day) }
        return hours.first { start in !events.contains { !$0.allDay && $0.start < start.addingTimeInterval(3600) && $0.end > start } } ?? hours.first ?? day
    }

    /// ponytail: weekends only, no public holidays; the user checks the day on the card
    static func workday(from day: Date, now: Date, calendar: Calendar) -> Date {
        let tomorrow = calendar.date(byAdding: .day, value: 1, to: calendar.startOfDay(for: now)) ?? now
        var found = max(calendar.startOfDay(for: day), tomorrow)
        while calendar.isDateInWeekend(found), let next = calendar.date(byAdding: .day, value: 1, to: found) { found = next }
        return found
    }
}

extension MailViewModel {
    static let toldMoveKey = "toldMove"   // only the day of the move Sabai last brought up

    /// After reading the mail Sabai looks once for a move ahead, and says so once for each day. True when it did.
    func bringUpMove() async -> Bool {
        guard phase == .ready, !replying, !userSpoke else { return false }
        let owner = account
        guard let (day, hit) = await moveInMail(), owner == account, phase == .ready, !replying, !userSpoke, !Task.isCancelled else { return false }
        let iso = WatchEvents.iso(day, calendar)
        guard defaults.string(forKey: Self.toldMoveKey) != iso else { return false }
        defaults.set(iso, forKey: Self.toldMoveKey)
        entries.append(moveOffer(day, hit))
        return true
    }

    private func moveInMail() async -> (Date, MailHit)? {
        let hits = (try? await searchMail(Moving.query)) ?? []
        return hits.lazy.compactMap { hit in Moving.day(hit, now: self.now(), calendar: self.calendar).map { ($0, hit) } }.first
    }

    private func moveOffer(_ day: Date, _ hit: MailHit?) -> ChatEntry {
        let when = WatchEvents.shortDay(WatchEvents.iso(day, calendar))
        let start = hit.map { "It looks like you are moving on \(when): \($0.sender) wrote “\(WatchText.clean($0.subject, max: 80))”." } ?? "Moving on \(when), got it."
        return ChatEntry(role: .assistant, text: "\(start) What shall I take care of? Pick a number.", attachments: [.move(day)])
    }

    /// Asked in words: the day comes from those words, otherwise from the mail.
    func showMove(_ question: String) {
        entries.append(ChatEntry(role: .user, text: question))
        if let day = WatchEvents.endDate(in: question, today: now(), calendar: calendar) { return entries.append(moveOffer(day, nil)) }
        answerLater {
            guard let (day, hit) = await self.moveInMail() else { return ChatEntry(role: .assistant, text: "When are you moving? Write it like this: I'm moving on Dec 20.") }
            return self.moveOffer(day, hit)
        }
    }

    public func pickMove(_ step: MoveStep, _ day: Date, typed: String? = nil) {
        guard phase == .ready, !replying else { return }
        entries.append(ChatEntry(role: .user, text: typed ?? step.title))
        switch step {
        case .calendar:
            entries.append(ChatEntry(role: .assistant, text: "Check the time below, then save it. Offices set their own deadlines and papers, so look at your local office's website before you go."))
            addChore(Moving.chore, on: Moving.workday(from: day, now: now(), calendar: calendar))
        case .companies: answerLater { await self.companies() }
        }
    }

    private func answerLater(_ answer: @escaping () async -> ChatEntry) {
        replying = true
        current += 1
        let id = current
        task = Task {
            let entry = await answer()
            guard id == current else { return }
            replying = false
            entries.append(entry)
        }
    }

    private func companies() async -> ChatEntry {
        let parcels = (try? await searchMail(Moving.parcels)) ?? []
        var seen = Set<String>()
        let sent = parcels.filter { seen.insert($0.address.lowercased()).inserted }
        let paid = (currentOverview?.items ?? []).sorted { $0.date > $1.date }
            .filter { $0.store == nil && ["receipt", "subscription"].contains($0.category) && seen.insert($0.subscriptionKey).inserted }.prefix(12)
        guard !sent.isEmpty || !paid.isEmpty else { return ChatEntry(role: .assistant, text: "I found no shop or company like that in your mail.") }
        let text = "These may still have your old address. I only know who wrote to you, so banks, insurance and offices that send paper are not here."
        return ChatEntry(role: .assistant, text: text, attachments: (sent.isEmpty ? [] : [.mails(sent)]) + (paid.isEmpty ? [] : [.items(Array(paid))]))
    }
}
