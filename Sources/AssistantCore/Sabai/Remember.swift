import Foundation

/// What the user asks Sabai to keep, show or forget. Code does all three: the AI never writes or removes a memory.
enum MemoryRequest: Equatable {
    case keep(String), show(about: String?), forget(String?)

    private static let polite = #"^(?:please |(?:can|could|will|would) you (?:please )?)*"#

    init?(_ text: String) {
        let text = text.replacingOccurrences(of: "\u{2019}", with: "'")
        if let about = Self.shown(text) { self = .show(about: about.isEmpty ? nil : about); return }
        if let what = Self.part(text, Self.polite + #"(?:forget|stop remembering)(?: about)?(?: that)? +(.+)$"#) ?? Self.part(text, Self.polite + #"(forget)\W*$"#) {
            let all = what.range(of: #"^(forget|it|this|that|everything|all( of (it|that))?|(everything|all|what) (that )?you (remember|know).*)$"#, options: [.regularExpression, .caseInsensitive]) != nil
            self = .forget(all ? nil : what); return
        }
        guard let what = Self.part(text, Self.polite + #"(?:remember|keep in mind|don't forget|do not forget|make a note)(?: that\b)?[:,]? +(.+)$"#, keepEnd: true), what.count > 2 else { return nil }
        let asks = what.hasSuffix("?")
        if asks, text.range(of: #"^(please )?(can|could|will|would) you"#, options: [.regularExpression, .caseInsensitive]) == nil { return nil }   // "Remember the mail from Mina?"
        self = .keep(asks ? String(what.dropLast()) : what)
    }

    /// nil: not asked. Empty: everything.
    private static func shown(_ text: String) -> String? {
        let all = #"^(?:what (?:do|did|have) (?:you|i) (?:remember(?:ed)?|ask(?:ed)? you to remember)(?: about me)?|what do you know about me|do you remember anything about me|(?:show|list)(?: me)? (?:your|my|the|all)(?: my)? memor(?:y|ies))\W*$"#
        if text.range(of: all, options: [.regularExpression, .caseInsensitive]) != nil { return "" }
        return part(text, #"^what do you remember about (.+)$"#)
    }

    private static func part(_ text: String, _ pattern: String, keepEnd: Bool = false) -> String? {
        let regex = try! NSRegularExpression(pattern: pattern, options: [.caseInsensitive, .dotMatchesLineSeparators])
        guard let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)), let r = Range(m.range(at: 1), in: text) else { return nil }
        let found = text[r].trimmingCharacters(in: .whitespacesAndNewlines)
        return keepEnd ? found : found.trimmingCharacters(in: CharacterSet(charactersIn: " .!?"))
    }
}

enum MemoryText {
    static let kept = "Got it. Elephants never forget, unless you ask us to. You can also find it in Settings, under AI > Memory."
    static let already = "That one is already in my trunk."
    static let noReminder = " I can't remind you at a set time."
    static let secret = "I don't keep passwords, codes or card numbers. Please use a password manager for those."
    static let tooLong = "That is too long to remember. Please say it in fewer words."
    static let failed = "I could not save that. Please try again."
    static let elsewhere = "Please tell me that in the Mail chat. What I remember counts everywhere."
    static let limit = 300

    static func isSecret(_ text: String) -> Bool {
        text.range(of: #"\b(pass ?words?|pass ?codes?|passphrase|pin( code| number)?|cvv|cvc|security code|social security|ssn|(credit |debit )?card number|(api|secret|private|recovery) (key|phrase|code)s?|passport (number|no))\b|(?<!\d)\d(?:[ -]?\d){12,18}(?!\d)"#,
                   options: [.regularExpression, .caseInsensitive]) != nil
    }

    private static let common: Set<String> = ["that", "this", "with", "what", "when", "have", "from", "about", "your", "mail", "mails", "email", "emails", "remember", "only", "please", "want", "does", "there", "they",
                                              "them", "will", "would", "could", "should", "some", "like", "know", "tell", "show", "find", "which", "where", "been", "were", "then", "than", "also", "just", "always", "never", "any", "the", "and", "for", "you", "are", "did", "can", "has", "had", "who", "how", "was", "not", "say", "she", "her", "his", "him", "its", "our", "out", "all", "get", "got", "new", "one"]

    private static func words(_ text: String) -> Set<String> {
        Set(text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted).filter { ($0.count > 2 || $0.contains { !$0.isASCII } && $0.count > 1) && !common.contains($0) })
    }

    /// Memories that share a word with the text, the best and newest first. "meet" also finds "meetings".
    /// ponytail: words only, so "lunch" does not find "I am a vegetarian"; compare meanings if users miss that.
    static func about(_ text: String, in memories: [Memory], limit: Int = 3) -> [Memory] {
        let asked = words(text)
        func same(_ a: String, _ b: String) -> Bool { a == b || (min(a.count, b.count) > 3 && (a.hasPrefix(b) || b.hasPrefix(a))) }
        let scored = memories.enumerated().map { (at: $0.offset, memory: $0.element, score: words($0.element.content).filter { w in asked.contains { same($0, w) } }.count) }
        return scored.filter { $0.score > 0 }.sorted { ($1.score, $0.at) < ($0.score, $1.at) }.prefix(limit).map(\.memory)
    }

    /// For the AI that writes a draft: facts, without amounts, and nothing in them can end the block.
    static func forModel(_ memories: [Memory]) -> String {
        memories.map { "- " + AmountGuard.forModel(MailChatText.plain(String($0.content.prefix(limit)))) }.joined(separator: "\n")
    }
}

extension MailViewModel {
    func reloadMemories() { memories = (try? memory?.memories(status: .approved)) ?? [] }

    /// The answer when the user asked to keep, show or forget something; nil otherwise.
    func memoryAnswer(_ question: String) -> (String, ChatAttachment?)? {
        guard memory != nil, let request = MemoryRequest(question) else { return nil }
        reloadMemories()
        switch request {
        case .keep(let text): return keep(text)
        case .show(let about):
            let found = about.map { MemoryText.about($0, in: memories, limit: 10) } ?? memories
            if found.isEmpty { return (about == nil ? "My trunk is empty. Say \"remember that\" and what I should keep." : "My trunk has nothing about that.", nil) }
            return ("Here is what I keep in my trunk for you.", .memories(found))
        case .forget(let about):
            let found = about.map { MemoryText.about($0, in: memories, limit: 10) } ?? memories
            return found.isEmpty ? ("Nothing to forget. My trunk has nothing about that.", nil) : ("Even elephants can forget. Which one should go?", .memories(found))
        }
    }

    private func keep(_ text: String) -> (String, ChatAttachment?) {
        if MemoryText.isSecret(text) { return (MemoryText.secret, nil) }
        if text.count > MemoryText.limit { return (MemoryText.tooLong, nil) }
        if let same = memories.first(where: { $0.content.caseInsensitiveCompare(text) == .orderedSame }) { return (MemoryText.already, .memories([same])) }
        guard let id = try? memory?.addMemory(text, source: "mail chat", status: .approved) else { return (MemoryText.failed, nil) }
        reloadMemories()
        let reminder = text.lowercased().hasPrefix("to ") ? MemoryText.noReminder : ""
        return (MemoryText.kept + reminder, .memories(memories.filter { $0.id == id }))
    }

    public func forget(_ one: Memory) {
        do { try memory?.deleteMemory(one.id) } catch { chatError = "I could not delete that. Please try again."; return }
        memory?.audit("memory-delete", "\(one.id)")
        reloadMemories()
    }
}
