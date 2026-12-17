import Foundation

public struct CancelRequest: Equatable {
    public let name: String
    public let start: URL   // the mail's own manage link, else the front page of the sender's domain
    let mails: [MailItem]   // the mails about this subscription: the chosen one, then the newest
    var sender: String { mails.first?.sender ?? "" }   // the address its mail comes from
    public var others: [URL] { mails.compactMap(\.link).compactMap(URL.init(string:)).filter { $0 != start } }
    public var canWrite: Bool { mails.first?.id.isEmpty == false }
}

/// Cancelling a subscription. Pressing the button, or typing "cancel CloudNote", opens that one service; the cancel buttons there need a Yes.
extension MailViewModel {
    static let cancelThis = "Is this the one? Check the address, then press Cancel subscription. Sign in if the page asks, and I ask you before I press the cancel button."
    static let cancelWhich = "Which one shall I cancel? Pick a number. The others stay as they are."
    static func opened(_ item: MailItem) -> String { "I opened \(FollowUp.shown(item.name)). Sign in if the page asks, and I ask you before I press the cancel button." }
    static let cancelInStore = "This one is paid through a store, so it ends there. Press the button to open the store's own page, sign in, and cancel it."

    static func cancelText(_ found: [MailItem]) -> String {
        found.count > 1 ? cancelWhich : found.first?.store == nil ? cancelThis : cancelInStore
    }

    public func isSubscription(_ item: MailItem) -> Bool {
        guard !item.saysCancelled else { return false }
        return ["subscription", "trial_ending"].contains(item.category) || item.link != nil && !["receipt", "refund"].contains(item.category) || overview?.recurringMails.contains { $0.subscriptionKey == item.subscriptionKey } == true
    }

    public func cancelSubscription(_ item: MailItem) {
        guard phase == .ready, let start = Self.cancelPage(item) else { return }
        let same = (currentOverview?.items ?? []).filter { $0.subscriptionKey == item.subscriptionKey && $0.sender == item.sender && $0.store == nil && $0 != item }
        cancelling = CancelRequest(name: WatchText.clean(item.name, max: 60), start: start, mails: [item] + same.sorted { $0.arrived > $1.arrived })
    }

    /// The website showed no cancel button: a draft that asks the company to end it. Saved only by the button on its card, never sent.
    public func askToCancel(_ request: CancelRequest) { if let item = request.mails.first { start(.cancel(item)) } }

    /// Where Sabai cancels by itself; nil for a store, where the user does it in their own browser.
    static func cancelPage(_ item: MailItem) -> URL? {
        guard item.store == nil else { return nil }
        if let link = item.link, let url = URL(string: link), url.scheme == "https" { return url }
        let host = item.sender.split(separator: "@").last.map(String.init) ?? ""
        return ManageLink.isUsableDomain(host) ? URL(string: "https://\(CancelPlan.site(host))/") : nil
    }

    /// What the website answered, kept in the chat in the site's own words.
    public func cancelFinished(_ request: CancelRequest, said: String, since: Date? = nil) {
        entries.append(ChatEntry(role: .assistant, text: "\(FollowUp.shown(request.name)) says: “\(said)”"))
        let site = CancelPlan.site(request.sender.split(separator: "@").last.map(String.init) ?? "")
        // a shared sender such as a payment service mails for many companies, so only its exact address counts
        offerCheckBack("Cancel \(request.name)", !WebTask.mailboxes.contains(site) && CancelPlan.owns(request.name, host: site) ? .site(site) : .sender(name: "", address: request.sender), days: 30, since: since ?? now())
    }

    /// The mails to choose from, newest per subscription. One match opens the website at once.
    func subscriptions(named name: String) -> [MailItem] {
        guard let overview = currentOverview else { return [] }
        var seen: Set<String> = []
        let all = overview.items.filter { isSubscription($0) && seen.insert($0.subscriptionKey).inserted }
        let wanted = name.lowercased()
        return wanted.isEmpty ? all : all.filter { $0.service.lowercased().contains(wanted) || $0.name.lowercased().contains(wanted) || wanted.hasPrefix($0.service.lowercased() + " ") }
    }

    /// A typed name opens the website only when it is exactly the sender's name and the address is that name's own; otherwise the user sees the address and presses the button.
    func opensAtOnce(_ found: [MailItem], _ name: String) -> Bool {
        guard found.count == 1, name.lowercased() == found[0].name.lowercased(), let host = Self.cancelPage(found[0])?.host else { return false }
        let pages = (currentOverview?.items ?? []).filter { $0.sender == found[0].sender && isSubscription($0) }.map { Self.cancelPage($0) }
        return Set(pages).count <= 1 && CancelPlan.owns(found[0].name, host: host)   // two pages may be two subscriptions
    }
}

extension FollowUp {
    /// "Cancel CloudNote", "please cancel my FitBuddy membership": the name, or "" when none is given. Nil when it is not a request to cancel.
    static func cancelTarget(_ question: String) -> String? {
        let pattern = #"^(?:please |can you |could you |would you |will you |i want (?:you )?to |i need (?:you )?to |help me (?:to )?)*cancel(?: my| the)?\b(.{0,60}?)(?: (?:subscription|membership|plan|free trial|trial)s?)?(?: for me)?(?:,? please)?[\s.!?]*$"#
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)),
              let range = Range(m.range(at: 1), in: question) else { return nil }
        guard !question.matches(#"\b(e-?mails?|orders?|meetings?|alerts?|notifications?|newsletters?|bookings?|reservations?|appointments?|deliver\w*|events?|invit\w*|trips?|flights?|tasks?|drafts?|payments?)\b"#, .caseInsensitive) else { return nil }
        let name = question[range].trimmingCharacters(in: .whitespaces)
        return name.matches(#"^((a|all|any)\b.*|it|this|that|subscriptions?|memberships?|plans?)?$"#, .caseInsensitive) ? "" : name
    }
}
