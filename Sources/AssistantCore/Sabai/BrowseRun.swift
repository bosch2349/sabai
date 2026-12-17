import AppKit
import WebKit

/// One task on one website, in a window of Sabai's own. The AI proposes a step, BrowseRules decides, and the user approves anything that is sent.
/// The user signs in on the real page; Sabai waits, and never reads a password.
@MainActor
public final class BrowseRun: NSObject, ObservableObject {
    public enum State: Equatable {
        case working, asking(BrowseReply), waiting(String)   // waiting: the user does something on the page, then Sabai goes on by itself
        case question(String)   // the user answers in words
        case paused(String), finished(String), stopped
    }

    @Published public private(set) var state = State.working { didSet { if case .finished(let said) = state { onDone?(said) } } }
    public var onDone: ((String) -> Void)?
    @Published public private(set) var host: String
    @Published public private(set) var steps: [String] = []
    public let task: String
    public let webView: WKWebView
    private let start: URL, site: String, browser: Browser, tick: UInt64
    private let demoPages: [String: String]?   // path: HTML. Nothing is loaded from the network when given
    private let world = WKContentWorld.world(name: "sabai")
    private var loop: Task<Void, Never>?
    private var decision: CheckedContinuation<Bool, Never>?
    private var tried: [String: Int] = [:]
    private var submitted = false, opened = false, told: [String] = []
    public private(set) var sentAt: Date?   // when the user first approved a press: mail may come after this
    public var onAnswer: ((BrowseReply, Bool) -> Void)?
    public var onBox: (() -> Void)?   // the page itself asks something; only the user answers that
    private static let most = 25

    public init?(task: String, start: URL, brain: BrowseBrain, demoPages: [String: String]? = nil, signIns: WKWebsiteDataStore? = nil, tick: UInt64 = 300_000_000) {
        guard let host = start.host?.lowercased(), BrowseRules.isSecure(start) else { return nil }
        self.task = task; self.start = start; self.host = host; self.demoPages = demoPages; self.tick = tick
        site = CancelPlan.site(host); browser = Browser(brain)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = signIns ?? .nonPersistent()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 620), configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// The page as it is now, for the user's own browser.
    public var page: URL { webView.url.flatMap { BrowseRules.isSecure($0) ? $0 : nil } ?? start }

    public func begin() {
        if webView.configuration.websiteDataStore.isPersistent {
            guard !WebSignIns.clearing else { return state = .paused("Sabai is signing out of websites. Try again in a moment.") }
            WebSignIns.openTask = self
        }
        opened = true
        load(URLRequest(url: start)); goOn()
    }

    /// Stops, and takes the website off the screen.
    func leave() {
        stop()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    /// Again from the page on screen, after the user took a step there.
    public func goOn() {
        guard loop?.isCancelled != false, state != .stopped else { return }
        guard opened else { return begin() }   // the first page never came
        state = .working; tried = [:]; submitted = false
        loop = Task { [weak self] in await self?.work(); if !Task.isCancelled { self?.loop = nil } }
    }

    public func stop() {
        loop?.cancel()
        decide(false)
        webView.stopLoading()
        if case .finished = state { return }
        state = .stopped
    }

    /// The user's own answer, from a button. A Yes right after the question appeared was meant for the button that was there before.
    public func answer(_ yes: Bool) {
        if decision != nil, case .asking(let reply) = state {
            guard !yes || Date().timeIntervalSince(askedAt) > tooSoon else { return }
            onAnswer?(reply, yes)
            decide(yes)
        }
        if !yes { stop() }
    }

    /// The user's answer in words. It never approves a press.
    public func tell(_ answer: String) {
        guard case .question(let question) = state else { return }
        told.append("\(question) → \(answer.prefix(500))")
        goOn()
    }

    private func decide(_ yes: Bool) {
        decision?.resume(returning: yes); decision = nil
    }

    private var askedAt = Date.distantPast
    var tooSoon = 0.7   // seconds; tests answer at once

    private func work() async {
        for _ in 0..<Self.most {
            guard let now = await ready() else { return }
            let reply = await browser.next(BrowseRequest(task: task, page: now, done: steps, submitted: submitted, told: told))
            guard !Task.isCancelled else { return }
            if reply.act == "finish" { return state = .finished(now.heading.isEmpty ? reply.say : "\(reply.say) It says: “\(now.heading)”") }
            if reply.act == "ask" { return state = told.count < 8 ? .question(reply.say) : .paused("I have too many questions about this one. Could you take the next step?") }
            guard reply.act == "do", let item = now.items.first(where: { $0.index == reply.index }) else { return state = .paused(reply.say) }
            tried["\(now.url) \(reply.index) \(reply.text)", default: 0] += 1
            if tried["\(now.url) \(reply.index) \(reply.text)"]! > 2 { return state = .paused("I'm walking in circles here, so I stopped. Could you take the next step?") }
            if reply.approve {
                guard await ask(reply) else { return }
            }
            guard let fresh = await ready(), fresh.still == now.still, BrowseRules.totals(fresh) == BrowseRules.totals(now) else { continue }   // the page changed while the AI or the user was thinking: look again
            let before = Date()
            guard await act(item, reply.text, now.url) else { continue }
            if reply.approve, ["submit", "button", "link"].contains(item.kind) { sentAt = sentAt ?? before }
            steps.append(reply.did)
            submitted = reply.approve && ["submit", "button"].contains(item.kind)
            if submitted || reply.approve && item.kind == "link", await ready()?.still == now.still { return state = Task.isCancelled ? state : .paused("I pressed \"\(item.label)\" once, but the page still looks the same. Please check if it worked before I press anything again.") }
        }
        state = .paused("That took more steps than I expected, so I stopped.")
    }

    private func ask(_ reply: BrowseReply) async -> Bool {
        await point(reply.index, true)
        guard !Task.isCancelled else { return false }
        askedAt = Date()
        state = .asking(reply)
        let yes = await withCheckedContinuation { decision = $0 }
        await point(reply.index, false)
        guard !Task.isCancelled else { return false }   // the state already says why
        guard yes else { state = .stopped; return false }
        state = .working
        return true
    }

    /// The page once it stands still on the right website, with nothing on it that only the user may do. Nil when stopped.
    private func ready() async -> BrowsePage? {
        var last: BrowsePage?, looks = 0
        while !Task.isCancelled {
            try? await Task.sleep(nanoseconds: tick)
            looks += 1
            if looks == 100, state == .working { state = .waiting("This page keeps moving. I'll go on when it stands still.") }
            guard !webView.isLoading, let now = await look() else { continue }
            guard !Task.isCancelled else { return nil }
            guard now.still == last?.still else { last = now; continue }
            if let why = mine(now) { if state != .waiting(why) { state = .waiting(why) }; continue }
            if case .waiting = state { state = .working }
            return now
        }
        return nil
    }

    /// Why the user has to act here, or nil.
    private func mine(_ now: BrowsePage) -> String? {
        if let host = now.host, CancelPlan.site(host) != site { return "This page is on \(host), not \(site). Sign in only if you trust it. I'll go on when you are back." }
        return BrowseRules.handsOff(now)
    }

    private func look() async -> BrowsePage? {
        guard let json = try? await webView.callAsyncJavaScript(BrowseScript.look, contentWorld: world) as? String,
              let page = try? JSONDecoder().decode(BrowsePage.self, from: Data(json.utf8)), page.host == webView.url?.host?.lowercased() else { return nil }
        return page
    }

    private func act(_ item: BrowsePage.Item, _ text: String, _ url: String) async -> Bool {
        guard !Task.isCancelled, let data = try? JSONEncoder().encode(item), let json = String(data: data, encoding: .utf8) else { return false }
        let pressed = !["text", "message", "select"].contains(item.kind)
        do { return try await webView.callAsyncJavaScript(BrowseScript.act, arguments: ["url": url, "item": json, "text": text], contentWorld: world) as? Bool ?? pressed }
        catch { return pressed }   // after a press the page may already be gone; a box that could not be filled in is not filled in
    }

    private func point(_ index: Int, _ on: Bool) async { _ = try? await webView.callAsyncJavaScript(BrowseScript.point, arguments: ["index": index, "on": on], contentWorld: world) }

    private func load(_ request: URLRequest) {
        guard let demoPages else { return _ = webView.load(request) }
        webView.loadSimulatedRequest(request, responseHTML: demoPages[request.url?.path ?? ""] ?? "<p>Not found</p>")
    }
}

extension BrowseRun: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if let demoPages, action.navigationType != .other, demoPages[url.path] != nil { load(URLRequest(url: url)); return .cancel }
        return BrowseRules.isSecure(url) || url.scheme == "about" || action.targetFrame?.isMainFrame == false ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) { host = webView.url?.host?.lowercased() ?? "" }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, (error as NSError).domain == NSURLErrorDomain else { return }
        if case .finished = state { return }
        guard state != .stopped else { return }
        loop?.cancel(); decide(false)
        if webView.url == nil { opened = false }
        state = .paused("The page did not open. Check your connection and try again.")
    }

    /// Links that open a new window stay in this one.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.request.url?.scheme == "https" { load(action.request) }
        return nil
    }

    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async { _ = await box(message, "says", frame, asks: false) }
    /// A question of the page itself is always the user's to answer.
    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool { await box(message, "asks", frame, asks: true) }

    private func box(_ message: String, _ verb: String, _ frame: WKFrameInfo, asks: Bool) async -> Bool {
        guard let window = webView.window else { return false }
        onBox?()
        let alert = NSAlert()
        alert.messageText = "\(frame.request.url?.host ?? "The page") \(verb)"
        alert.informativeText = WatchText.clean(message, max: 500)
        alert.addButton(withTitle: "OK")
        if asks { alert.addButton(withTitle: "Cancel") }
        if asks { alert.buttons[0].keyEquivalent = "" }   // Return typed into the chat may not answer it
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
