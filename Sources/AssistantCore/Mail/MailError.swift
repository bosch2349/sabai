import Foundation

/// A message that is safe to show to the user and the model: never contains a mail address.
public struct MailError: Error, LocalizedError, Equatable {
    /// Callers match on `kind`, never on the text.
    public enum Kind: Equatable { case other, signedOut, noSavedLogin, legacyScope }
    public let message: String
    public let kind: Kind
    public let status: Int?   // the HTTP status of a failed Gmail call
    public init(_ message: String, kind: Kind = .other, status: Int? = nil) { self.message = message; self.kind = kind; self.status = status }
    public var errorDescription: String? { message }

    /// Sabai's account was changed outside the app (ua-cli google use) while a screen for the old one was open.
    public static let accountChanged = MailError("Sabai is now set to another account, so nothing was read or saved. Close Sabai and open it again.")

    /// What the app shows. The message may name the command-line tool, so a typed kind decides the wording.
    public var appText: String {
        switch kind {
        case .signedOut, .noSavedLogin: return "Your Google sign-in has ended. Connect Gmail again."
        case .legacyScope: return "Sabai needs a newer Gmail permission. Connect Gmail again."
        case .other: return message
        }
    }
}

/// Text helpers that follow Python's `str` rules, so reports match the Python scan.
enum PyText {
    static func isSpace(_ s: Unicode.Scalar) -> Bool {
        switch s.value {
        case 0x09...0x0D, 0x1C...0x20, 0x85, 0xA0, 0x1680, 0x2000...0x200A, 0x2028, 0x2029, 0x202F, 0x205F, 0x3000: return true
        default: return false
        }
    }

    /// `" ".join(text.split())`
    static func flatten(_ text: String) -> String {
        var words: [String] = [], current = String.UnicodeScalarView()
        for s in text.unicodeScalars {
            if isSpace(s) {
                if !current.isEmpty { words.append(String(current)); current = .init() }
            } else { current.append(s) }
        }
        if !current.isEmpty { words.append(String(current)) }
        return words.joined(separator: " ")
    }

    /// `re.sub(r"\s+", " ", text)`: runs of whitespace become one space; the ends are kept.
    static func collapse(_ text: String) -> String {
        var out = String.UnicodeScalarView(), inSpace = false
        for s in text.unicodeScalars {
            if isSpace(s) { if !inSpace { out.append(" ") }; inSpace = true } else { out.append(s); inSpace = false }
        }
        return String(out)
    }

    static func strip(_ text: String) -> String {
        var scalars = Substring(text).unicodeScalars[...]
        while let f = scalars.first, isSpace(f) { scalars = scalars.dropFirst() }
        while let l = scalars.last, isSpace(l) { scalars = scalars.dropLast() }
        return String(scalars)
    }

    static func prefix(_ text: String, _ count: Int) -> String {
        var view = String.UnicodeScalarView()
        view.append(contentsOf: text.unicodeScalars.prefix(count))
        return String(view)
    }

    /// Code-point order, like Python's string comparison.
    static func less(_ a: String, _ b: String) -> Bool {
        a.unicodeScalars.lexicographicallyPrecedes(b.unicodeScalars) { $0.value < $1.value }
    }

    /// `[A-Za-z0-9._@+][A-Za-z0-9._@+-]*` full match: safe to place on a command line or in a file name.
    static func isPlain(_ text: String) -> Bool {
        guard let first = text.unicodeScalars.first else { return false }
        func ok(_ s: Unicode.Scalar, dash: Bool) -> Bool {
            switch s {
            case "a"..."z", "A"..."Z", "0"..."9", ".", "_", "@", "+": return true
            case "-": return dash
            default: return false
            }
        }
        return ok(first, dash: false) && text.unicodeScalars.allSatisfy { ok($0, dash: true) }
    }

    static func hex(_ bytes: [UInt8]) -> String { bytes.map { String(format: "%02x", $0) }.joined() }
}

extension String {
    func matches(_ pattern: String, _ options: NSRegularExpression.Options = []) -> Bool {
        guard let re = try? NSRegularExpression(pattern: pattern, options: options) else { return false }
        return re.firstMatch(in: self, range: NSRange(startIndex..., in: self)) != nil
    }
}
