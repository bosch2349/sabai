import Foundation

public enum ReplyChoice: CaseIterable {
    case yes, no, own
    public var label: String {
        switch self {
        case .yes: return "Yes, that works"
        case .no: return "Sorry, I can't"
        case .own: return "Write my own"
        }
    }
    var line: String { self == .own ? "" : label + "." }
}

/// A reply built by code: the address, subject and threading come from the mail, never from the AI.
enum ReplyMessage {
    static func subject(for original: String) -> String {
        let clean = WatchText.clean(original, max: 200)
        return clean.matches(#"^re:"#, .caseInsensitive) ? clean : "Re: " + clean
    }

    /// "Hi Mina Park," when the sender's name is plain words, else "Hi,". The whole name: which word is the given name differs by country.
    static func starting(_ choice: ReplyChoice, to name: String, from me: String) -> String { letter(choice.line, to: name, from: me) }

    static func letter(_ text: String, to name: String, from me: String) -> String {
        let clean = WatchText.clean(name, max: 40)
        let plain = clean.contains(where: \.isLetter) && clean.allSatisfy { $0.isLetter || " -'.".contains($0) }
        let greeting = plain ? "Hi \(clean)," : "Hi,"
        return "\(greeting)\n\n\(text)\n\nThanks,\(me.isEmpty ? "" : "\n" + me)"
    }

    static func build(_ source: ReplySource, body: String) throws -> Data {
        guard source.address.matches(#"^[A-Za-z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Za-z0-9.-]+\z"#) else { throw MailError("I can't write to that address.") }
        let text = PyText.prefix(body.trimmingCharacters(in: .whitespacesAndNewlines), 20_000)
        guard !text.isEmpty else { throw MailError("The reply is empty.") }
        var lines = ["MIME-Version: 1.0", "To: \(source.address)", "Subject: \(encoded(subject(for: source.subject)))"]
        let id = safeID(source.messageID)
        if let id {
            let earlier = source.references.split(whereSeparator: \.isWhitespace).map(String.init).compactMap(safeID).suffix(10)
            lines += ["In-Reply-To: \(id)", "References: " + (Array(earlier) + [id]).joined(separator: "\r\n ")]   // one id per line: a line may not pass 998 bytes
        }
        lines += ["Content-Type: text/plain; charset=UTF-8", "Content-Transfer-Encoding: base64", ""]
        let b64 = Data(text.utf8).base64EncodedString(options: [.lineLength76Characters, .endLineWithCarriageReturn, .endLineWithLineFeed])
        return Data((lines.joined(separator: "\r\n") + "\r\n" + b64 + "\r\n").utf8)
    }

    private static func safeID(_ id: String) -> String? { id.matches(#"^<[\x21-\x7e]{1,500}>\z"#) && !id.dropFirst().dropLast().contains(where: { $0 == "<" || $0 == ">" }) ? id : nil }

    /// Plain ASCII stays as it is; anything else becomes encoded words of at most 30 bytes each.
    private static func encoded(_ subject: String) -> String {
        guard !subject.unicodeScalars.allSatisfy({ $0.isASCII }) || subject.contains("=?") else { return subject }   // text that looks like an encoded word is encoded too
        var words: [String] = [], chunk = ""
        for ch in subject {
            if chunk.utf8.count + String(ch).utf8.count > 30 { words.append(chunk); chunk = "" }
            chunk.append(ch)
        }
        words.append(chunk)
        return words.map { "=?UTF-8?B?\(Data($0.utf8).base64EncodedString())?=" }.joined(separator: "\r\n ")
    }
}
