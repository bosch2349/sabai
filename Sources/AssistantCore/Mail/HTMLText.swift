import Foundation

enum HTMLText {
    private static let tag = try! NSRegularExpression(pattern: "<[^<>]+>")   // no "<" inside: keeps matching linear

    static func stripTags(_ text: String) -> String {
        tag.stringByReplacingMatches(in: text, range: NSRange(text.startIndex..., in: text), withTemplate: " ")
    }

    /// Replaces each `<script>…</script>` and `<style>…</style>` block with a space. One forward pass: each tag name
    /// keeps its next position and is searched again only when the pass has moved beyond it. A name with no further
    /// opening tag, or an opening tag with no closing tag, is finished for good. Total work stays linear.
    static func dropScriptAndStyle(_ html: String) -> String {
        let ns = html as NSString
        var out = "", pos = 0
        var next: [String: Int] = [:]   // name -> position of its next opening tag; absent = not searched yet; missing names are dropped
        var names = ["script", "style"]
        func search(_ name: String) -> Int? {
            if let cached = next[name], cached >= pos { return cached }
            let r = ns.range(of: "<" + name, options: .caseInsensitive, range: NSRange(location: pos, length: ns.length - pos))
            guard r.location != NSNotFound else { return nil }
            next[name] = r.location
            return r.location
        }
        while pos < ns.length {
            var best: (name: String, at: Int)?
            for name in names {
                guard let at = search(name) else { names.removeAll { $0 == name }; continue }
                if best == nil || at < best!.at { best = (name, at) }
            }
            guard let (name, at) = best else { break }
            let from = at + name.utf16.count + 1
            let close = ns.range(of: "</" + name + ">", options: .caseInsensitive, range: NSRange(location: from, length: ns.length - from))
            if close.location == NSNotFound { names.removeAll { $0 == name }; continue }
            out += ns.substring(with: NSRange(location: pos, length: at - pos)) + " "
            pos = close.location + close.length
        }
        return out + ns.substring(from: pos)
    }

    /// Visible text of an HTML mail, with whitespace collapsed.
    static func toText(_ html: String) -> String {
        PyText.collapse(HTMLEntities.unescape(stripTags(dropScriptAndStyle(html))))
    }
}
