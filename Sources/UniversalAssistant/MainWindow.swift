import AssistantCore
import SwiftUI

/// Demo mode keeps nothing in the user's real preferences.
enum AppDefaults {
    static let store: UserDefaults = {
        guard CommandLine.arguments.contains("--demo"), let demo = UserDefaults(suiteName: "app.sabai.demo") else { return .standard }
        demo.removePersistentDomain(forName: "app.sabai.demo")
        return demo
    }()
}

struct MainView: View {
    @ObservedObject var mail: MailViewModel
    @ObservedObject var code: CodeViewModel
    let dictation: Dictation
    var openSettings: () -> Void
    @AppStorage("sidebarHidden", store: AppDefaults.store) private var sidebarHidden = false

    var body: some View {
        HStack(spacing: 0) {
            if !sidebarHidden {
                Sidebar(mail: mail, code: code, openSettings: openSettings)
                Divider()
            }
            switch mail.selection {
            case .mail: MailScreen(mail: mail, dictation: dictation)
            case .task(let id): TaskScreen(mail: mail, id: id).id(id)
            case .code where code.visible: CodeScreen(mail: mail, code: code)
            case .room(let id) where code.visible: RoomScreen(code: code, id: id).id(id)
            default: MailScreen(mail: mail, dictation: dictation)   // Code was turned off while it was open
            }
        }
        .tint(.sabai)
        .frame(minWidth: 720, minHeight: 480)
    }
}

struct MailScreen: View {
    @ObservedObject var mail: MailViewModel
    @ObservedObject var dictation: Dictation
    @State private var draft = ""
    @State private var moved = 0   // the website card changed: keep its question in view

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        stateCard
                        if mail.showAlertsPrompt { AlertsPrompt(mail: mail) }
                        conversation
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading)
                    .frame(maxWidth: .infinity)
                }
                .onChange(of: mail.entries.count) { _ in withAnimation { proxy.scrollTo("end") } }
                .onChange(of: moved) { _ in Task { try? await Task.sleep(nanoseconds: 150_000_000); withAnimation { proxy.scrollTo("end") } } }
                .onChange(of: mail.replying) { _ in withAnimation { proxy.scrollTo("end") } }
                .onChange(of: mail.action?.stage) { _ in Task { try? await Task.sleep(nanoseconds: 150_000_000); withAnimation { proxy.scrollTo("end") } } }
            }
            if case .failed(let why) = dictation.state { ErrorText(text: why).padding(.horizontal, 24).frame(maxWidth: 808, alignment: .leading) }
            inputBar
        }
        .onDisappear { dictation.cancel() }
        .onChange(of: canChat) { if !$0 { dictation.cancel() } }
        .onChange(of: dictation.state) { state in   // the user went to another app while the Mac asked for permission
            guard state == .listening, !NSApp.isActive else { return }
            Task { try? await Task.sleep(nanoseconds: 500_000_000); if !NSApp.isActive { dictation.cancel() } }
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didResignActiveNotification)) { _ in if dictation.state == .listening { dictation.finish() } }
    }

    /// Changes with every answer. Side by side when they fit, otherwise one per line.
    @ViewBuilder private var followUps: some View {
        if !mail.followUps.isEmpty {
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { followUpButtons }
                VStack(alignment: .leading, spacing: 8) { followUpButtons }
            }
        }
    }

    private var followUpButtons: some View {
        ForEach(mail.followUps, id: \.self) { item in
            Button { mail.ask(item) } label: { Text(verbatim: item.question).lineLimit(1) }
                .buttonStyle(SabaiButtonStyle(prominent: false))
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 10) {
            if mail.backend.isDemo {
                Text("Demo data").font(.caption.weight(.medium)).foregroundStyle(Color.sabaiAmber)
                    .padding(.horizontal, 8).padding(.vertical, 3)
                    .background(Color.sabaiAmber.opacity(0.15), in: Capsule())
            }
            HStack(spacing: 14) {
                Mascot(pose: pose, size: 88)
                Text(greeting).font(.title3)
            }
        }
    }

    private var pose: Mascot.Pose {
        switch mail.phase {
        case .signedOut, .connecting: return .hello
        case .ready where mail.scanning: return .think
        case .ready: return mail.overview?.items.isEmpty == false ? .found : .sleep
        }
    }

    private var greeting: String {
        mail.phase == .ready && mail.currentOverview == nil
            ? "Hi, I'm Sabai. What can I help you with?"
            : mail.phase == .ready
            ? "Hi. Here is what I found in your mail from the last 12 months."
            : talksFirst ? Welcome.hello : "Hi, I'm Sabai. Connect Gmail and I'll find your subscriptions, price changes and trials about to end."
    }

    /// Google is reviewing the connect screen as it was sent in, so only the demo starts with a talk until Google has answered.
    private var talksFirst: Bool { mail.backend.isDemo }

    private var firstTalk: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(Welcome.talk) { EntryView(entry: $0, mail: mail) }
        }
    }

    @ViewBuilder private var stateCard: some View {
        switch mail.phase {
        case .signedOut where talksFirst && !mail.heardHelp && mail.error == nil && mail.mismatch == nil:
            Button(Welcome.question) { mail.heardHelp = true }.buttonStyle(SabaiButtonStyle())
        case .signedOut where talksFirst, .connecting where talksFirst:
            firstTalk
            ConnectCard(mail: mail)
        case .signedOut, .connecting: ConnectCard(mail: mail)
        case .ready where mail.scanning: ScanLine(mail: mail)
        case .ready:
            if let overview = mail.currentOverview {
                VStack(alignment: .leading, spacing: 10) {
                    if let error = mail.error { ErrorText(text: error) }   // "Check again" failed: the old numbers stay
                    MoneyCard(overview: overview, mail: mail, checkAgain: checkAgainAction)
                }
            } else { stoppedCard }
        }
    }

    private var checkAgainAction: (() -> Void)? { mail.replying ? nil : { mail.checkAgain() } }

    private var stoppedCard: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let error = mail.error { ErrorText(text: error) } else { Text("The scan was stopped.") }
            Button("Check again", action: mail.checkAgain).buttonStyle(SabaiButtonStyle())
        }.card()
    }

    private var conversation: some View {
        VStack(alignment: .leading, spacing: 14) {
            ForEach(mail.entries) { EntryView(entry: $0, mail: mail, numbered: true) }
            if let offer = mail.offer { OfferCard(mail: mail, offer: offer) }
            if mail.asksLastOpened, !mail.showAlertsPrompt || mail.userSpoke { LastOpenedCard(mail: mail).onAppear { if mail.userSpoke { moved += 1 } } }   // one question at a time
            ForEach(mail.checkBacks) { CheckBackCard(mail: mail, back: $0) }
            if let run = mail.cancelRun { CancelPanel(run: run, inChat: true, write: mail.cancelling.flatMap { request in request.canWrite ? { mail.askToCancel(request) } : nil }) { moved += 1 }.card().onAppear { moved += 1 } }
            if let run = mail.browseRun { BrowsePanel(run: run, inChat: true) { moved += 1 }.card().onAppear { moved += 1 } }
            if mail.offer == nil, let notice = mail.tasksNotice { ErrorText(text: notice) }
            ActionCardHost(mail: mail)
            if mail.replying {
                HStack(spacing: 10) { Mascot(pose: .think, size: 48); Text("Looking through your mail…").foregroundStyle(.secondary) }
            }
            if let error = mail.chatError { ErrorText(text: error) }
            followUps
            if mail.phase == .ready, let notice = mail.chatNotice { Text(verbatim: notice).foregroundStyle(.secondary) }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4)
                .onSubmit(send)
                .disabled(!canChat || dictation.isOn)
                .accessibilityLabel("Message")
            MicButton(dictation: dictation, draft: $draft).disabled(!canChat)
            if mail.replying {
                Button("Stop", action: mail.stopReply).buttonStyle(SabaiButtonStyle(prominent: false))
            } else {
                Button("Send", action: send).buttonStyle(SabaiButtonStyle())
                    .disabled(!canChat || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.4)))
        .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        .frame(maxWidth: 808)
    }

    private var canChat: Bool { mail.phase == .ready && mail.chatNotice == nil }

    private var placeholder: String {
        dictation.isOn ? "Listening…" : mail.phase != .ready ? "Connect Gmail to ask about your mail" : mail.chatNotice != nil ? "Chat is not available yet" : "Ask anything about your mail"
    }

    private func send() {
        guard canChat, !mail.replying else { return }   // what was typed stays in the box until it can be sent
        dictation.cancel()
        mail.send(draft)
        draft = ""
    }
}

/// Press to speak, press again to stop. The words land in the box; only Send sends them.
struct MicButton: View {
    @ObservedObject var dictation: Dictation
    @Binding var draft: String
    static let pressForDemo = Notification.Name("SabaiPressMic")   // the screenshots; only the demo listens to it

    var body: some View {
        Button { press() } label: {
            Image(systemName: "mic")
                .font(.system(size: 16, weight: .regular))
                .foregroundStyle(dictation.isOn ? Color.white : Color.secondary)
                .frame(width: 30, height: 30)
                .background(dictation.isOn ? Color.sabai : Color.clear, in: Circle())
                .contentShape(Circle())
        }
        .buttonStyle(.plain)
        .help(dictation.isOn ? "Stop listening" : "Speak. Your voice stays on this Mac.")
        .accessibilityLabel(dictation.isOn ? "Stop listening" : "Speak")
        .onReceive(NotificationCenter.default.publisher(for: Self.pressForDemo)) { _ in if CommandLine.arguments.contains("--demo") { press() } }
    }

    private func press() { dictation.press(draft) { draft = $0 } }
}

struct ErrorText: View {
    let text: String
    var body: some View {
        Label { Text(verbatim: text) } icon: { Image(systemName: "exclamationmark.triangle.fill") }
            .foregroundStyle(Color.red).font(.callout)
    }
}

struct ConnectCard: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Connect Gmail").font(.headline)
            Text(verbatim: GoogleConstants.notices["readonly"] ?? "").font(.callout)
            Text(verbatim: GoogleConstants.privacyNotice).font(.callout).foregroundStyle(.secondary)
            if mail.phase == .connecting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Google in your browser…")
                    Button("Cancel", action: mail.cancel).buttonStyle(SabaiButtonStyle(prominent: false))
                }
            } else if let mismatch = mail.mismatch {
                AccountChoice(mismatch: mismatch, mail: mail)
            } else {
                Button("Connect", action: mail.connect).buttonStyle(SabaiButtonStyle())
                    .accessibilityLabel("Connect Gmail")
            }
            if let error = mail.error { ErrorText(text: error) }
        }
        .card()
    }
}

struct AccountChoice: View {
    let mismatch: AccountMismatch
    @ObservedObject var mail: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: "You signed in as \(mismatch.signedIn), but Sabai is set to \(mismatch.pinned).").font(.callout.weight(.medium))
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { buttons }
                VStack(alignment: .leading, spacing: 8) { buttons }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        Button(action: mail.switchAccount) { Text(verbatim: "Switch to \(mismatch.signedIn)").lineLimit(1).truncationMode(.middle) }
            .buttonStyle(SabaiButtonStyle())
        Button(action: mail.keepAccount) { Text(verbatim: "Keep \(mismatch.pinned)").lineLimit(1).truncationMode(.middle) }
            .buttonStyle(SabaiButtonStyle(prominent: false))
    }
}

/// One quiet line: the scan runs behind the chat and never holds the user up.
struct ScanLine: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text("Sniffing out your subscriptions meanwhile. \(mail.progress)").foregroundStyle(.secondary)
            Button("Stop", action: mail.cancel).buttonStyle(.link)
        }
        .font(.callout)
    }
}

/// Small and dismissible; only the button triggers the macOS permission prompt.
struct AlertsPrompt: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Want a Mac alert when a trial is about to end, a price changes or a new payment arrives?").font(.callout)
            HStack(spacing: 8) {
                Button("Turn on alerts") { Task { await mail.setAlerts(true) } }.buttonStyle(SabaiButtonStyle())
                Button("Not now", action: mail.dismissAlertsPrompt).buttonStyle(SabaiButtonStyle(prominent: false))
            }
            if let notice = mail.alertsNotice { Text(verbatim: notice).font(.caption).foregroundStyle(.secondary) }
        }
        .card()
    }
}

struct OutsideRow: View {
    let place: Outside

    var body: some View {
        HStack {
            Text(verbatim: place.words).fontWeight(.medium).textSelection(.enabled)
            Spacer()
            Link(place.isMap ? "Open the map" : "Search the web", destination: place.url).buttonStyle(SabaiButtonStyle(small: true))
        }
        .card()
    }
}

struct EntryView: View {
    let entry: ChatEntry
    @ObservedObject var mail: MailViewModel
    var numbered = false   // the Mail chat: a list is picked from by number

    var body: some View {
        VStack(alignment: entry.role == .user ? .trailing : .leading, spacing: 10) {
            HStack(alignment: .top, spacing: 10) {
                if entry.role == .assistant { Mascot(pose: .face, size: 44) }
                Text(verbatim: entry.text)
                    .textSelection(.enabled)
                    .padding(.top, entry.role == .assistant ? 13 : 0)   // the first line sits level with the elephant
                    .padding(entry.role == .user ? 10 : 0)
                    .background(entry.role == .user ? Color.sabai.opacity(0.15) : Color.clear, in: RoundedRectangle(cornerRadius: 12))
            }
            ForEach(Array(entry.attachments.enumerated()), id: \.offset) { _, a in
                switch a {
                case .money(let overview): MoneyCard(overview: overview, mail: mail, compact: true)
                case .mails(let hits): MailHitRows(hits: hits, mail: mail)
                case .items(let mails) where numbered && mails.count > 1: NumberedRows(items: mails, mail: mail, cancels: entry.cancels && entry.id == mail.entries.last?.id).card()
                case .items(let mails): MailRows(items: mails, mail: mail, snippets: true).card()
                case .memories(let shown): MemoryRows(shown: shown, mail: mail)
                case .websites(let places): WebsiteRows(places: places, mail: mail)
                case .outside(let place): OutsideRow(place: place)
                case .move(let day): MoveRows(day: day, mail: mail).card()
                }
            }
            ForEach(entry.muteDomains, id: \.self) { stopAlerts($0) }
        }
        .frame(maxWidth: .infinity, alignment: entry.role == .user ? .trailing : .leading)
    }

    @ViewBuilder private func stopAlerts(_ domain: String) -> some View {
        if mail.mutedDomains.contains(domain) {
            Text(verbatim: "Alerts from \(domain) are off.").font(.caption).foregroundStyle(.secondary)
        } else {
            Button { mail.mute(domain) } label: { Text(verbatim: "Stop alerts from \(domain)").font(.caption).underline() }
                .buttonStyle(.plain).foregroundStyle(.secondary)
        }
    }
}
