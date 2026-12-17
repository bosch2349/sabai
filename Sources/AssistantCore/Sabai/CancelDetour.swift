import Foundation

/// Other ways to the cancel button, when the page shows none: pages on the same site, opened one after the other like a person would.
/// Nothing here cancels anything. Sabai only opens pages, and only before the first cancel button.
struct CancelDetour {
    static let most = 10
    private static let guesses = ["/", "/account", "/subscription", "/settings", "/billing"]
    private static let help = #"^(help|support|help (&|and) support|help cent(er|re)|customer (service|support)|faqs?|고객\s*센터|도움말|자주\s*묻는\s*질문)$"#
    private static let howTo = #"^how (to|do i|can i) (cancel|end) (my |your |a |the )?(subscription|membership|plan|free trial|trial)\??$|^(구독|멤버십|정기\s*결제)?\s*(해지|취소)\s*(방법|안내)$"#

    let site: String
    let mailed: [URL]
    private var routes: [URL]?
    private var seen: Set<String> = []
    private var opened = 0

    init(site: String, mailed: [URL]) { self.site = site; self.mailed = mailed.filter { Self.isPlainPage($0, on: site) } }

    /// The user signs in now: pages that only showed the sign-in are worth another look.
    mutating func restart() { seen = []; routes = nil }

    /// The next page to look at; nil when every way was tried.
    mutating func next(from page: CancelPage) -> URL? {
        seen.insert(Self.key(page.url))
        let host = CancelPlan.site(page.host) == site ? page.host : site
        let ahead = routes ?? mailed + Self.guesses.compactMap { URL(string: "https://\(host)\($0)") } + links(page, Self.help)
        var left = links(page, Self.howTo) + ahead
        defer { routes = left }
        while opened < Self.most, !left.isEmpty {
            let url = left.removeFirst()
            if seen.insert(Self.key(url.absoluteString)).inserted { opened += 1; return url }
        }
        return nil
    }

    private func links(_ page: CancelPage, _ words: String) -> [URL] {
        page.items.filter { $0.leads && $0.text.matches(words, .caseInsensitive) }
            .compactMap { URL(string: $0.href, relativeTo: URL(string: page.url))?.absoluteURL }
            .filter { $0.scheme == "https" && CancelPlan.site($0.host ?? "") == site && $0.query == nil && (!Self.acts($0.path) || (($0.host ?? "") + $0.path).matches(Self.explains, .caseInsensitive)) }
    }

    private static let explains = #"\b(help|support|faqs?|hc|articles?|how-to)\b"#
    private static func acts(_ path: String) -> Bool { path.matches("cancel|unsub|terminate|delete|remove|close|confirm|revoke|disable|stop|log-?out|sign-?out|opt-?out", .caseInsensitive) }

    /// A link from a mail that only shows a page. One that may cancel by being opened, or that carries a personal code, stays closed.
    static func isPlainPage(_ url: URL, on site: String) -> Bool {
        url.scheme == "https" && url.user == nil && url.port == nil && url.query == nil && CancelPlan.site(url.host ?? "") == site
            && url.path.matches(#"^(/(my|your|user|me|en|ko|us|kr|accounts?|my-?account|subscriptions?|memberships?|billing|payments?|plans?|settings|manage|overview|profile|preferences|help|support)){1,4}/?\z"#, .caseInsensitive)
    }

    /// Only the user can go on here: signing in, a code, a question. Sabai stays where it is.
    static func isForTheUser(_ page: CancelPage) -> Bool {
        page.signIn || page.typing || page.asks
            || page.host.matches(#"^(login|signin|auth|sso)\."#)
            || page.path.matches(#"/(log-?in|sign-?in|auth\w*|sso|oauth\w*|verif\w*|challenge|password\w*|2fa|mfa|otp|forgot[\w-]*|reset[\w-]*|recover[\w-]*|sign-?up|register|join)\b"#, .caseInsensitive)
            || page.text.matches(#"(sent|e-?mailed) (you )?(a|an|the) .{0,20}(link|code|e-?mail)|check your (e-?mail|inbox|phone)|enter (the|your|a) .{0,20}(code|e-?mail|password|phone)|(verification|security|one-time|login) code|verify (your|it.s|that|you)|passkey|two-factor|continue with (google|apple|e-?mail|facebook)|로그인|인증\s*(번호|코드)|본인\s*확인"#, .caseInsensitive)
    }

    static func isBlocked(_ text: String) -> Bool {
        text.matches(#"\b(robot|captcha|(are )?you are (a )?human|are you (a )?human|unusual (traffic|activity)|access denied|has been denied|too many requests|rate limit|checking your browser|just a moment|you have been blocked|forbidden|not a bot|you were a bot|automation tools?|automated (requests?|access|traffic)|verifying you|security of your connection|requests? (blocked|unsuccessful)|pardon our interruption|enable (js|javascript))\b|자동\s*입력|접근이?\s*(차단|거부)"#, .caseInsensitive)
    }

    static func key(_ url: String) -> String {
        guard let parts = URLComponents(string: url) else { return url }
        return (parts.host ?? "").lowercased() + (parts.path.isEmpty ? "/" : parts.path)
    }
}
