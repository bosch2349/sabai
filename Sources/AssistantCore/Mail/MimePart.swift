import Foundation

/// One node of a parsed mail. Parsing never throws and never reads out of bounds.
struct MimePart {
    var headers: [(name: String, value: String)] = []
    var body = Data()
    var children: [MimePart] = []

    static let maxDepth = 24

    /// First header with this name, case-insensitive (like `msg[name]`).
    func header(_ name: String) -> String? {
        headers.first { $0.name.caseInsensitiveCompare(name) == .orderedSame }?.value
    }

    /// Depth-first, parent before children (like `msg.walk()`).
    func walk() -> [MimePart] { [self] + children.flatMap { $0.walk() } }

    // MARK: content type

    private var typeParts: (type: String, params: [String: String]) {
        let segments = splitParams(header("content-type") ?? "")
        let type = segments.first.map { PyText.strip($0).lowercased() } ?? ""
        return (type, MimePart.parameters(segments.dropFirst()))
    }

    /// `type/subtype`; a missing or malformed type is text/plain.
    var contentType: String {
        let t = typeParts.type
        let pieces = t.split(separator: "/", omittingEmptySubsequences: false)
        return pieces.count == 2 && !pieces[0].isEmpty && !pieces[1].isEmpty ? t : "text/plain"
    }
    var mainType: String { String(contentType.split(separator: "/")[0]) }
    var subType: String { String(contentType.split(separator: "/")[1]) }
    var charset: String? { typeParts.params["charset"].map { $0.lowercased() }.flatMap { $0.isEmpty ? nil : $0 } }
    var boundary: String? { typeParts.params["boundary"] }

    private func splitParams(_ text: String) -> [String] {
        var out: [String] = [], current = "", quoted = false, escaped = false
        for ch in text {
            if escaped { current.append(ch); escaped = false; continue }
            if quoted, ch == "\\" { current.append(ch); escaped = true; continue }
            if ch == "\"" { quoted.toggle() }
            if ch == ";", !quoted { out.append(current); current = "" } else { current.append(ch) }
        }
        out.append(current)
        return out
    }

    private static func parameters(_ segments: ArraySlice<String>) -> [String: String] {
        var out: [String: String] = [:]
        for segment in segments {
            guard let eq = segment.firstIndex(of: "=") else { continue }
            let key = PyText.strip(String(segment[..<eq])).lowercased()
            var value = PyText.strip(String(segment[segment.index(after: eq)...]))
            if value.count >= 2, value.hasPrefix("\""), value.hasSuffix("\"") {
                value = String(value.dropFirst().dropLast()).replacingOccurrences(of: "\\\"", with: "\"").replacingOccurrences(of: "\\\\", with: "\\")
            }
            if out[key] == nil { out[key] = value }
        }
        return out
    }

    // MARK: payload

    /// Body bytes after undoing base64 / quoted-printable.
    func decodedPayload() -> Data {
        switch PyText.strip(header("content-transfer-encoding") ?? "").lowercased() {
        case "base64": return BodyDecoding.base64(body)
        case "quoted-printable": return BodyDecoding.quotedPrintable(body)
        default: return body
        }
    }

    /// Longest text read from one part; the rest of a huge part is ignored.
    static let maxTextBytes = 400_000

    /// Decoded text of a text part (charset default UTF-8, never throws).
    func text() -> String {
        let payload = decodedPayload()
        return Charset.decodeBody(payload.prefix(Self.maxTextBytes), charset: charset, truncated: payload.count > Self.maxTextBytes)
    }
}
