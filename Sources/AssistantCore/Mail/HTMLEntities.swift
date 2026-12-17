import Foundation

/// Port of Python's html.unescape for numeric references and the common named ones.
/// Rare named entities stay as written; they are harmless text.
enum HTMLEntities {
    private static let named: [String: String] = [
        "amp": "&", "lt": "<", "gt": ">", "quot": "\"", "apos": "'", "nbsp": "\u{A0}", "copy": "©", "reg": "®",
        "trade": "™", "hellip": "…", "middot": "·", "bull": "•", "ndash": "–", "mdash": "—", "lsquo": "‘", "rsquo": "’",
        "ldquo": "“", "rdquo": "”", "laquo": "«", "raquo": "»", "times": "×", "divide": "÷", "euro": "€", "yen": "¥",
        "pound": "£", "cent": "¢", "deg": "°", "plusmn": "±", "para": "¶", "sect": "§", "larr": "←", "rarr": "→",
        "uarr": "↑", "darr": "↓", "check": "✓", "star": "☆", "hearts": "♥", "shy": "\u{AD}", "zwnj": "\u{200C}", "zwj": "\u{200D}",
        "ensp": "\u{2002}", "emsp": "\u{2003}", "thinsp": "\u{2009}", "Tab": "\t", "NewLine": "\n", "sol": "/", "bsol": "\\",
        "colon": ":", "period": ".", "comma": ",", "semi": ";", "commat": "@", "num": "#", "percnt": "%", "quest": "?",
        "excl": "!", "lowbar": "_", "hyphen": "‐", "dash": "‐", "equals": "=", "plus": "+", "lpar": "(", "rpar": ")",
        "lbrack": "[", "rbrack": "]", "lbrace": "{", "rbrace": "}", "grave": "`", "dollar": "$", "ast": "*", "verbar": "|",
        "hat": "^", "Hat": "^",
    ]
    /// Named references HTML5 also accepts without the closing semicolon.
    private static let legacy: Set<String> = ["amp", "lt", "gt", "quot", "nbsp", "copy", "reg", "deg", "plusmn", "para", "sect",
                                              "middot", "laquo", "raquo", "times", "divide", "yen", "pound", "cent", "shy"]
    private static let cp1252: [UInt32: UInt32] = [
        0x80: 0x20AC, 0x82: 0x201A, 0x83: 0x0192, 0x84: 0x201E, 0x85: 0x2026, 0x86: 0x2020, 0x87: 0x2021, 0x88: 0x02C6,
        0x89: 0x2030, 0x8A: 0x0160, 0x8B: 0x2039, 0x8C: 0x0152, 0x8E: 0x017D, 0x91: 0x2018, 0x92: 0x2019, 0x93: 0x201C,
        0x94: 0x201D, 0x95: 0x2022, 0x96: 0x2013, 0x97: 0x2014, 0x98: 0x02DC, 0x99: 0x2122, 0x9A: 0x0161, 0x9B: 0x203A,
        0x9C: 0x0153, 0x9E: 0x017E, 0x9F: 0x0178,
        0x81: 0x81, 0x8D: 0x8D, 0x8F: 0x8F, 0x90: 0x90, 0x9D: 0x9D, 0x0D: 0x0D,
    ]
    private static let reference = try! NSRegularExpression(pattern: "&(#[0-9]+;?|#[xX][0-9a-fA-F]+;?|[^\\t\\n\\f <&#;]{1,32};?)")

    static func unescape(_ text: String) -> String {
        guard text.contains("&") else { return text }
        let ns = text as NSString
        var out = "", last = 0
        for match in reference.matches(in: text, range: NSRange(location: 0, length: ns.length)) {
            out += ns.substring(with: NSRange(location: last, length: match.range.location - last))
            out += replacement(ns.substring(with: match.range(at: 1)))
            last = match.range.location + match.range.length
        }
        return out + ns.substring(from: last)
    }

    private static func replacement(_ ref: String) -> String {
        if ref.hasPrefix("#") { return numeric(ref) ?? "&" + ref }
        let body = ref.hasSuffix(";") ? String(ref.dropLast()) : ref
        if ref.hasSuffix(";"), let hit = named[body] { return hit }
        if !ref.hasSuffix(";"), legacy.contains(body), let hit = named[body] { return hit }
        for cut in stride(from: ref.count - 1, to: 1, by: -1) {   // longest legacy prefix: "&ampfoo" -> "&foo"
            let head = String(ref.prefix(cut))
            if legacy.contains(head), let hit = named[head] { return hit + ref.dropFirst(cut) }
        }
        return "&" + ref
    }

    private static func numeric(_ ref: String) -> String? {
        let digits = ref.dropFirst().trimmingCharacters(in: CharacterSet(charactersIn: ";"))
        let hex = digits.hasPrefix("x") || digits.hasPrefix("X")
        guard let value = UInt32(hex ? String(digits.dropFirst()) : String(digits), radix: hex ? 16 : 10) else { return "\u{FFFD}" }
        if let mapped = cp1252[value] { return String(Unicode.Scalar(mapped)!) }
        if value == 0 || (0xD800...0xDFFF).contains(value) || value > 0x10FFFF { return "\u{FFFD}" }
        if (0x1...0x8).contains(value) || (0xE...0x1F).contains(value) || (0x7F...0x9F).contains(value)
            || (0xFDD0...0xFDEF).contains(value) || value == 0xB || (value & 0xFFFE) == 0xFFFE { return "" }
        return String(Unicode.Scalar(value)!)
    }
}
