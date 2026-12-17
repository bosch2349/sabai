import Foundation

/// Subscription management/cancel link in a mail: https on the sender's own domain only (no phishing, no trackers).
enum ManageLink {
    private static let koreanSecondLevel: Set<String> = ["co", "or", "ne", "go", "ac", "com", "net", "org"]
    /// The whole opening tag first (bounded, so a tag that never ends costs 4,000 characters at most); `href` is looked for only inside it.
    private static let openTag = try! NSRegularExpression(pattern: #"<a\s[^<>]{0,4000}>"#, options: .caseInsensitive)
    private static let href = try! NSRegularExpression(pattern: #"href=["'](https://[^"'\s>]+)["']"#, options: .caseInsensitive)
    private static let manage = try! NSRegularExpression(pattern: #"해지|(구독|멤버십|자동\s*결제|정기\s*결제)\s*(관리|취소|해지|변경)|cancel|manage\s+(your\s+)?(subscription|membership|plan)"#, options: .caseInsensitive)
    private static let notManage = try! NSRegularExpression(pattern: #"unsubscribe|수신\s*거부|광고|\b(order|booking|reservation|appointment|class|lesson|session|visit|event)\b|주문|예약|진료"#, options: .caseInsensitive)
    private static let plainHost = try! NSRegularExpression(pattern: #"^https://([a-z0-9.-]+)(?:[/?#]|$)"#, options: .caseInsensitive)

    static func baseDomain(_ host: String) -> String {
        var h = host.lowercased()
        while h.hasSuffix(".") { h.removeLast() }
        let parts = h.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let keep = parts.count >= 3 && parts[parts.count - 1].count == 2 && koreanSecondLevel.contains(parts[parts.count - 2]) ? 3 : 2
        return parts.suffix(keep).joined(separator: ".")
    }

    /// The sender's own host, its parents down to the base domain, or its subdomains. Never siblings (not even www.),
    /// so mail from vendor.github.io cannot vouch for evil.github.io or www.github.io.
    /// Limit: without the public-suffix list, a shared host like github.io cannot be told from a company domain,
    /// so mail from `github.io` itself would vouch for every `*.github.io` site. Only the Korean two-level suffixes are known.
    static func sameSite(host: String, origin: String) -> Bool {
        guard isUsableDomain(origin), isUsableDomain(host) else { return false }
        let labels = origin.split(separator: ".", omittingEmptySubsequences: false).map(String.init)
        let baseCount = baseDomain(origin).split(separator: ".", omittingEmptySubsequences: false).count
        let parents = Set((0..<max(0, labels.count - baseCount + 1)).map { labels[$0...].joined(separator: ".") })
        return parents.contains(host) || host.hasSuffix("." + origin)
    }

    /// At least two labels, none empty (a trailing dot or "a..b" is refused), and not a bare suffix such as co.kr.
    static func isUsableDomain(_ name: String) -> Bool {
        let labels = name.split(separator: ".", omittingEmptySubsequences: false)
        guard labels.count >= 2, labels.allSatisfy({ !$0.isEmpty }) else { return false }
        return !(labels.count == 2 && labels[1].count == 2 && koreanSecondLevel.contains(String(labels[0])))
    }

    private static func hit(_ re: NSRegularExpression, _ text: String) -> Bool {
        re.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) != nil
    }

    /// Plain host only: no whitespace/controls (forged report lines), no backslash or userinfo,
    /// which browsers read differently (https://evil.example\@netflix.com goes to evil.example).
    private static func plainHost(of url: String) -> String? {
        guard let m = plainHost.firstMatch(in: url, range: NSRange(url.startIndex..., in: url)),
              !url.unicodeScalars.contains(where: { PyText.isSpace($0) || $0.value < 0x20 || $0.value == 0x7F || $0 == "\\" }) else { return nil }
        return (url as NSString).substring(with: m.range(at: 1)).lowercased()
    }

    static func find(in message: MimePart, sender: String) -> String? {
        guard let html = message.walk().first(where: { $0.contentType == "text/html" }), sender.contains("@") else { return nil }
        let raw = html.text()
        var origin = (sender.split(separator: "@", omittingEmptySubsequences: false).last.map(String.init) ?? "").lowercased()
        while origin.hasSuffix(".") || origin.hasSuffix(">") { origin.removeLast() }
        let ns = raw as NSString
        var pos = 0
        while pos < ns.length, let m = openTag.firstMatch(in: raw, range: NSRange(location: pos, length: ns.length - pos)) {
            let tagEnd = m.range.location + m.range.length
            pos = tagEnd
            let tag = ns.substring(with: m.range) as NSString
            guard let h = href.matches(in: tag as String, range: NSRange(location: 0, length: tag.length)).last else { continue }   // last href, like the old greedy pattern
            let close = ns.range(of: "</a>", options: .caseInsensitive, range: NSRange(location: tagEnd, length: ns.length - tagEnd))
            if close.location == NSNotFound { break }   // no closing tag anywhere after: no later link can match either
            pos = close.location + close.length
            guard close.location - tagEnd <= 2000 else { continue }
            let url = HTMLEntities.unescape(tag.substring(with: h.range(at: 1)))
            let text = HTMLEntities.unescape(HTMLText.stripTags(ns.substring(with: NSRange(location: tagEnd, length: close.location - tagEnd))))
            guard let host = plainHost(of: url) else { continue }
            if hit(manage, text), !hit(notManage, text), sameSite(host: host, origin: origin) { return url }
        }
        return nil
    }
}
