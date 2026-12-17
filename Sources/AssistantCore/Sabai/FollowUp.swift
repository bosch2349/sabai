import Foundation

/// A suggested next question under the latest answer. Answered by code, so it also works without the built-in AI.
public enum FollowUp: Hashable {
    case subscriptions, trials, priceChanges, refunds
    case sender(String, address: String)   // the name is the button text; a search uses the address when there is one
    static let topics: [FollowUp] = [.trials, .subscriptions, .priceChanges, .refunds]

    public var question: String {
        switch self {
        case .subscriptions: return "What am I subscribed to?"
        case .trials: return "Is a free trial ending?"
        case .priceChanges: return "Did any price change?"
        case .refunds: return "Any refunds?"
        case .sender(let name, _): return "What else did \(name.prefix(40)) send?"
        }
    }

    func mails(in overview: MoneyOverview) -> [MailItem] {
        switch self {
        case .subscriptions: return overview.recurringMails
        case .trials: return overview.trials
        case .priceChanges: return overview.priceChanges
        case .refunds: return overview.refunds
        case .sender: return []
        }
    }

    func answer(count: Int) -> String {
        let one = count == 1
        switch self {
        case .subscriptions where count == 0: return "I found no payment that repeats weekly, monthly or yearly yet."
        case .subscriptions: return one ? "I found 1 likely subscription. Here is its latest mail." : "I found \(count) likely subscriptions. Pick a number."
        case .trials: return "I found \(count) mail\(one ? "" : "s") about a free trial ending."
        case .priceChanges: return "I found \(count) mail\(one ? "" : "s") about a price change."
        case .refunds: return "I found \(count) refund mail\(one ? "" : "s")."
        case .sender(let name, _): return count == 0 ? "I found no mail from \(Self.shown(name))." : "Here \(one ? "is the only mail" : "are the newest \(count) mails") I found from \(Self.shown(name))."
        }
    }

    static func endedNote(_ count: Int) -> String {
        count == 0 ? "" : " I left out \(count) that stopped sending payment mail."
    }

    /// A name from a mail or from the user, inside a sentence: plain when it is a name, in quotation marks when it could read as part of the sentence.
    static func shown(_ name: String) -> String {
        name.contains(".") || name.contains(":") || name.split(separator: " ").count > 4 ? "\"" + name.replacingOccurrences(of: "\"", with: "'") + "\"" : name
    }

    /// "Anything I should deal with today?" is answered by code: the AI kept saying a trial ends today.
    static func asksAttention(_ question: String) -> Bool {
        question.range(of: #"\b(anything|something|what)\b.*\b(deal with|take care of|needs? (my )?attention|urgent|to do|should i do)\b"#,
                       options: [.regularExpression, .caseInsensitive]) != nil
    }

    static func attention(_ o: MoneyOverview) -> String {
        let found = [(o.trials.count, "about a free trial ending"), (o.priceChanges.count, "about a price change")].filter { $0.0 > 0 }
        guard !found.isEmpty else { return "Nothing in your payment mail: no trial ending and no price change." }
        return "In your payment mail: " + found.map { "\($0.0) mail\($0.0 == 1 ? "" : "s") \($0.1)" }.joined(separator: " and ") + "."
    }

    /// The questions code answers without a search or the AI.
    static func answered(_ question: String, _ overview: MoneyOverview?) -> (String, ChatAttachment?)? {
        if let fixed = FixedAnswers.reply(to: question) { return (fixed, nil) }
        guard let overview else { return nil }
        if AmountGuard.asksForecast(question) { return (AmountGuard.noForecast, .money(overview)) }
        if asksPaid(question) { return (paid, .money(overview)) }
        if asksAttention(question) { return (attention(overview), .items(overview.trials + overview.priceChanges)) }
        return nil
    }

    /// A typed money question gets the same answer as the button. "from Netflix" or a name means a search instead.
    static func topic(_ question: String) -> FollowUp? {
        func has(_ pattern: String) -> Bool { question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        guard names(in: question).isEmpty, !has(#"\b(from|by|for)\b"#) else { return nil }
        if has(#"\brefund(s|ed)?\b"#) { return .refunds }
        if has(#"\btrials?\b"#) { return .trials }
        if has(#"\bsubscri(bed|ptions?)\b"#) { return .subscriptions }
        let change = #"(chang|rais|ris|increas|going up|went up|higher)\w*"#
        return has(#"\bprices?\b.*\b\#(change)"#) || has(#"\b\#(change)\b.*\bprices?\b"#) ? .priceChanges : nil
    }

    /// "Write a reply to Alex": the name, so code can find Alex's mail and point to the Reply button.
    static func replyTarget(_ question: String) -> String? {
        let polite = #"(?:please |can you |could you |would you |will you |i want (?:you )?to |i need (?:you )?to |help me (?:to )?)*"#
        let pattern = "^\(polite)(?:(?:write|draft|compose|prepare|make) (?:a |an |the |my )?(?:reply|response|answer)|reply|respond)(?: back)? to (.{1,40}?)(?:,? please)?[\\s.!?]*$"
        guard let re = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let m = re.firstMatch(in: question, range: NSRange(question.startIndex..., in: question)),
              let range = Range(m.range(at: 1), in: question) else { return nil }
        let name = String(question[range])
        return name.range(of: #"^(this|that|the|it|him|her|them|my|me)\b"#, options: [.regularExpression, .caseInsensitive]) == nil ? name : nil
    }

    /// "Who is Alex?", "What is FitBuddy?": the AI once named the wrong person and once made up what a company does, so code shows the mail from or about that name.
    static func whoIs(_ question: String) -> String? {
        guard let start = question.range(of: #"^(who|what)(['’]s| is) "#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        let name = question[start.upperBound...].trimmingCharacters(in: CharacterSet(charactersIn: " ?!."))
        return name.range(of: #"^\p{Lu}[\p{L}\p{N}&'-]*( \p{Lu}[\p{L}\p{N}&'-]*){0,3}$"#, options: .regularExpression) == nil ? nil : name
    }

    /// Nothing is from them, but mail names them: not a mail to answer "to" them.
    static func mentionAnswer(name: String) -> String { "I found no mail from \(shown(name)). These mails mention \(shown(name))." }

    /// The Gmail search for a name anywhere in the mail.
    static func query(mention name: String) -> String { "\"\(name.replacingOccurrences(of: "\"", with: " ").prefix(100))\"" }

    static func replyAnswer(count: Int, name: String) -> String {
        let name = shown(name)
        guard count > 0 else { return "I found no mail from \(name)." }
        let one = count == 1
        return "Here \(one ? "is the newest mail" : "are the newest mails") from \(name). Press Reply under \(one ? "it" : "the one you want to answer") and I will help you write a draft. I save it to your Gmail drafts and never send it."
    }

    /// "Who wrote most recently?", "Summarize my mail": the AI answered these without looking.
    static func asksNewest(_ question: String) -> Bool {
        [#"^who (has )?(wrote|written|(e-?)?mailed)( to)?( me)?( most recently| recently| last| lately| today)?\W*$"#,
         #"^(please )?(summari[sz]e|show|check|read|list|any|what(['’]s| is)( in)?|do i have)( me)?( all)?( my| the| any)?( new| latest| recent| newest| last)? ((e-?)?mails?|inbox|messages?|mailbox)( today| this week)?\W*$"#]
            .contains { question.range(of: $0, options: [.regularExpression, .caseInsensitive]) != nil }
    }

    /// "Is there a meeting this week?": the AI called a request "a meeting this week", so code shows the mails instead.
    static func meetingQuery(_ question: String) -> String? {
        guard question.range(of: #"^(is there|are there|do i have|have i got|any|when('s| is| are)|what('s| is| are))\b"#, options: [.regularExpression, .caseInsensitive]) != nil,
              let word = question.range(of: #"\b(meeting|appointment|reservation|booking)"#, options: [.regularExpression, .caseInsensitive]) else { return nil }
        return ([question[word].lowercased()] + names(in: question)).joined(separator: " ") + " newer_than:30d"
    }

    static func meetings(_ count: Int) -> String {
        count == 0 ? "I sniffed around, but found no mail about that from the last 30 days." : "\(count == GmailClient.searchLimit ? "At least " : "")\(count) mail\(count == 1 ? " mentions" : "s mention") it. A mail may only be asking, so check that it is confirmed."
    }

    /// "When does she want to meet?" needs the talk so far; "Any mail from Netflix?" says itself what it is about.
    static func refersBack(_ question: String) -> Bool {
        func has(_ pattern: String) -> Bool { question.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil }
        return has(#"\b(it|its|this|that|these|those|he|him|his|she|her|they|them|their)\b"#) || names(in: question).isEmpty && !has(#"\b(from|about|by|of)\b"#)
    }

    /// Capitalized words after the first one: "What did CloudNote say?" gives CloudNote.
    static func names(in question: String) -> [String] {
        let common: Set = ["I", "Gmail", "Sabai", "AI", "Monday", "Tuesday", "Wednesday", "Thursday", "Friday", "Saturday", "Sunday", "January", "February",
                           "March", "April", "May", "June", "July", "August", "September", "October", "November", "December"]
        let words = question.split { !$0.isLetter && !$0.isNumber }.map(String.init)
        return words.dropFirst().filter { $0.first?.isUppercase == true && !common.contains($0) }
    }

    /// "How much did I pay this month?": the AI once said "nothing" next to a card with $24.98.
    static func asksPaid(_ question: String) -> Bool {
        names(in: question).isEmpty && question.range(of: #"\b(how much|what)\b.*\b(i|i['’]ve|my)\b.*\b(pay|paid|payments?|spend|spent|spending|charged)\b"#, options: [.regularExpression, .caseInsensitive]) != nil
    }
    static let paid = "Here is what your mail shows you paid so far this month. I can't add up other months yet."

    static let newestQuery = "in:inbox newer_than:30d"
    static func newest(_ count: Int) -> String {
        count == 0 ? "I found no mail from the last 30 days in your inbox." : count == 1 ? "Here is the only mail from the last 30 days in your inbox." : "Here are your newest \(count) mails, latest first."
    }

    /// The Gmail search for a sender; quotes in a name cannot add search words.
    static func query(sender name: String, address: String) -> String {
        if address.range(of: #"^[A-Za-z0-9._%+'-]+@[A-Za-z0-9.-]+$"#, options: .regularExpression) != nil, address.count <= 200 { return "from:\(address)" }
        return "from:\"\(name.replacingOccurrences(of: "\"", with: " ").prefix(100))\""
    }

    /// New for every answer: first the people and companies just shown, then topics not asked yet.
    static func next(after entry: ChatEntry?, overview: MoneyOverview, asked: Set<FollowUp>) -> [FollowUp] {
        var people: [FollowUp] = []
        let hits = entry?.hits ?? []
        for hit in hits where !hit.sender.isEmpty {
            // One name from two addresses: one button that searches the name, so both addresses show side by side.
            let shared = hits.contains { $0.sender == hit.sender && $0.address != hit.address }
            let who = FollowUp.sender(hit.sender, address: shared ? "" : hit.address)
            if !people.contains(who), !asked.contains(who) { people.append(who) }
        }
        people = Array(people.prefix(2))
        let open = topics.filter { !asked.contains($0) && !$0.mails(in: overview).isEmpty }
        return Array((people + open).prefix(entry == nil ? 4 : 3))
    }
}

extension ChatEntry {
    /// The mails shown under this entry, as the AI may read them.
    var hits: [MailHit] {
        attachments.flatMap { (a: ChatAttachment) -> [MailHit] in
            switch a {
            case .money, .memories, .websites, .outside, .move: return []
            case .mails(let hits): return hits
            case .items(let items): return items.map { MailHit(sender: $0.name, address: $0.sender, date: $0.date, subject: $0.subject, snippet: $0.snippet) }
            }
        }
    }
}
