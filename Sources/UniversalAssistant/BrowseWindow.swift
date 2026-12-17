import AppKit
import AssistantCore
import SwiftUI

/// Sabai doing a task on a website. What it would send is asked about in the chat; the same panel is above the page.
struct BrowsePanel: View {
    @ObservedObject var run: BrowseRun
    let inChat: Bool
    var changed: () -> Void = {}   // the chat keeps its question in view

    var body: some View {
        PanelLayout(inChat: inChat, thinking: run.state == .working) {
            VStack(alignment: .leading, spacing: 3) {
                Text(verbatim: message).font(.callout.weight(.medium)).fixedSize(horizontal: false, vertical: true)
                if case .asking(let reply) = run.state { ForEach(Array(reply.filled.enumerated()), id: \.offset) { Text(verbatim: $1).font(.callout).textSelection(.enabled).fixedSize(horizontal: false, vertical: true) } }
                Label { Text(verbatim: run.host) } icon: { Image(systemName: run.page.scheme == "https" ? "lock.fill" : "lock.open") }.font(.caption).foregroundStyle(.secondary).textSelection(.enabled)
                if let last = run.steps.last { Text(verbatim: "Last step: \(last)").font(.caption).foregroundStyle(.secondary).lineLimit(1) }
            }
        } buttons: {
            buttons
            if inChat { ShowWebsite(view: run.webView) }
        }
        .onChange(of: run.state) { _ in changed() }
    }

    @ViewBuilder private var buttons: some View {
        switch run.state {
        case .asking:
            Button("Yes") { once { run.answer(true) } }.buttonStyle(SabaiButtonStyle())
            Button("No, stop") { run.answer(false) }.buttonStyle(SabaiButtonStyle(prominent: false))
        case .paused:
            Button("Go on") { run.goOn() }.buttonStyle(SabaiButtonStyle())
            Button("Use my browser") { useMyBrowser() }.buttonStyle(SabaiButtonStyle(prominent: false))
        case .waiting:
            Button("Stop") { run.stop() }.buttonStyle(SabaiButtonStyle(prominent: false))
            Button("Use my browser") { useMyBrowser() }.buttonStyle(SabaiButtonStyle(prominent: false)).help("For sites that do not let you sign in here.")
        case .working, .question: Button("Stop") { run.stop() }.buttonStyle(SabaiButtonStyle(prominent: false))
        case .finished, .stopped: Button("Done") { run.webView.window?.close() }.buttonStyle(SabaiButtonStyle())
        }
    }

    private func useMyBrowser() {
        let page = run.page
        run.stop(); NSWorkspace.shared.open(page); run.webView.window?.close()
    }

    private var message: String {
        switch run.state {
        case .working: return "Working on it: \(run.task)"
        case .asking(let reply): return reply.say
        case .question(let question): return inChat ? "\(question) Type your answer below. It goes to Claude." : "\(question) Please answer in the chat."
        case .waiting(let why): return why + " I go on when that is done."
        case .finished where inChat: return "The page is still open if you want to check it."   // the chat already says how it ended
        case .paused(let why), .finished(let why): return why
        case .stopped: return "Stopped. Check the page to see what is already done."
        }
    }
}

struct BrowseView: View {
    let run: BrowseRun
    var body: some View {
        VStack(spacing: 0) {
            BrowsePanel(run: run, inChat: false).padding(12)
            Divider()
            WebPage(view: run.webView)
        }
        .frame(minWidth: 720, minHeight: 560)
    }
}

/// In the chat the buttons are under the words; above a page they are beside them.
struct PanelLayout<Words: View, Buttons: View>: View {
    let inChat: Bool, thinking: Bool
    @ViewBuilder let words: Words
    @ViewBuilder let buttons: Buttons

    var body: some View {
        HStack(alignment: .top, spacing: 10) {
            Mascot(pose: thinking ? .think : .face, size: 40)
            if inChat {
                VStack(alignment: .leading, spacing: 10) { words; HStack(spacing: 8) { buttons } }
            } else {
                words
                Spacer(minLength: 12)
                buttons
            }
        }
    }
}

/// For a button that approves something: the second click of a double click is not a new yes for whatever moved under the pointer.
@MainActor func once(_ action: () -> Void) {
    if let click = NSApp.currentEvent, click.type == .leftMouseUp || click.type == .leftMouseDown, click.clickCount > 1 { return }
    action()
}

struct ShowWebsite: View {
    let view: NSView
    var body: some View { Button("Show website") { view.window?.makeKeyAndOrderFront(nil) }.buttonStyle(SabaiButtonStyle(prominent: false)) }
}

struct WebsiteRows: View {
    let places: [WebTask]
    let mail: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(places, id: \.start) { place in
                HStack {
                    VStack(alignment: .leading, spacing: 2) {
                        Text(verbatim: place.host).fontWeight(.medium).textSelection(.enabled)
                        Text(verbatim: place.typed ? "You typed this address" : "From a mail by \(place.name)").font(.caption).foregroundStyle(.secondary)
                        if place.host.contains("xn--") { Text("This address uses letters that can look like others. Open it only if you know it.").font(.caption).foregroundStyle(.orange) }
                    }
                    Spacer()
                    Button("Open") { mail.openWebsite(place) }.buttonStyle(SabaiButtonStyle(small: true))
                }
            }
        }
        .card()
    }
}

extension AppDelegate {
    private var usesClaude: Bool { !demo && AppDefaults.store.bool(forKey: MailViewModel.webClaudeKey) }

    /// Claude when the user turned it on and gave a key; otherwise the Mac's built-in AI.
    private func browseBrain() -> BrowseBrain? {
        guard usesClaude else { return SystemBrowseBrain.make() }
        guard let key = Keychain.load(account: ClaudeBrowseBrain.account), !key.isEmpty else { return nil }
        return ClaudeBrowseBrain(key: key, mayAsk: { [weak model] in await model?.whyNoClaude() }, used: { [weak model] input, output in await model?.countClaude(input, output) })
    }

    func openBrowse(_ task: WebTask) {
        closeBrowse()
        guard !model.stopped else { return }
        guard let brain = browseBrain() else { mail.websiteFinished(task, said: usesClaude ? "Claude is turned on, but I have no API key. Add it in Settings > Privacy, then ask me again." : "This needs Apple Intelligence. Turn it on in System Settings, then ask me again."); return }
        guard let run = BrowseRun(task: task.task, start: task.start, brain: brain, demoPages: demo ? DemoShop.pages : nil, signIns: demo ? nil : WebSignIns.store) else { return }
        run.onDone = { [weak self, weak run] said in if self?.mail.browsing == task { self?.mail.websiteFinished(task, said: said, sentAt: run?.sentAt) } }   // not after the account changed
        run.onAnswer = { [weak self] reply, yes in if self?.mail.browsing == task { self?.mail.websiteAnswered(reply, yes) } }
        let window = NSWindow(contentViewController: NSHostingController(rootView: BrowseView(run: run)))
        window.title = "Sabai at \(task.host)"
        window.isReleasedWhenClosed = false
        window.setContentSize(NSSize(width: 900, height: 700))
        window.delegate = self
        browseWindow = window; browseRun = run
        putBehind(window)
        browseNudge = callBack(run.$state.removeDuplicates().map(\.nudge), to: window)
        run.onBox = { [weak self, weak window] in window.map { self?.call(.wait, $0) } }
        run.begin()
    }

    /// Without the delegate call, which would clear a newer task.
    func closeBrowse() {
        browseRun?.stop()
        browseWindow?.delegate = nil
        browseWindow?.close()
        browseRun = nil; browseWindow = nil; browseNudge = nil
    }
}
