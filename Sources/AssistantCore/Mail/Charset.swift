import Foundation

enum Charset {
    /// nil for an unknown charset name or bytes that are not valid in it.
    static func decodeStrict(_ data: Data, charset: String) -> String? {
        let cf = CFStringConvertIANACharSetNameToEncoding(charset.trimmingCharacters(in: .whitespaces) as CFString)
        guard cf != kCFStringEncodingInvalidId else { return nil }
        let encoding = String.Encoding(rawValue: CFStringConvertEncodingToNSStringEncoding(cf))
        if encoding == .utf8 { return String(data: data, encoding: .utf8) }
        return String(data: data, encoding: encoding)
    }

    /// Mislabeled mail often uses the wider Windows variant of the declared charset.
    private static let wider = ["euc-kr": "cp949", "ks_c_5601-1987": "cp949", "gb2312": "gb18030", "gbk": "gb18030"]

    /// Body text: never throws; unknown or damaged charsets fall back to UTF-8 with replacement characters.
    /// `truncated`: the data was cut at a byte limit, perhaps inside a character; up to 3 trailing bytes are dropped until it decodes.
    static func decodeBody(_ data: Data, charset: String?, truncated: Bool = false) -> String {
        let name = (charset ?? "utf-8").lowercased()
        for cut in 0...(truncated ? 3 : 0) where data.count >= cut {
            let head = data.dropLast(cut)
            if let text = decodeStrict(Data(head), charset: name) ?? wider[name].flatMap({ decodeStrict(Data(head), charset: $0) }) { return text }
        }
        return String(decoding: data, as: UTF8.self)
    }
}
