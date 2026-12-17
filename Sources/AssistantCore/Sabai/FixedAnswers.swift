import Foundation

/// Questions about Sabai itself. The AI claimed it could send and delete mail, so code answers these.
enum FixedAnswers {
    static let readOnly = "I can search and read your mail. After you approve it, I can save a reply to your Gmail drafts or add an event to your calendar. I can cancel a subscription on its website after you sign in there. I can't send, delete or change mail."
    static let abilities = "I'm Sabai, the elephant who reads the boring mail for you. I can show what you pay for, point out subscriptions you hardly use, and find trials, price changes, refunds and any other mail. After you approve it, I can save a reply to your Gmail drafts or add an event to your calendar. I can cancel a subscription on its website after you sign in there. Say \"remember that\" and I keep what you tell me. I can't send, delete or change mail."
    static let greeting = "Hi, I'm Sabai, your AI assistant. How can I help?"
    static let welcome = "Anytime! Elephants love a good errand."
    static let unconfirmed = " The mail may only be asking, so check that it is confirmed."

    static func reply(to question: String) -> String? {
        let polite = #"(please |can you |could you |would you |will you |i want (you )?to |i need (you )?to |help me (to )?|how (do|can) i )*"#
        let actions = #"(delete|remove|trash|archive|send(?! me\b)|reply|respond|forward|write|draft|compose|unsubscribe|cancel|pay|mark|move|block|book|schedule|remind)"#
        if matches(question, "^\(polite)\(actions)\\b") { return readOnly }
        if matches(question, #"^(what (can|do) you (do|help)( me)?( with)?|how can you help( me)?|who are you|what are you|help)( for me)?\W*$"#) { return abilities }
        if matches(question, #"^(hi|hello|hey|good (morning|afternoon|evening))( there)?\W*(sabai)?\W*$"#) { return greeting }
        if matches(question, #"^((ok|okay|great|perfect|no)\W+)?(thanks|thank you|thx)( so much| very much| a lot)?\W*(sabai)?\W*$"#) { return welcome }
        return nil
    }

    /// "The kickoff is at 3 PM" when the mail only asks "can we meet at 3 PM?".
    static func caution(_ reply: String, _ hits: [MailHit]) -> String {
        let time = #"\b(\d{1,2}(:\d{2})? ?[ap]\.?m\b|(mon|tues|wednes|thurs|fri|satur|sun)day|today|tomorrow)"#
        guard hits.contains(where: { $0.snippet.contains("?") }), matches(reply, time), !matches(reply, #"\bask(s|ed|ing)?\b"#) else { return reply }
        return reply + unconfirmed
    }

    private static let says = try! NSRegularExpression(pattern: #"(^|[.!?]\s+)((?:yes|no), )?(?!the |you |they |it |he |she |we |this |these |no one |nobody )(\p{L}[\p{L}\p{N}&'-]*(?: [\p{L}\p{N}&'-]+){0,3}) (?=(?:says|said|asks|asked|wants|wrote|writes) )"#, options: .caseInsensitive)

    /// "Alex asks you…" for a mail written to Alex: a name that sent none of the shown mails becomes "the mail".
    static func speaker(_ reply: String, _ hits: [MailHit]) -> String {
        guard !hits.isEmpty else { return reply }
        let senders = hits.map { ($0.sender.lowercased(), $0.address.lowercased()) }
        let text = NSMutableString(string: reply)
        for m in says.matches(in: reply, range: NSRange(reply.startIndex..., in: reply)).reversed() {
            guard let range = Range(m.range(at: 3), in: reply) else { continue }
            let name = reply[range].lowercased()
            if senders.contains(where: { $0.0.contains(name) || $0.1.contains(name) || (!$0.0.isEmpty && name.contains($0.0)) }) { continue }
            text.replaceCharacters(in: m.range(at: 3), with: m.range(at: 2).location == NSNotFound ? "The mail" : "the mail")
        }
        return text as String
    }

    /// The part of a reply above the quoted older mail, whose header time was read as a meeting time.
    static func withoutQuote(_ snippet: String) -> String {
        let quote = #"\s*(\d{4}년 \d{1,2}월 \d{1,2}일|\bOn (Mon|Tue|Wed|Thu|Fri|Sat|Sun)[a-z]*,? .{0,30}\d{4}\b).*$"#
        let own = snippet.replacingOccurrences(of: quote, with: "", options: .regularExpression)
        return own.isEmpty ? snippet : own
    }

    private static func matches(_ text: String, _ pattern: String) -> Bool {
        text.range(of: pattern, options: [.regularExpression, .caseInsensitive]) != nil
    }
}
