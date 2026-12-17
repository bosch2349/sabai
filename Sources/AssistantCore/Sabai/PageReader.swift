import AppKit
import WebKit

/// Opens one page in an empty window and reads it. Nothing is kept: no sign-ins, no cookies after the page.
@MainActor
public final class PageReader: NSObject, WKNavigationDelegate, WKUIDelegate {
    private let shows: Bool, tick: UInt64
    private var window: NSWindow?, failed = false
    private static let most = 80   // looks, about 20 seconds
    public init(shows: Bool = true, tick: UInt64 = 250_000_000) { self.shows = shows; self.tick = tick }

    public func read(_ url: URL) async throws -> BrowsePage {
        let view = fresh(url)
        failed = false
        view.load(URLRequest(url: url, timeoutInterval: 20))
        defer { view.stopLoading() }
        var last: BrowsePage?
        for _ in 0..<Self.most {
            try await Task.sleep(nanoseconds: tick)
            if failed { throw BrainError(text: "The page did not open.") }
            guard !view.isLoading, let now = await look(view) else { continue }
            if now.still == last?.still { return now }
            last = now
        }
        guard let page = await look(view) else { throw BrainError(text: "The page took too long.") }
        return page   // it never stands still, or is still loading: what is there now
    }

    private func fresh(_ url: URL) -> WKWebView {
        let config = WKWebViewConfiguration()
        config.websiteDataStore = .nonPersistent()
        let view = WKWebView(frame: NSRect(x: 0, y: 0, width: 900, height: 620), configuration: config)
        view.navigationDelegate = self; view.uiDelegate = self
        guard shows else { return view }
        let window = window ?? NSWindow(contentRect: view.frame, styleMask: [.titled, .closable, .resizable], backing: .buffered, defer: false)
        if self.window == nil { window.isReleasedWhenClosed = false; window.center(); self.window = window }
        window.title = "Sabai is reading \(url.host ?? "")"; window.contentView = view
        window.orderFrontRegardless()
        return view
    }

    private func look(_ view: WKWebView) async -> BrowsePage? {
        guard let json = try? await view.callAsyncJavaScript(BrowseScript.look, contentWorld: .world(name: "sabai")) as? String,
              let page = try? JSONDecoder().decode(BrowsePage.self, from: Data(json.utf8)), page.host == view.url?.host?.lowercased() else { return nil }
        return page
    }

    public func webView(_ view: WKWebView, decidePolicyFor action: WKNavigationAction) async -> WKNavigationActionPolicy {
        guard action.targetFrame?.isMainFrame != false, let url = action.request.url, url.scheme != "about" else { return .allow }
        if PageServer.mayOpen(url) { return .allow }
        failed = true   // sent on to somewhere Sabai does not open
        return .cancel
    }

    public func webView(_ view: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        if (error as NSError).code != NSURLErrorCancelled { failed = true }
    }

    public func webView(_ view: WKWebView, decideMediaCapturePermissionsFor origin: WKSecurityOrigin, initiatedBy frame: WKFrameInfo, type: WKMediaCaptureType) async -> WKPermissionDecision { .deny }
}
