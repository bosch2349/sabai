import Foundation

enum MimeParser {
    static func parse(_ data: Data) -> MimePart { parse([UInt8](data), depth: 0) }

    private static func parse(_ bytes: [UInt8], depth: Int) -> MimePart {
        var part = MimePart()
        let split = splitHeaders(bytes)
        part.headers = split.headers
        part.body = Data(bytes[split.bodyStart...])
        guard depth < MimePart.maxDepth else { return part }
        if part.mainType == "multipart", let boundary = part.boundary, !boundary.isEmpty {
            part.children = parts(of: bytes[split.bodyStart...], boundary: boundary).map { parse($0, depth: depth + 1) }
        } else if part.contentType == "message/rfc822", !part.body.isEmpty {
            part.children = [parse([UInt8](part.body), depth: depth + 1)]
        }
        if !part.children.isEmpty { part.body = Data() }   // the children hold the content; keep it once
        return part
    }

    /// Line ranges including their terminators (\r\n, \n or a lone \r).
    private static func lines(_ bytes: ArraySlice<UInt8>) -> [Range<Int>] {
        var out: [Range<Int>] = [], start = bytes.startIndex, i = bytes.startIndex
        while i < bytes.endIndex {
            if bytes[i] == 0x0A { out.append(start..<(i + 1)); start = i + 1 }
            else if bytes[i] == 0x0D {
                let end = (i + 1 < bytes.endIndex && bytes[i + 1] == 0x0A) ? i + 2 : i + 1
                out.append(start..<end); start = end; i = end - 1
            }
            i += 1
        }
        if start < bytes.endIndex { out.append(start..<bytes.endIndex) }
        return out
    }

    private static func content(_ bytes: ArraySlice<UInt8>, _ range: Range<Int>) -> ArraySlice<UInt8> {
        var end = range.upperBound
        while end > range.lowerBound, bytes[end - 1] == 0x0A || bytes[end - 1] == 0x0D { end -= 1 }
        return bytes[range.lowerBound..<end]
    }

    private static func isHeaderLine(_ line: ArraySlice<UInt8>) -> Bool {
        guard let first = line.first else { return false }
        if first == 0x20 || first == 0x09 { return true }   // continuation
        guard let colon = line.firstIndex(of: 0x3A), colon > line.startIndex else { return false }
        return line[line.startIndex..<colon].allSatisfy { $0 >= 0x21 && $0 <= 0x7E }
    }

    static func splitHeaders(_ bytes: [UInt8]) -> (headers: [(name: String, value: String)], bodyStart: Int) {
        var raw: [[UInt8]] = [], bodyStart = bytes.count
        for range in lines(bytes[...]) {
            let line = content(bytes[...], range)
            if line.isEmpty { bodyStart = range.upperBound; break }
            guard isHeaderLine(line) else { bodyStart = range.lowerBound; break }
            if (line.first == 0x20 || line.first == 0x09), !raw.isEmpty { raw[raw.count - 1] += line } else { raw.append(Array(line)) }
        }
        return (raw.compactMap(header), min(bodyStart, bytes.count))
    }

    private static func header(_ line: [UInt8]) -> (name: String, value: String)? {
        guard let colon = line.firstIndex(of: 0x3A) else { return nil }
        let value = String(decoding: line[(colon + 1)...], as: UTF8.self)
        return (String(decoding: line[..<colon], as: UTF8.self), String(value.drop { $0 == " " || $0 == "\t" }))
    }

    /// The pieces between boundary lines. A missing closing boundary is tolerated.
    private static func parts(of body: ArraySlice<UInt8>, boundary: String) -> [[UInt8]] {
        let dash = Array(("--" + boundary).utf8)
        var out: [[UInt8]] = [], start: Int?
        for range in lines(body) {
            let line = content(body, range)
            if let kind = boundaryKind(line, dash) {
                if let s = start { out.append(Array(body[s..<max(s, trimmedEnd(body, range.lowerBound))])) }
                start = kind == .end ? nil : range.upperBound
                if kind == .end { return out }
            }
        }
        if let s = start, s <= body.endIndex { out.append(Array(body[s...])) }
        return out
    }

    /// The line break before a boundary belongs to the boundary.
    private static func trimmedEnd(_ body: ArraySlice<UInt8>, _ at: Int) -> Int {
        var end = at
        if end > body.startIndex, body[end - 1] == 0x0A { end -= 1 }
        if end > body.startIndex, body[end - 1] == 0x0D { end -= 1 }
        return end
    }

    private enum BoundaryKind { case part, end }

    private static func boundaryKind(_ line: ArraySlice<UInt8>, _ dash: [UInt8]) -> BoundaryKind? {
        guard line.count >= dash.count, Array(line.prefix(dash.count)) == dash else { return nil }
        var rest = line.dropFirst(dash.count)
        var kind = BoundaryKind.part
        if rest.starts(with: [0x2D, 0x2D]) { kind = .end; rest = rest.dropFirst(2) }
        return rest.allSatisfy { $0 == 0x20 || $0 == 0x09 } ? kind : nil
    }
}
