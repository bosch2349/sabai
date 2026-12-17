import Foundation

/// A list in the Mail chat is short and numbered. The user picks one, by pressing it or typing its number, and gets its mail and buttons.
/// In the list under "Which one shall I cancel?" the number is the answer, so that one is cancelled. Anywhere else picking only shows something.
extension MailViewModel {
    static let pickWhat = "What would you like to do with it?"

    /// One line under the name: when it is paid next, when a trial ends, or what the mail says.
    public func listLine(_ item: MailItem) -> String {
        if let found = currentOverview?.subscriptions.first(where: { $0.mail == item }) { return found.line }
        return item.trialEnd.map { "Ends \(WatchEvents.shortDay($0))" } ?? item.subject
    }

    /// Where it would be cancelled: the user sees the address before picking.
    public func cancelLine(_ item: MailItem) -> String {
        let host = Self.cancelPage(item)?.host ?? item.sender, site = CancelPlan.site(host)
        let place = site.isEmpty || host == site ? host : "\(site) (\(host))"   // the part one company owns comes first, so a long name cannot hide it
        return [item.store.map { "Paid through \($0.name)" } ?? place, quietLines[item.subscriptionKey]?.replacingOccurrences(of: " to \(site)", with: "")].compactMap { $0 }.joined(separator: ", ")
    }

    public func pick(_ item: MailItem, typed: String? = nil, cancels: Bool = false) {
        guard phase == .ready, !replying else { return }
        let cancels = cancels && entries.last?.cancels == true   // an older list only shows: the second of two quick clicks may not cancel another one
        entries.append(ChatEntry(role: .user, text: typed ?? WatchText.clean(item.name, max: 60)))
        if cancels, Self.cancelPage(item) != nil {
            cancelSubscription(item)
            return entries.append(ChatEntry(role: .assistant, text: Self.opened(item)))
        }
        let text = isSubscription(item) ? (item.store == nil ? Self.pickWhat : Self.cancelInStore) : item.canAskRefund() ? Self.pickWhat : "Here is that mail."
        entries.append(ChatEntry(role: .assistant, text: text, attachments: [.items([item])]))
    }

    /// "2", "number 2", "#2" while a numbered list is in the chat.
    func pickedNumber(_ question: String) -> Bool {
        guard question.matches(#"^(number |no\.? ?|#)?\d{1,2}[.!]?$"#, .caseInsensitive), let number = Int(question.filter(\.isNumber)) else { return false }
        if let day = lastMove, let step = MoveStep(rawValue: number - 1) { pickMove(step, day, typed: question); return true }
        guard let list = lastList else { return false }
        if (1...list.count).contains(number) { pick(list[number - 1], typed: question, cancels: entries.last?.cancels == true) } else {
            entries += [ChatEntry(role: .user, text: question), ChatEntry(role: .assistant, text: "Please pick a number from 1 to \(list.count).", attachments: [.items(list)], cancels: entries.last?.cancels == true)]
        }
        return true
    }

    /// The move Sabai last asked about, when no numbered list came after it.
    private var lastMove: Date? {
        for entry in entries.reversed() {
            for attachment in entry.attachments {
                if case .move(let day) = attachment { return day }
                if case .items(let items) = attachment, items.count > 1 { return nil }
            }
        }
        return nil
    }

    private var lastList: [MailItem]? {
        entries.reversed().lazy.compactMap { entry in
            entry.attachments.lazy.compactMap { if case .items(let items) = $0, items.count > 1 { return items }; return nil }.first
        }.first
    }
}
