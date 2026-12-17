import AssistantCore
import SwiftUI

/// "Code", and under it the newest conversations. Only built when Code is turned on.
struct CodeSidebar: View {
    @ObservedObject var mail: MailViewModel
    @ObservedObject var code: CodeViewModel

    var body: some View {
        Button { mail.selection = .code; Task { await code.refresh() } } label: {
            Text("Code").fontWeight(.semibold).foregroundStyle(mail.selection == .code ? Color.sabai : Color.primary).rowStyle(selected: mail.selection == .code)
        }.buttonStyle(.plain).focusEffectDisabled().padding(.top, 10)
        .accessibilityAddTraits(mail.selection == .code ? .isSelected : [])
        ForEach(code.shownRooms) { room in row(room) }
        if code.rooms.count > 10 {
            Button(code.showAll ? "Show fewer" : "Show more") { code.showAll.toggle() }
                .buttonStyle(.plain).font(.caption).foregroundStyle(.secondary).padding(.leading, 22).padding(.vertical, 4)
        }
    }

    private func row(_ room: CodeRoom) -> some View {
        let selected = mail.selection == .room(room.id)
        return Button { mail.selection = .room(room.id); Task { await code.refresh() } } label: {
            VStack(alignment: .leading, spacing: 1) {
                Text(verbatim: room.title).lineLimit(1).foregroundStyle(selected ? Color.sabai : Color.primary)
                StateLine(state: code.state(of: room), folder: room.folderName).font(.caption).lineLimit(1)
            }
            .rowStyle(selected: selected)
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1) }
        .accessibilityAddTraits(selected ? .isSelected : [])
    }
}

/// "Working", "Open elsewhere", or the folder and how long ago it was used.
struct StateLine: View {
    let state: RoomState
    let folder: String

    var body: some View {
        switch state {
        case .working: Text("Working").foregroundStyle(Color.sabai)
        case .openElsewhere: Text("Open elsewhere").foregroundStyle(Color.sabaiAmber)
        case .idle(let date): Text(verbatim: [folder, Date.RelativeFormatStyle(presentation: .named, locale: Locale(identifier: "en_US")).format(date)].filter { !$0.isEmpty }.joined(separator: " · ")).foregroundStyle(.secondary)
        }
    }
}

struct CodeInputBar: View {
    let placeholder: String
    let running: Bool
    let enabled: Bool
    let send: (String) -> Void
    let stop: () -> Void
    @State private var draft = ""

    var body: some View {
        HStack(spacing: 10) {
            TextField(placeholder, text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4).onSubmit(submit)
                .disabled(!enabled).accessibilityLabel("Message")
            if running {
                Button("Stop", action: stop).buttonStyle(SabaiButtonStyle(prominent: false))
            } else {
                Button("Send", action: submit).buttonStyle(SabaiButtonStyle())
                    .disabled(!enabled || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.4)))
        .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        .frame(maxWidth: 808)
    }

    private func submit() {
        guard enabled, !draft.trimmingCharacters(in: .whitespaces).isEmpty else { return }
        send(draft)
        draft = ""
    }
}

struct CodeScreen: View {
    @ObservedObject var mail: MailViewModel
    @ObservedObject var code: CodeViewModel

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        ForEach(code.entries) { EntryRow(entry: $0, code: code, open: { mail.selection = .room($0) }) }
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }
                .onChange(of: code.entries.count) { _ in withAnimation { proxy.scrollTo("end") } }
            }
            CodeInputBar(placeholder: "Tell me what to do, for example: finish the login fix", running: false, enabled: !code.emergency, send: code.ask, stop: {})
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text("Code").font(.title2.weight(.semibold))
            Text("Say what you want done. I find the Claude Code conversation it belongs to and send it there. It works under your own Claude sign-in and counts toward your usage.")
                .font(.callout).foregroundStyle(.secondary)
        }
    }
}

private struct EntryRow: View {
    let entry: CodeEntry
    @ObservedObject var code: CodeViewModel
    let open: (String) -> Void

    var body: some View {
        switch entry.kind {
        case .you(let text): Text(verbatim: text).textSelection(.enabled).padding(10)
            .background(Color.sabai.opacity(0.15), in: RoundedRectangle(cornerRadius: 12)).frame(maxWidth: .infinity, alignment: .trailing)
        case .sabai(let text): Text(verbatim: text).textSelection(.enabled)
        case .choose(let request, let rooms): choices(request, rooms)
        case .recent(let rooms): VStack(alignment: .leading, spacing: 6) { ForEach(rooms) { room in roomButton(room) { open(room.id) } } }
        case .sent(let run): RunCard(run: run, code: code, showRoom: true)
        }
    }

    private func choices(_ request: String, _ rooms: [CodeRoom]) -> some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(verbatim: rooms.count == 1 ? "I found one conversation that could match, but I am not sure. Is this the one?" : "I found \(rooms.count) conversations that could match. Which one?")
            ViewThatFits(in: .horizontal) {
                HStack(spacing: 8) { ForEach(rooms) { room in roomButton(room) { code.choose(room, for: entry.id, request: request) } } }
                VStack(alignment: .leading, spacing: 8) { ForEach(rooms) { room in roomButton(room) { code.choose(room, for: entry.id, request: request) } } }
            }
        }
    }

    private func roomButton(_ room: CodeRoom, action: @escaping () -> Void) -> some View {
        Button(action: action) { Text(verbatim: "\(room.title) · \(room.folderName)").lineLimit(1).truncationMode(.middle) }
            .buttonStyle(SabaiButtonStyle(prominent: false))
    }
}

/// One message to one conversation: where it went, what it is doing, and what came back.
struct RunCard: View {
    @ObservedObject var run: RunState
    @ObservedObject var code: CodeViewModel
    var showRoom = false

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if showRoom { Text(verbatim: "\(run.sent ? "Sent to" : "To") \(run.room.title) · \(run.room.folderName)").font(.callout.weight(.medium)) }
            if !showRoom { Text(verbatim: CodeText.cap(run.text, 2000)).textSelection(.enabled).padding(10).background(Color.sabai.opacity(0.15), in: RoundedRectangle(cornerRadius: 12)) }
            if run.isActive { activity }
            if let reply = run.reply {
                Text("Claude Code replied").font(.caption.weight(.medium)).foregroundStyle(.secondary)
                Text(verbatim: reply).textSelection(.enabled)
            }
            if !run.blocked.isEmpty { blocked }
            if let notice = run.notice { Text(verbatim: notice).font(.callout).foregroundStyle(run.phase == .failed || run.phase == .elsewhere ? Color.sabaiAmber : .secondary) }
            if run.copyOffered {
                Button("Start a copy") { code.startCopy(of: run) }.buttonStyle(SabaiButtonStyle())
                Text("The copy works in the same folder as the open conversation.").font(.caption).foregroundStyle(.secondary)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var activity: some View {
        HStack(spacing: 10) {
            ProgressView().controlSize(.small)
            Text(verbatim: run.working ?? (run.phase == .checking ? "Checking the conversation…" : "Working…")).foregroundStyle(.secondary)
            Button("Stop") { code.stop(run.room.id) }.buttonStyle(SabaiButtonStyle(prominent: false, small: true))
        }
    }

    private var blocked: some View {
        VStack(alignment: .leading, spacing: 4) {
            ForEach(run.blocked, id: \.self) { Text(verbatim: "Claude Code wanted to: \($0)").foregroundStyle(Color.sabaiAmber) }
            Text("I did not allow it. Approving is not part of Sabai yet.").font(.caption).foregroundStyle(.secondary)
        }
    }
}

struct RoomScreen: View {
    @ObservedObject var code: CodeViewModel
    let id: String

    var body: some View {
        if let room = code.room(id) {
            RoomBody(code: code, room: room, run: code.runs[id])
        } else {
            Text("This conversation is gone.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct RoomBody: View {
    @ObservedObject var code: CodeViewModel
    let room: CodeRoom
    let run: RunState?

    var body: some View {
        VStack(spacing: 0) {
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    header
                    if let run { RunCard(run: run, code: code) } else { fromFile }
                }
                .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
            }
            CodeInputBar(placeholder: "Send a message to this conversation", running: run?.isActive == true,
                         enabled: !code.emergency, send: { code.send($0, to: room) }, stop: { code.stop(room.id) })
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 6) {
            (Text("Code › ").foregroundStyle(.secondary) + Text(verbatim: room.title).fontWeight(.semibold)).font(.title2).lineLimit(2)
            HStack(spacing: 8) {
                StateLine(state: code.state(of: room), folder: "")
                if !room.folderName.isEmpty { Text(verbatim: room.folderName).foregroundStyle(.secondary) }
            }.font(.callout)
        }
    }

    @ViewBuilder private var fromFile: some View {
        if let request = room.lastRequest { labeled("Last request", request) }
        if let reply = room.lastReply { labeled("Last reply", reply) }
    }

    private func labeled(_ label: String, _ text: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(label).font(.caption.weight(.medium)).foregroundStyle(.secondary)
            Text(verbatim: text).textSelection(.enabled)
        }
    }
}

struct CodeTab: View {
    @ObservedObject var code: CodeViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Show my Claude Code conversations", isOn: Binding(get: { code.enabled }, set: code.setEnabled))
                Text("Messages you send here go to Claude Code on this Mac, under your own Claude sign-in, and count toward your usage. Nothing is sent to any other AI, and Sabai never reads your sign-in. Anything Claude Code runs from here can also use the macOS permissions you gave Sabai.")
                    .font(.caption).foregroundStyle(.secondary)
            }
        }
        .formStyle(.grouped)
    }
}
