import AppKit
import WebKit

/// The sign-ins the user made in Sabai's cancel window: cookies kept by WebKit on this Mac, apart from Safari and Chrome. Never a password.
@MainActor
public enum WebSignIns {
    public static let store = WKWebsiteDataStore(forIdentifier: UUID(uuidString: "5ABA1C00-0000-4000-8000-000000000001")!)

    private static let unfinished = "signInsToClear"
    static var clearing = false
    static weak var open: CancelRun?   // the runs that use these sign-ins
    static weak var openTask: BrowseRun?

    /// Signs out of every website at once. The open page goes first, so it cannot write a cookie back.
    public static func clear(_ other: WKWebsiteDataStore? = nil) async {
        clearing = true
        UserDefaults.standard.set(true, forKey: unfinished)
        open?.leave(); openTask?.leave()
        await (other ?? store).removeData(ofTypes: WKWebsiteDataStore.allWebsiteDataTypes(), modifiedSince: .distantPast)
        UserDefaults.standard.removeObject(forKey: unfinished)
        clearing = false
    }

    /// At launch: the app was closed in the middle of signing out.
    public static func finishClearing() async { if UserDefaults.standard.bool(forKey: unfinished) { await clear() } }
}

/// One cancellation in a web view of its own. The user signs in on the real page; Sabai never reads what is typed. The sign-in is kept in `signIns`.
@MainActor
public final class CancelRun: NSObject, ObservableObject {
    public enum State: Equatable { case starting, signIn, working,   // starting: nothing was pressed yet
         asking(CancelAsk), needsUser(String), done(String), stopped, failed(String) }

    @Published public private(set) var state = State.starting
    @Published public private(set) var host: String
    @Published public private(set) var searching = false   // the page had no cancel button: Sabai looks at other pages of the site
    @Published public private(set) var gaveUp = false      // every way was tried, and no cancel button was found
    public let name: String
    public let webView: WKWebView
    public var onDone: ((String) -> Void)?
    public var onBox: (() -> Void)?   // the page itself asks something; only the user answers that
    public var onAnswer: ((CancelAsk, Bool) -> Void)?
    public private(set) var began = Date()   // mail about the cancellation comes after this
    var plan: CancelPlan
    private var detour: CancelDetour
    private var verdict = ""        // why the search ended
    private var origin: URL?         // the page Sabai left to look around
    private var lookedAt: Set<String> = []
    private var status = 200         // how the website answered the last page
    private let start: URL
    private let demoPages: [String: String]?   // path: HTML. Nothing is loaded from the network when given
    private let tick: UInt64
    private var loop: Task<Void, Never>?
    private let world = WKContentWorld.world(name: "sabai")   // the page cannot see or change this script

    public init?(name: String, start: URL, others: [URL] = [], demoPages: [String: String]? = nil, signIns: WKWebsiteDataStore? = nil, tick: UInt64 = 700_000_000) {
        guard start.scheme == "https", let host = start.host else { return nil }
        self.name = name; self.start = start; self.host = host; self.demoPages = demoPages; self.tick = tick
        plan = CancelPlan(start: start, name: name)
        detour = CancelDetour(site: plan.site, mailed: others)
        let config = WKWebViewConfiguration()
        config.websiteDataStore = signIns ?? .nonPersistent()
        webView = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 620), configuration: config)
        super.init()
        webView.navigationDelegate = self
        webView.uiDelegate = self
    }

    /// The page as it is now, for the user's own browser.
    public var page: URL { webView.url.flatMap { $0.scheme == "https" ? $0 : nil } ?? start }

    /// Stops, and takes the website off the screen.
    func leave() {
        stop()
        webView.stopLoading()
        webView.loadHTMLString("", baseURL: nil)
    }

    public func begin() {
        began = Date()
        if webView.configuration.websiteDataStore.isPersistent {
            guard !WebSignIns.clearing else { return state = .failed("Sabai is signing out of websites. Try again in a moment.") }
            WebSignIns.open = self
        }
        load(URLRequest(url: start))
        loop = Task { [weak self] in
            while !Task.isCancelled, let self, await self.step() { try? await Task.sleep(nanoseconds: self.tick) }
        }
    }

    public func stop() {
        loop?.cancel()
        if case .done = state { return }
        state = .stopped
    }

    /// The user's own answer, from a button. A Yes right after the question appeared was meant for the button that was there before.
    public func answer(_ yes: Bool) {
        guard case .asking(let ask) = state else { return }
        guard !yes || Date().timeIntervalSince(askedAt) > tooSoon else { if replaced { wasted += 1 }; return }
        onAnswer?(ask, yes)
        guard yes else { return stop() }
        approved = ask; state = .working
    }

    private(set) var approved: CancelAsk? // good for one press of that button on that page
    private var askedAt = Date.distantPast
    var tooSoon = 0.7   // seconds; tests answer at once
    private var sure = false   // the last press had its own Yes, and the page is still the one it was on
    private var landed = false // at least one press with a Yes reached its button
    private var replaced = false // the question took the place of another one
    private var wasted = 0     // a Yes for a page that had changed by then
    public private(set) var saidYes = false   // Sabai tried to press a button after a Yes

    private var pressedOnce = false
    private static let secondThought = 7   // looks before a first press that has no question, about five seconds
    private var last: CancelPage?
    private var pages = 0   // looks in a row that found the same page

    private var misses = 0
    private var restless = 0   // looks in a row without a page that stands still
    private var said: String?  // the page's "has been cancelled" at the last look

    /// Acts only on a page that looked the same three times in a row. False ends the loop.
    private func step() async -> Bool {
        restless += 1
        if restless > 20, state == .starting || state == .working || state == .signIn && plan.cancelling { state = .needsUser(CancelPlan.changing) }
        guard !webView.isLoading, let page = await look(), !Task.isCancelled else { return !Task.isCancelled }
        if let said = result(page) { state = .done(said); onDone?(said); return false }
        pages = page.still == last ? pages + 1 : 0
        if pages == 0, last != nil { void() }
        last = page.still
        guard pages >= 2 else { return true }
        restless = 0
        let before = plan
        switch plan.next(page) {
        case .signIn: if searching || gaveUp { detour.restart(); searching = false; gaveUp = false }; state = .signIn
        case .needsUser(let why) where isLost(why, page):
            guard pages >= (searching ? 4 : Self.secondThought) else { break }   // the user gets a moment to press Stop
            if gaveUp { state = .needsUser(verdict) } else if isRefused(page) { giveUp(CancelPlan.refused(site)) } else if let url = detour.next(from: page) { goLook(at: url) } else { giveUp(CancelPlan.nowhere(lookedAt.count, site)) }
        case .needsUser(let why): if pages >= 4 || !CancelPlan.patient.contains(why) { if searching { detour.restart(); searching = false }; state = .needsUser(why) }
        case .press(let item) where !pressedOnce && !plan.needsYes(item, after: landed) && pages < Self.secondThought:   // maybe signed in from last time: the user gets a moment to press Stop
            plan = before; state = .starting; restless = 0
        case .press(let item) where plan.needsYes(item, after: landed):
            let ask = CancelAsk(item, on: page, name: name)
            if ask == approved { await pressed(item, on: page, before, sure: true) } else { plan = before; show(ask) }
        case .press(let item): await pressed(item, on: page, before, sure: false)
        case .done: break   // the next look says it
        }
        return true
    }

    /// No way on, and no cancel button was pressed yet: Sabai may look somewhere else. A page for the user is never left.
    private func isLost(_ why: String, _ page: CancelPage) -> Bool {
        guard !plan.cancelling, !CancelDetour.isForTheUser(page) else { return false }
        return why == CancelPlan.lost || searching && CancelPlan.site(page.host) != plan.site && !page.host.matches(#"^(accounts?|id|identity|secure)\."#)
    }

    public var site: String { plan.site }

    /// The website does not want a program here, so Sabai asks it for nothing more.
    private func isRefused(_ page: CancelPage) -> Bool { [401, 403, 429, 503].contains(status) || CancelDetour.isBlocked(page.text) }

    /// Back to the page where the search began, so the user is not left on one that Sabai only tried.
    private func giveUp(_ why: String) {
        let back = searching && status != 403 && status != 429 ? origin : nil
        searching = false; gaveUp = true; verdict = why; state = .needsUser(why)
        if let back, back != webView.url { last = nil; load(URLRequest(url: back)) }
    }

    private func goLook(at url: URL) {
        if !searching { origin = webView.url }
        searching = true; state = .working; last = nil
        load(URLRequest(url: url))
    }

    private func void() {
        if approved != nil { wasted += 1 }
        approved = nil
    }

    private func show(_ ask: CancelAsk) {
        void(); sure = false
        guard wasted < 3 else { return state = .needsUser(CancelPlan.changing) }
        guard state != .asking(ask) else { return }
        if case .asking = state { replaced = true } else { replaced = false }
        askedAt = Date(); searching = false; gaveUp = false; state = .asking(ask)
    }

    /// The result page may count down or move on by itself, so two looks with the same words are enough.
    private func result(_ page: CancelPage) -> String? {
        var plan = plan
        guard case .done(let now) = plan.next(page) else { said = nil; return nil }
        defer { said = now }
        return said == now ? now : nil
    }

    private func look() async -> CancelPage? {
        guard let json = try? await webView.callAsyncJavaScript(Self.lookScript, contentWorld: world) as? String else { return nil }
        guard let page = try? JSONDecoder().decode(CancelPage.self, from: Data(json.utf8)), page.host == webView.url?.host?.lowercased() else { return nil }
        return page
    }

    /// A press that did not land is not counted: the same button is tried again once the page is free.
    private func pressed(_ item: CancelPage.Item, on page: CancelPage, _ before: CancelPlan, sure: Bool) async {
        pressedOnce = true; self.sure = sure; saidYes = saidYes || sure   // first: the page may ask "Are you sure?" during the press
        if misses == 0 { state = .working }
        let hit = await press(item, on: page)
        guard !isOver else { return }   // the user pressed Stop meanwhile
        if hit { misses = 0; wasted = 0; approved = nil; landed = landed || sure } else {
            plan = before; misses += 1; self.sure = false
            if misses >= 2 { state = .needsUser(CancelPlan.covered) }
        }
        last = nil
    }

    /// Presses the very button that was read: same page, same words, still there and in sight. Nothing otherwise.
    private func press(_ item: CancelPage.Item, on page: CancelPage) async -> Bool {
        let landed = try? await webView.callAsyncJavaScript(Self.pressScript, arguments: ["index": item.index, "text": item.text, "url": page.url], contentWorld: world) as? Bool
        return landed != .some(false)   // no answer: the page is already gone, so it was pressed
    }

    private func load(_ request: URLRequest) {
        guard let demoPages else { return _ = webView.load(request) }
        webView.loadSimulatedRequest(request, responseHTML: demoPages[request.url?.path ?? ""] ?? "<p>Not found</p>")
    }

    private static let words = "const words = e => (e.innerText || e.value || e.getAttribute('aria-label') || '').replace(/\\s+/g, ' ').trim().slice(0, 80);"
    private static let lookScript = words + """
    const clear = e => { for (let n = e; n; n = n.parentElement || n.getRootNode().host) if (+getComputedStyle(n).opacity < 0.1) return false; return true; };
    const inside = r => r.width > 0 && r.height > 0 && r.right + scrollX > 0 && r.bottom + scrollY > 0 && r.left < innerWidth;
    const seen = e => e.getClientRects().length > 0 && getComputedStyle(e).visibility !== 'hidden' && getComputedStyle(e).pointerEvents !== 'none' && !e.disabled
      && e.getAttribute('aria-disabled') !== 'true' && !e.closest('[aria-hidden=true],[inert]') && inside(e.getBoundingClientRect()) && clear(e);
    const all = (root, css) => [...root.querySelectorAll(css)].filter(seen);
    const cookies = e => /cookie|consent|쿠키/i.test(e.innerText) && !/cancel|해지/i.test(e.innerText);
    const root = all(document, 'dialog[open],[role=dialog],[role=alertdialog],[aria-modal=true]').filter(e => !cookies(e)).pop() || document;
    const found = all(root, 'a[href],button,[role=button],[role=link],[role=menuitem],input[type=submit],input[type=button]');
    globalThis.sabaiItems = found;
    const extra = root => [...root.querySelectorAll('*')].flatMap(e => e.tagName === 'TEXTAREA' && e.readOnly ? [e.value] : e.shadowRoot ? [...[...e.shadowRoot.children].map(c => c.innerText || ''), ...extra(e.shadowRoot)] : []);
    // Each piece of text by its own place: what can be read, and what cannot (see-through or pushed out to the left). A sentence with a copy in sight is not hidden.
    const lines = { shown: new Map(), hidden: new Map() };
    const range = document.createRange();
    const block = e => { while (e.parentElement && getComputedStyle(e).display.startsWith('inline')) e = e.parentElement; return e; };
    const add = (kind, e, words) => lines[kind].set(e, (lines[kind].get(e) || '') + words);
    // Outside the window, text can be scrolled to, unless it is fixed there or cut off by a box.
    const parked = p => { for (let n = p; n; n = n.parentElement || n.getRootNode().host) if (/fixed|sticky/.test(getComputedStyle(n).position)) return true; return false; };
    const cutOff = (p, r) => { for (let n = p; n && n !== document.body; n = n.parentElement || n.getRootNode().host) { const b = n.getBoundingClientRect(); if (getComputedStyle(n).overflow !== 'visible' && (r.top >= b.bottom || r.bottom <= b.top || r.left >= b.right || r.right <= b.left)) return true; } return false; };
    const walk = root => { const walker = document.createTreeWalker(root, NodeFilter.SHOW_TEXT | NodeFilter.SHOW_ELEMENT);
    for (let t = walker.nextNode(); t; t = walker.nextNode()) {
      if (t.nodeType === 1) { if (t.shadowRoot) walk(t.shadowRoot); if (t.tagName === 'BR') for (const kind of ['shown', 'hidden']) add(kind, block(t), '\\n'); continue; }
      const p = t.parentElement;
      if (!p || !t.data.trim() || /^(SCRIPT|STYLE|NOSCRIPT|TEMPLATE)$/.test(p.tagName) || !p.getClientRects().length || getComputedStyle(p).visibility === 'hidden') continue;
      range.selectNodeContents(t);
      const r = range.getBoundingClientRect(), faint = !clear(p), outside = r.bottom <= 0 || r.top >= innerHeight, away = r.right + scrollX <= 0 || outside && parked(p);
      let there = !faint && !away && inside(r) && !cutOff(p, r);
      if (there && !outside) { const hit = root.elementFromPoint(Math.max(r.left, 0) + Math.min(r.width, innerWidth) / 2, Math.min(Math.max(r.top + r.height / 2, 1), innerHeight - 1)); there = !!hit && (hit.contains(p) || p.contains(hit) && getComputedStyle(hit).display.startsWith('inline')); }
      for (const kind of [there ? 'shown' : '', faint || away ? 'hidden' : '']) if (kind) add(kind, block(p), t.data.replace(/\\s+/g, ' '));
    } };
    walk(document);
    const read = kind => [...lines[kind].values()].map(v => v.trim()).join('\\n').slice(0, 60000);
    const text = [(document.body && document.body.innerText) || '', ...extra(document)].join('\\n');
    const label = e => (e.tagName === 'OPTION' ? e.text : (e.labels && e.labels[0] && e.labels[0].innerText) || e.getAttribute('aria-label') || e.innerText || (e.nextSibling && e.nextSibling.textContent) || '').replace(/\\s+/g, ' ').trim().slice(0, 300);
    const on = e => !!(e.checked || e.selected || ['aria-checked', 'aria-pressed', 'aria-selected'].some(a => e.getAttribute(a) === 'true'));
    const shadowed = extra(root);
    const box = document.activeElement;
    return JSON.stringify({
      url: location.href,
      text: text.slice(0, 60000), cut: text.length > 60000, shown: read('shown'), hidden: read('hidden'),
      items: found.map((e, index) => ({ index, text: words(e), href: e.getAttribute('href') || '' })).filter(i => i.text).slice(0, 500),
      dialog: root === document ? '' : [root.innerText || ' ', ...shadowed].join('\\n').slice(0, 20000),
      signIn: all(document, 'input[type=password],input[autocomplete=one-time-code],iframe[src*=captcha],iframe[src*=challenges]').some(e => e.tagName !== 'IFRAME' || e.offsetHeight >= 70),
      typing: !!box && (box.tagName === 'IFRAME' || box.matches('input:not([type=radio]):not([type=checkbox]):not([type=button]):not([type=submit]),textarea') && !!box.value),
      asks: all(document, 'input:not([type]),input[type=email],input[type=tel],input[type=text],input[type=number],input[type=radio],textarea,[role=radio]')
        .some(e => !e.readOnly && (!e.value || e.value !== e.defaultValue || /radio|textarea/.test(e.type)) && !e.closest('footer,[role=search]') && !/search|검색/i.test([e.name, e.placeholder, e.getAttribute('aria-label'), e.getAttribute('role')].join(' ')) && e.name !== 'q'),
      choices: [...root.querySelectorAll('input[type=radio],input[type=checkbox],[role=radio],[role=checkbox],[role=switch],[role=option],[aria-pressed],option')]
        .filter(e => e.tagName === 'OPTION' ? seen(e.parentElement.closest('select') || e) : clear(e)).map(e => ({ text: label(e), on: on(e) })).slice(0, 300),
      frames: all(document, 'iframe').filter(e => e.offsetWidth >= 120 && e.offsetHeight >= 40 && !/^https:\\/\\/www\\.(google\\.com|recaptcha\\.net)\\/recaptcha\\//.test(e.src)).map(e => (e.src || e.srcdoc || '').slice(0, 500)),
      lang: document.documentElement.lang || ''
    });
    """
    private static let pressScript = words + """
    const e = (globalThis.sabaiItems || [])[index];
    if (!e || !e.isConnected || location.href !== url || words(e) !== text) return false;
    e.scrollIntoView({ block: 'center', inline: 'nearest', behavior: 'instant' });
    const r = e.getBoundingClientRect(), hit = document.elementFromPoint(r.left + r.width / 2, r.top + r.height / 2);
    if (!hit || !e.contains(hit)) return false;   // something lies over it, or it cannot be seen
    e.click();
    return true;
    """
}

extension CancelRun: WKNavigationDelegate, WKUIDelegate {
    public func webView(_ webView: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard let url = action.request.url else { return .cancel }
        if let demoPages, action.navigationType != .other, demoPages[url.path] != nil { load(URLRequest(url: url)); return .cancel }
        return url.scheme == "https" || url.scheme == "about" || action.targetFrame?.isMainFrame == false ? .allow : .cancel
    }

    public func webView(_ webView: WKWebView, decidePolicyFor response: WKNavigationResponse) async -> WKNavigationResponsePolicy {
        if response.isForMainFrame { status = (response.response as? HTTPURLResponse)?.statusCode ?? 200 }
        return response.canShowMIMEType ? .allow : .cancel
    }

    /// The address on screen changes with the page itself, not when its last picture has loaded.
    public func webView(_ webView: WKWebView, didCommit navigation: WKNavigation!) {
        if searching, status < 400, let url = webView.url, CancelPlan.site(url.host ?? "") == plan.site { lookedAt.insert(CancelDetour.key(url.absoluteString)) }
        host = webView.url?.host?.lowercased() ?? ""; sure = false; wasted = 0
        if !host.isEmpty, !isOver, !searching, CancelPlan.site(host) != plan.site { state = .needsUser(CancelPlan.elsewhere(host, not: plan.site)) }
    }

    private var isOver: Bool {
        switch state { case .done, .stopped, .failed: return true; default: return false }
    }

    private func fail(_ why: String) {
        guard !isOver else { return }
        loop?.cancel()
        state = .failed(plan.cancelling ? why + " Sabai does not know if \(name) is cancelled. Check the page." : why)
    }

    public func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        guard (error as NSError).code != NSURLErrorCancelled, (error as NSError).domain == NSURLErrorDomain else { return }
        guard !searching || [NSURLErrorNotConnectedToInternet, NSURLErrorNetworkConnectionLost].contains((error as NSError).code) else { return }   // one of several pages: the next one is tried
        fail("The page did not open. Check your connection and try again.")
    }

    /// Links that open a new window stay in this one.
    public func webView(_ webView: WKWebView, createWebViewWith configuration: WKWebViewConfiguration, for action: WKNavigationAction, windowFeatures: WKWindowFeatures) -> WKWebView? {
        if action.request.url?.scheme == "https" { load(action.request) }
        return nil
    }

    /// A message box after a cancel button may say that it did not work, so Sabai stops there.
    public func webView(_ webView: WKWebView, runJavaScriptAlertPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async {
        let said = WatchText.clean(message, max: 300)
        if plan.cancelling { fail("The page says: “\(said)”.") }
        guard let window = webView.window else { return }
        onBox?()
        let alert = NSAlert()
        alert.messageText = "\(frame.request.url?.host ?? "The page") says"; alert.informativeText = said
        await alert.beginSheetModal(for: window)
    }

    /// "Are you sure you want to cancel your subscription?" right after a press with a Yes is what the user said Yes to. Any other question is theirs to answer.
    public func webView(_ webView: WKWebView, runJavaScriptConfirmPanelWithMessage message: String, initiatedByFrame frame: WKFrameInfo) async -> Bool {
        if state == .working, sure, frame.isMainFrame, CancelPlan.site(frame.securityOrigin.host) == plan.site, plan.answers(message) { return true }
        let alert = NSAlert()
        alert.messageText = "\(frame.request.url?.host ?? "The page") asks"
        alert.informativeText = WatchText.clean(message, max: 500)
        alert.addButton(withTitle: "OK"); alert.addButton(withTitle: "Cancel")
        alert.buttons[0].keyEquivalent = ""   // Return typed into the chat may not answer it
        guard let window = webView.window else { return false }
        onBox?()
        return await alert.beginSheetModal(for: window) == .alertFirstButtonReturn
    }
}
