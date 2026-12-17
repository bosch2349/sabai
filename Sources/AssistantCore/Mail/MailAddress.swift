import Foundation

/// Display name and address of the first mailbox in a header, like Python's parseaddr in its strict form:
/// more than one address, a group, or an unreadable address gives an empty sender.
enum MailAddress {
    // Private-use characters that stand in for text that must not act as syntax (quoted, escaped, in a comment, or encoded).
    private static let word: Character = "\u{E000}"
    private static let masks: [Character: Character] = ["<": "\u{E001}", ">": "\u{E002}", "@": "\u{E003}", ",": "\u{E004}",
                                                         ":": "\u{E005}", ";": "\u{E006}", "(": "\u{E007}", ")": "\u{E008}"]
    private static let comment: Character = "\u{E009}"

    /// The address is read from the text as sent; only the display name is decoded, so neither an encoded word nor
    /// a quoted string or comment can supply a different address.
    static func parseHeader(_ raw: String?) -> (name: String, address: String) {
        let text = String(PyText.prefix(raw ?? "", 10_000).filter { !isPlaceholder($0) })
        let (masked, words) = maskEncodedWords(text)
        guard let (syntax, comments) = maskQuotedAndComments(masked), let parts = split(syntax) else { return ("", "") }
        let reverse = Dictionary(uniqueKeysWithValues: masks.map { ($0.value, $0.key) })
        func plain(_ t: String) -> String { String(t.map { reverse[$0] ?? $0 }) }
        let address = plain(parts.address)
        let hasPhrase = parts.phrase.contains { $0 != comment && !$0.isWhitespace }
        var next = comments.makeIterator()
        var name = ""
        if hasPhrase {   // Name (comment) <a@b>: comments inside the phrase stay, in parentheses
            for ch in parts.phrase { if ch == comment { name += "(" + plain(next.next() ?? "") + ")" } else { name.append(reverse[ch] ?? ch) } }
        } else {   // a@b (Name): the comment is the name
            name = comments.map(plain).joined(separator: " ")
        }
        name = HeaderDecoding.decode(restoreWords(name, words))
        return (name, address.contains(word) || !isPlausible(address) ? "" : address)
    }

    private static func restoreWords(_ text: String, _ words: [String]) -> String {
        var out = "", next = words.makeIterator()
        for ch in text { if ch == word { out += next.next() ?? "" } else { out.append(ch) } }
        return out
    }

    private static func isPlaceholder(_ c: Character) -> Bool { c.unicodeScalars.allSatisfy { (0xE000...0xE009).contains($0.value) } }

    /// Encoded words become one marker each. Matches are replaced by range from the end, so equal words stay apart.
    private static func maskEncodedWords(_ text: String) -> (String, [String]) {
        let ns = text as NSString
        let matches = HeaderDecoding.encodedWord.matches(in: text, range: NSRange(location: 0, length: ns.length))
        var out = text as NSString
        for m in matches.reversed() { out = out.replacingCharacters(in: m.range, with: String(word)) as NSString }
        return (out as String, matches.map { ns.substring(with: $0.range) })
    }

    /// Quote marks are dropped and `(comments)` become one marker (their text kept apart); inside both, and after a
    /// backslash, the characters that matter to the address syntax are masked.
    private static func maskQuotedAndComments(_ text: String) -> (String, [String])? {
        var out = "", comments: [String] = [], current = "", depth = 0, quoted = false, escaped = false
        func put(_ ch: Character, masked: Bool) {
            let c = masked ? (masks[ch] ?? ch) : ch
            if depth > 0 { current.append(c) } else { out.append(c) }
        }
        for ch in text {
            if escaped { put(ch, masked: true); escaped = false; continue }
            if ch == "\\" { escaped = true; continue }
            if quoted { if ch == "\"" { quoted = false } else { put(ch, masked: true) }; continue }
            if depth > 0 {
                if ch == "(" { depth += 1; current.append(masks["("]!) }
                else if ch == ")" { depth -= 1; if depth == 0 { comments.append(current); current = ""; out.append(comment) } else { current.append(masks[")"]!) } }
                else if ch == "\"" { quoted = true } else { put(ch, masked: true) }
                continue
            }
            if ch == "\"" { quoted = true } else if ch == "(" { depth = 1 } else { out.append(ch) }
        }
        return depth > 0 || quoted ? nil : (out, comments)   // an unclosed quote or comment: nothing can be trusted
    }

    /// Exactly one `<address>`, or else one bare address; several addresses or a group are refused (nil).
    private static func split(_ s: String) -> (phrase: String, address: String)? {
        let opens = s.filter { $0 == "<" }.count, closes = s.filter { $0 == ">" }.count
        guard opens == closes, opens <= 1 else { return nil }
        guard let open = s.firstIndex(of: "<") else { return bare(s) }
        guard let close = s[open...].firstIndex(of: ">") else { return nil }
        let before = String(s[..<open]), after = String(s[s.index(after: close)...])
        guard !before.contains(where: { ",;:".contains($0) }), after.allSatisfy({ $0 == comment || $0.isWhitespace }) else { return nil }
        return (before, routeFree(String(s[s.index(after: open)..<close]).filter { !$0.isWhitespace }))
    }

    private static func bare(_ s: String) -> (phrase: String, address: String)? {
        guard !s.contains(where: { ",;:".contains($0) }) else { return nil }
        let atoms = s.split(whereSeparator: { $0 == " " || $0 == "\t" }).map(String.init)
        let addresses = atoms.filter { $0.contains("@") }
        guard addresses.count <= 1 else { return nil }
        return ("", addresses.first ?? "")
    }

    private static func routeFree(_ address: String) -> String {   // <@route:user@host>
        guard address.hasPrefix("@"), let colon = address.firstIndex(of: ":") else { return address }
        return String(address[address.index(after: colon)...])
    }

    private static func isPlausible(_ address: String) -> Bool {
        address.isEmpty || (address.contains("@") && !address.contains(where: { "<>,;()".contains($0) }))
    }
}
