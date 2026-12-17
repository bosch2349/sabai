import Foundation

/// "Return the blue shoes": something to do on a website, and where it starts.
public struct WebTask: Equatable {
    public let task: String   // the user's own words
    public let start: URL
    public let name: String   // who the mail is from; the address when the user typed it
    public var typed = false   // the user wrote the address; a mail cannot claim that
    public var host: String { start.host ?? "" }

    private static let polite = #"^(?:please |can you |could you |would you |will you |i want (?:you )?to |i need (?:you )?to |i(?:'|’)?d like to |help me (?:to )?)*"#
    private static let verbs = #"(?:return|send back|exchange|reschedule|renew|book|reserve|pause|report|fill (?:in|out)|move my|change my|cancel)\b"#
    private static let notWeb = #"\b(e-?mails?|meetings?|calendar|events?|reminders?|drafts?|repl(?:y|ies)|alerts?|notifications?|newsletters?|memor(?:y|ies)|subscriptions?|memberships?|calls?)\b"#
    private static let booking = #"\b(appointments?|bookings?|reservations?|visits?|orders?|deliver(?:y|ies)|tickets?)\b"#
    private static let plain: Set<String> = ["the", "my", "a", "an", "it", "them", "back", "in", "out", "on", "at", "to", "for", "from", "of", "with", "and", "i", "because", "is", "are", "please", "me", "send",
                                             "return", "exchange", "reschedule", "renew", "book", "reserve", "pause", "report", "fill", "move", "change", "cancel", "can", "could", "would", "will", "you", "want", "need", "like", "help", "d"]
    static let mailboxes: Set<String> = ["gmail.com", "googlemail.com", "outlook.com", "hotmail.com", "yahoo.com", "icloud.com", "me.com", "naver.com", "nate.com", "daum.net", "hanmail.net", "kakao.com", "proton.me", "qq.com", "163.com"]

    /// Whether the words ask for something that is done on a website.
    static func isWanted(_ question: String) -> Bool {
        let said = question.lowercased()
        guard said.matches(polite + verbs, .caseInsensitive), !said.matches(notWeb, .caseInsensitive) else { return false }
        return !said.matches(polite + "cancel", .caseInsensitive) || said.matches(booking, .caseInsensitive)
    }

    private static let anyVerb = #"(?:order|buy|get me|find me|reserve|sign me up|register|apply|check|look up|compare|send flowers|make an? (?:appointment|booking|reservation)|shop|track|schedule|download|update my|ask)\b"#
    static let asksBack = #"^(?:what|who|whom|whose|when|where|why|which|how|did|do|does|is|are|was|were|have|has|show|list|search|summari[sz]e|read|tell|draft|reply|forward|mute|unmute|remember|forget|remind|cancel)\b"#
    /// A question of the user while the website waits for an answer.
    static func isForMail(_ text: String) -> Bool {
        let said = text.lowercased()
        return said.matches(asksBack) && (said.hasSuffix("?") || said.matches(#"\b(e-?mails?|mails?|inbox|messages?|refunds?|subscriptions?|trials?|calendar)\b"#))
    }
    /// Claude can read websites nobody prepared, so with it more words count. Without an address only words that cannot mean the mail.
    static func isWantedByClaude(_ question: String) -> Bool {
        let said = question.lowercased()
        if isWanted(question) { return true }
        guard !said.matches(notWeb, .caseInsensitive), !said.matches(asksBack, .caseInsensitive) else { return false }
        return typed(question) != nil || said.matches(polite + #"(?:order(?! (?:history|status|number|confirmation|from)\b)|buy|reserve|shop for|send flowers)\b"#, .caseInsensitive) || said.matches(polite + anyVerb, .caseInsensitive) && said.contains("website")
    }

    /// "shop.example.com" alone: the answer to "which website?".
    static func onlyAddress(_ text: String) -> String? {
        let host = text.lowercased().replacingOccurrences(of: #"^(it(?:'|’)?s |at |on |https://)+|[/.!\s]+$"#, with: "", options: .regularExpression)
        return host.matches(#"^([a-z0-9-]+\.)+[a-z]{2,}$"#) && ManageLink.isUsableDomain(host) ? host : nil
    }

    /// "… at shop.example.com": an address the user typed themself.
    static func typed(_ question: String) -> WebTask? {
        guard let re = try? NSRegularExpression(pattern: #"(?:\b(?:at|on|to|from|with)\s+|https://)((?:[a-z0-9-]+\.)+[a-z]{2,})\b(?!@)"#, options: .caseInsensitive),
              let match = re.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)), let range = Range(match.range(at: 1), in: question) else { return nil }
        let host = question[range].lowercased()
        guard ManageLink.isUsableDomain(host), let url = URL(string: "https://\(host)/") else { return nil }
        return WebTask(task: question, start: url, name: host, typed: true)
    }

    /// What to look for in the mail: the first words that are not small ones.
    static func search(_ question: String) -> String {
        let first = question.split(whereSeparator: { ".,!?;\n".contains($0) }).first.map(String.init) ?? ""
        return first.lowercased().split { !$0.isLetter && !$0.isNumber }.map(String.init).filter { !plain.contains($0) }.prefix(3).joined(separator: " ")
    }

    /// The websites of the senders, newest first. Never a mailbox service.
    static func places(_ hits: [MailHit], _ question: String) -> [WebTask] {
        var seen: Set<String> = []
        return Array(hits.compactMap { hit -> WebTask? in
            let site = CancelPlan.site(hit.address.split(separator: "@").last.map(String.init) ?? "")
            guard ManageLink.isUsableDomain(site), !mailboxes.contains(site), seen.insert(site).inserted, let url = URL(string: "https://\(site)/") else { return nil }
            return WebTask(task: question, start: url, name: hit.sender)
        }.prefix(3))
    }
}

extension MailViewModel {
    public static let webClaudeKey = "webClaude"   // off until the user turns it on and gives a key
    public static let webHelpKey = "webHelp"   // off until the user turns it on in Settings > Privacy
    public static let webCard = "Is this the right website? Check the address, then press Open. I do the steps in a window of my own, and I ask you here before I send anything."
    static let webNotFound = "I found no mail that tells me which website that is. Which website should I use? Type its address, like shop.example.com."

    /// True when the words were a task for a website, and the answer is on its way.
    func startedWebTask(_ question: String, _ id: Int) -> Bool {
        let before = needsWebsite
        needsWebsite = nil
        guard defaults.bool(forKey: Self.webHelpKey) else { return false }
        if let before, let host = WebTask.onlyAddress(question), let url = URL(string: "https://\(host)/") {
            show(Self.webCard, .websites([WebTask(task: before, start: url, name: host, typed: true)]))
            return true
        }
        guard defaults.bool(forKey: Self.webClaudeKey) ? WebTask.isWantedByClaude(question) : WebTask.isWanted(question) else { return false }
        guard CardNumber.ranges(in: question).isEmpty else { show(Self.keepSecret, nil); return true }
        if let typed = WebTask.typed(question) { show(Self.webCard, .websites([typed])); return true }   // "Monday.It" looks like an address too, so the user sees it first
        let words = WebTask.search(question)
        guard !words.isEmpty else { needsWebsite = question; show(Self.webNotFound, nil); return true }
        replying = true
        task = Task { await self.findWebsite(words, question, id) }
        return true
    }

    private func findWebsite(_ words: String, _ question: String, _ id: Int) async {
        defer { if id == current { replying = false } }
        do {
            let hits = try await searchMail(words)
            try Task.checkCancellation()
            guard id == current else { return }
            let places = WebTask.places(hits, question)
            if places.isEmpty { needsWebsite = question }
            show(places.isEmpty ? Self.webNotFound : Self.webCard, places.isEmpty ? nil : .websites(places))
        } catch { failChat(error, id) }
    }

    public func openWebsite(_ task: WebTask) { if defaults.bool(forKey: Self.webHelpKey) { browsing = task } }   // an old card after it was turned off

    static let pressYes = "Please press the Yes button when you want me to do it. I never take a typed word as your OK."

    /// A typed "yes" while a question is open: only the button counts.
    static func isYes(_ text: String) -> Bool { text.matches(#"^(yes|yep|yeah|ok|okay|sure|go ahead|do it|press it)[\s,.!]*(please|press it|go ahead|do it)?[\s.!]*$"#, .caseInsensitive) }
    var isAskedForWebsite: Bool { if case .asking? = browseRun?.state { return true }; return false }

    static let keepSecret = "That looks like a card number. Please type it on the website itself; I don't take it here."

    static let keepCode = "That looks like a code. Codes belong on the website itself, so I did not pass it on. If it is something else, say it with a word, like “size 1042”."
    /// Four to eight digits with nothing but filler around them, when the question was not about a number.
    nonisolated static func looksLikeCode(_ text: String, _ question: String) -> Bool {
        let filler = #"\b(it['’]?s|it|is|the|number|my|here|says?|was|sure|ok|yes)\b|번호|숫자|는|은|입니다|이에요|예요"#
        if text.matches(#"\bcode\b|인증|코드"#, .caseInsensitive), text.matches(#"\d([\s-]?\d){3,7}"#) { return true }
        return text.replacingOccurrences(of: filler, with: "", options: [.regularExpression, .caseInsensitive]).matches(#"^[^\p{L}\d]*(\p{L}-)?\d([\s-]?\d){3,7}[^\p{L}\d]*$"#) && !question.matches(#"zip|postal|postcode|how (many|much)|quantity|size|year|date|\btime\b|\bday\b|budget|price|우편번호|몇|邮编"#, .caseInsensitive)
    }

    /// What the user typed while the website task had a question. True when it was used for that.
    func toldWebsite(_ text: String) -> Bool {
        guard let run = browseRun, case .question(let question) = run.state else { return false }
        if WebTask.isForMail(text) { return false }   // a question of the user is for the mail, not an answer
        if !CardNumber.ranges(in: text).isEmpty { entries.append(ChatEntry(role: .assistant, text: Self.keepSecret)); return true }
        if Self.looksLikeCode(text, question) { entries.append(ChatEntry(role: .assistant, text: Self.keepCode)); return true }
        entries += [ChatEntry(role: .assistant, text: "For \(run.host): \(question)"), ChatEntry(role: .user, text: text)]
        run.tell(text)
        return true
    }

    /// The question and the button the user pressed stay in the chat.
    public func websiteAnswered(_ reply: BrowseReply, _ yes: Bool) {
        answered([reply.say] + reply.filled, yes)
    }
    public func cancelAnswered(_ ask: CancelAsk, _ yes: Bool) { answered([ask.say] + ask.facts, yes) }

    private func answered(_ asked: [String], _ yes: Bool) {
        entries.append(ChatEntry(role: .assistant, text: asked.joined(separator: "\n")))
        entries.append(ChatEntry(role: .user, text: yes ? "Yes" : "No, stop"))
    }

    /// What came of it, kept in the chat.
    public func websiteFinished(_ task: WebTask, said: String, sentAt: Date? = nil) {
        entries.append(ChatEntry(role: .assistant, text: "\(task.host): \(said)"))
        let site = CancelPlan.site(task.host)
        if let sentAt, !WebTask.mailboxes.contains(site) { offerCheckBack(task.task, .site(site), days: 7, since: sentAt) }   // everyone's mail comes from a mailbox service
    }
}
