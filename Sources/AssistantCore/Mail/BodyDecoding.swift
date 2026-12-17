import Foundation

/// Transfer encodings and charsets. Lenient like Python's email package: damaged input never throws.
enum BodyDecoding {
    private static let sextet: [UInt8: UInt8] = {
        var table: [UInt8: UInt8] = [:]
        for (i, c) in "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/".utf8.enumerated() { table[c] = UInt8(i) }
        return table
    }()

    /// Skips characters outside the alphabet and stops at the padding that completes a quad.
    static func base64(_ input: Data) -> Data {
        var out = Data(), bits: UInt32 = 0, count = 0, pads = 0
        for byte in input {
            if byte == UInt8(ascii: "=") {
                pads += 1
                if count >= 2, count + pads >= 4 { break }
                continue
            }
            guard let value = sextet[byte] else { continue }
            bits = (bits << 6) | UInt32(value)
            count += 1
            if count == 4 { out.append(contentsOf: [UInt8(bits >> 16 & 0xFF), UInt8(bits >> 8 & 0xFF), UInt8(bits & 0xFF)]); bits = 0; count = 0 }
        }
        if count == 3 { out.append(contentsOf: [UInt8(bits >> 10 & 0xFF), UInt8(bits >> 2 & 0xFF)]) }
        if count == 2 { out.append(UInt8(bits >> 4 & 0xFF)) }
        return out
    }

    /// Q encoding of an encoded word: `_` is a space, `=XX` a byte, anything else stays.
    static func headerQ(_ text: String) -> Data {
        let l = [UInt8](text.utf8)
        var out = Data(), i = 0
        while i < l.count {
            if l[i] == UInt8(ascii: "_") { out.append(0x20); i += 1 }
            else if l[i] == UInt8(ascii: "="), i + 2 < l.count, let h = hexValue(l[i + 1]), let lo = hexValue(l[i + 2]) { out.append(h << 4 | lo); i += 3 }
            else { out.append(l[i]); i += 1 }
        }
        return out
    }

    private static func hexValue(_ byte: UInt8) -> UInt8? {
        switch byte {
        case 0x30...0x39: return byte - 0x30
        case 0x41...0x46: return byte - 0x41 + 10
        case 0x61...0x66: return byte - 0x61 + 10
        default: return nil
        }
    }

    /// Like Python's quopri.decodestring: trailing blanks dropped, soft breaks joined, CRLF becomes LF, bad escapes kept.
    static func quotedPrintable(_ input: Data, header: Bool = false) -> Data {
        let bytes = [UInt8](input)
        var out = Data(), pending = Data(), start = 0
        while start < bytes.count {
            var end = start
            while end < bytes.count, bytes[end] != 0x0A { end += 1 }
            var partial = end >= bytes.count
            var n = end - start
            if !partial { while n > 0, [0x20, 0x09, 0x0D].contains(bytes[start + n - 1]) { n -= 1 } }
            decodeLine(bytes[start..<(start + n)], header: header, partial: &partial, into: &pending)
            if !partial { out.append(pending); out.append(0x0A); pending = Data() }
            start = end + 1
        }
        out.append(pending)
        return out
    }

    private static func decodeLine(_ line: ArraySlice<UInt8>, header: Bool, partial: inout Bool, into new: inout Data) {
        let l = Array(line)
        var i = 0
        while i < l.count {
            let c = l[i]
            if c == UInt8(ascii: "_"), header { new.append(0x20); i += 1 }
            else if c != UInt8(ascii: "=") { new.append(c); i += 1 }
            else if i + 1 == l.count, !partial { partial = true; break }
            else if i + 1 < l.count, l[i + 1] == UInt8(ascii: "=") { new.append(c); i += 2 }
            else if i + 2 < l.count, let h = hexValue(l[i + 1]), let lo = hexValue(l[i + 2]) { new.append(h << 4 | lo); i += 3 }
            else { new.append(c); i += 1 }
        }
    }
}
