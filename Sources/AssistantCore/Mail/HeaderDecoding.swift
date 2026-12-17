import Foundation

/// RFC 2047 encoded words, following Python's email.header.decode_header + make_header.
enum HeaderDecoding {
    private struct Chunk { var bytes: Data; var charset: String? }   // charset nil = plain text

    static let encodedWord = try! NSRegularExpression(pattern: "=\\?([^?]*?)\\?([qQbB])\\?(.*?)\\?=")

    /// Header text on one line: an encoded CR/LF in a name or subject must not forge report lines.
    /// An unknown charset or damaged bytes leave the raw header text, still flattened.
    /// Input over 10,000 and output over 1,000 characters are cut: no real subject or name is longer.
    static func decode(_ value: String?) -> String {
        let value = PyText.prefix(value ?? "", 10_000)
        return PyText.prefix(PyText.flatten(decodedText(value) ?? value), 1_000)
    }

    private static func decodedText(_ value: String) -> String? {
        guard encodedWord.firstMatch(in: value, range: NSRange(value.startIndex..., in: value)) != nil else { return value }
        var text = "", previous: String??
        for chunk in collapse(words(value)) {
            guard let piece = piece(chunk) else { return nil }
            if let last = previous {
                let lastEncoded = last.map { $0 != "us-ascii" } ?? false
                let nextEncoded = chunk.charset.map { $0 != "us-ascii" } ?? false
                let spaced = piece.unicodeScalars.first.map { PyText.isSpace($0) || "()\\".unicodeScalars.contains($0) } ?? false
                if lastEncoded ? (!nextEncoded && !spaced) : (nextEncoded && !spaced) { text += " " }
            }
            text += piece
            previous = .some(chunk.charset)
        }
        return text
    }

    private static func piece(_ chunk: Chunk) -> String? {
        guard let charset = chunk.charset else { return String(decoding: chunk.bytes, as: UTF8.self) }
        return Charset.decodeStrict(chunk.bytes, charset: charset)
    }

    /// Plain and encoded words in order; blanks between two encoded words are dropped.
    private static func words(_ value: String) -> [Chunk] {
        var out: [Chunk] = [], lastEnd = 0
        let ns = value as NSString
        for match in encodedWord.matches(in: value, range: NSRange(location: 0, length: ns.length)) {
            var gap = ns.substring(with: NSRange(location: lastEnd, length: match.range.location - lastEnd))
            if out.isEmpty { gap = String(gap.drop { $0 == " " || $0 == "\t" }) }
            let blank = !gap.isEmpty && gap.unicodeScalars.allSatisfy(PyText.isSpace)
            if !gap.isEmpty, !(blank && out.last?.charset != nil) { out.append(Chunk(bytes: Data(gap.utf8), charset: nil)) }
            out.append(encoded(ns.substring(with: match.range(at: 1)).lowercased(), ns.substring(with: match.range(at: 2)).lowercased(),
                               ns.substring(with: match.range(at: 3))))
            lastEnd = match.range.location + match.range.length
        }
        let tail = ns.substring(from: lastEnd)
        if !tail.isEmpty { out.append(Chunk(bytes: Data(tail.utf8), charset: nil)) }
        return out
    }

    private static func encoded(_ charset: String, _ encoding: String, _ text: String) -> Chunk {
        Chunk(bytes: encoding == "b" ? BodyDecoding.base64(Data(text.utf8)) : BodyDecoding.headerQ(text), charset: charset)
    }

    /// Neighbouring chunks with the same charset are joined before decoding (a character may span two words).
    private static func collapse(_ chunks: [Chunk]) -> [Chunk] {
        var out: [Chunk] = []
        for chunk in chunks {
            if let last = out.last, last.charset == chunk.charset {
                out[out.count - 1].bytes += (chunk.charset == nil ? Data(" ".utf8) : Data()) + chunk.bytes
            } else { out.append(chunk) }
        }
        return out
    }
}

