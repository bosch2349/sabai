import AppKit
import AssistantCore
import Combine
import SwiftUI
import WebKit

/// The website where a subscription ends: the user signs in once, Sabai presses the cancel buttons after a Yes. The address is always shown.
struct CancelPanel: View {
    @ObservedObject var run: CancelRun
    let inChat: Bool
    var write: (() -> Void)?   // opens a draft that asks the company to cancel
    var changed: () -> Void = {}   // the chat keeps its question in view

    var body: some View {
        PanelLayout(inChat: inChat, thinking: working) {
            VStack(alignment: .leading, spacing: 2) {
                Text(verbatim: message).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if case .asking(let ask) = run.state { ForEach(ask.facts, id: \.self) { Text(verbatim: $0).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } }
                Label { Text(verbatim: run.host) } icon: { Image(systemName: "lock.fill") }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
            }
        } buttons: {
            if case .asking = run.state {
                Button("Yes") { once { run.answer(true) } }.buttonStyle(SabaiButtonStyle())
                Button("No, stop") { run.answer(false) }.buttonStyle(SabaiButtonStyle(prominent: false))
            } else {
                Button(finished ? "Done" : "Stop") { if finished { run.webView.window?.close() } else { run.stop() } }.buttonStyle(SabaiButtonStyle(prominent: finished))
            }
            if waiting, !offersLetter { Button("Use my browser") { run.stop(); NSWorkspace.shared.open(run.page) }.buttonStyle(SabaiButtonStyle(prominent: false)).help("For sites that do not let you sign in here. You cancel there yourself.") }
            if offersLetter, let write { Button("Write to them", action: write).buttonStyle(SabaiButtonStyle()) }
            if inChat { ShowWebsite(view: run.webView) }
        }
        .onChange(of: run.state) { _ in changed() }
    }

    private var offersLetter: Bool { if case .needsUser = run.state { return run.gaveUp && write != nil }; return false }
    private var working: Bool { run.state == .working || run.state == .starting }
    private var waiting: Bool {
        switch run.state { case .signIn, .needsUser, .failed: return true; default: return false }
    }
    private var finished: Bool {
        switch run.state { case .done, .stopped, .failed: return true; default: return false }
    }

    private var message: String {
        switch run.state {
        case .starting where run.searching, .working where run.searching: return "No cancel button here. Nice try. I'm checking other pages on \(run.site)."
        case .starting: return "\(run.name) at \(run.host). Sabai is looking for the cancel button. It asks you before it presses it."
        case .signIn: return "Sign in at \(run.host). Sabai then looks for the cancel button and asks you before it presses it. You stay signed in here for next time."
        case .working: return "Cancelling \(run.name)…"
        case .asking(let ask): return ask.say
        case .needsUser(let why), .failed(let why): return why
        case .done where inChat: return "The page is still open if you want to check it."   // the chat already says how it ended
        case .done(let said): return "\(run.name) says: “\(said)”"
        case .stopped where !run.saidYes: return "Stopped. Sabai did not press a cancel button."
        case .stopped: return "Stopped. Sabai does not know if \(run.name) is cancelled. Check the page."
        }
    }
}

struct CancelView: View {
    let run: CancelRun
    var body: some View {
        VStack(spacing: 0) {
            CancelPanel(run: run, inChat: false).padding(12)
            Divider()
            WebPage(view: run.webView)
        }
        .frame(minWidth: 720, minHeight: 560)
    }
}

struct WebPage: NSViewRepresentable {
    let view: WKWebView
    func makeNSView(context: Context) -> WKWebView { view }
    func updateNSView(_ view: WKWebView, context: Context) {}
}

extension AppDelegate: NSWindowDelegate {
    static let websiteNote = "website"

    /// The website works behind Sabai's own window, a little to the side, so the chat stays in front.
    func putBehind(_ window: NSWindow) {
        window.center()
        window.setFrameOrigin(NSPoint(x: window.frame.minX + 60, y: window.frame.minY - 30))
        if let main = mainWindow, main.isVisible { window.order(.below, relativeTo: main.windowNumber) } else { window.orderFront(nil) }
    }

    func callBack(_ needs: some Publisher<Nudge?, Never>, to window: NSWindow) -> AnyCancellable {
        needs.receive(on: DispatchQueue.main).sink { [weak self, weak window] why in
            guard let why, let window else { return }
            self?.call(why, window)
        }
    }

    /// In Sabai: the website comes forward when only the user can go on there; questions are already in the chat.
    /// In another app: the Dock icon bounces once, and a Mac notification comes too if alerts are on. The user started this, so it also comes in quiet hours.
    func call(_ why: Nudge, _ window: NSWindow) {
        if why == .wait { window.orderFront(nil) }   // not made key: the user may be typing
        guard let call = nudger.call(why, away: !NSApp.isActive) else { return }
        NSApp.requestUserAttention(.informationalRequest)
        guard mail.alertsOn, !demo else { return }
        Task { await notifier.post(call.rawValue, taskID: Self.websiteNote) }
    }

    /// From the Dock or a notification: the website if the user has to do something there, else the chat with the question.
    func showWhereNeeded() {
        let runs = [(browseRun?.state.nudge, browseWindow), (cancelRun?.state.nudge, cancelWindow)]
        showMainWindow()
        if let boxed = runs.compactMap(\.1).first(where: { $0.attachedSheet != nil }) { return boxed.makeKeyAndOrderFront(nil) }   // the page itself asks something
        if runs.contains(where: { $0.0 == .yes || $0.0 == .stuck }) { return mail.openMail() }
        runs.first { $0.0 == .wait }?.1?.makeKeyAndOrderFront(nil)
    }

    func openCancel(_ request: CancelRequest) {
        closeCancel()
        guard !model.stopped, let run = CancelRun(name: request.name, start: request.start, others: request.others, demoPages: demo ? DemoCancel.pages(request.name) : nil, signIns: demo ? nil : WebSignIns.store) else { return }
        run.onDone = { [weak self, weak run] said in if self?.mail.cancelling == request { self?.mail.cancelFinished(request, said: said, since: run?.began) } }   // not after the account changed
        run.onAnswer = { [weak self] ask, yes in if self?.mail.cancelling == request { self?.mail.cancelAnswered(ask, yes) } }
        let window = NSWindow(contentViewController: NSHostingController(rootView: CancelView(run: run)))
        window.title = "Cancel \(request.name)"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 900, height: 700))
        window.delegate = self
        cancelWindow = window; cancelRun = run
        putBehind(window)
        cancelNudge = callBack(run.$state.removeDuplicates().map(\.nudge), to: window)
        run.onBox = { [weak self, weak window] in window.map { self?.call(.wait, $0) } }
        run.begin()
    }

    /// Without the delegate call, which would clear a newer request.
    func closeCancel() {
        cancelRun?.stop()
        cancelWindow?.delegate = nil
        cancelWindow?.close()
        cancelRun = nil; cancelWindow = nil; cancelNudge = nil
    }

    /// Closing the window ends the run; the sign-in stays for next time.
    func windowWillClose(_ note: Notification) {
        guard let closed = note.object as? NSWindow else { return }
        if closed === browseWindow { browseRun?.stop(); browseRun = nil; browseWindow = nil; browseNudge = nil; mail.browsing = nil }
        guard closed === cancelWindow else { return }
        cancelRun?.stop()
        cancelRun = nil; cancelWindow = nil; cancelNudge = nil; mail.cancelling = nil
    }
}
