import AssistantCore
import SwiftUI

/// Day and hour in one compact menu. All text here is made by code.
struct WhenMenu: View {
    @Binding var schedule: TaskSchedule

    var body: some View {
        Menu {
            Button(TaskSchedule.daily.text) { schedule = .daily }
            Button(TaskSchedule.mondays.text) { schedule = .mondays }
            Divider()
            Picker("Day", selection: $schedule.weekday) {
                Text("Every day").tag(Int?.none)
                ForEach(1...7, id: \.self) { Text(TaskSchedule.dayText($0)).tag(Int?.some($0)) }
            }
            Picker("Time", selection: $schedule.hour) {
                ForEach(6...22, id: \.self) { Text(TaskSchedule.hourText($0)).tag($0) }
            }
        } label: { Text(verbatim: schedule.text) }
        .fixedSize()
        .accessibilityLabel("When")
    }
}

/// After the second question about the same subject.
struct OfferCard: View {
    @ObservedObject var mail: MailViewModel
    let offer: TaskOffer
    @State private var schedule = TaskSchedule.daily

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: offer.text).font(.headline)
            Text("It goes under Mail and I'll keep checking.").font(.callout).foregroundStyle(.secondary)
            HStack(spacing: 8) { Text("When").foregroundStyle(.secondary); WhenMenu(schedule: $schedule) }
            HStack(spacing: 8) {
                Button("Keep it") { mail.keepOffered(when: schedule) }.buttonStyle(SabaiButtonStyle())
                Button("No thanks", action: mail.declineOffer).buttonStyle(SabaiButtonStyle(prominent: false))
            }
            if let notice = mail.tasksNotice { ErrorText(text: notice) }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.sabai, lineWidth: 2))
    }
}

/// Asked once, after the mail was read.
struct LastOpenedCard: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Want me to keep an eye out for subscriptions you hardly use?").font(.headline)
            Text("I check when you last opened them on this Mac: the last visit to their websites in Chrome, Edge, Brave or Arc, and the last day you opened their apps. I keep none of it, and it does not leave your Mac. If something looks unused, I ask you about it. You can turn this off in Settings > Privacy.")
                .font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Button("Yes, check") { once { mail.allowLastOpened(true) } }.buttonStyle(SabaiButtonStyle()).disabled(mail.replying || mail.phase != .ready)
                Button("No") { mail.allowLastOpened(false) }.buttonStyle(SabaiButtonStyle(prominent: false))
            }
        }
        .card()
    }
}

/// After something was sent or cancelled on a website.
struct CheckBackCard: View {
    @ObservedObject var mail: MailViewModel
    let back: CheckBack
    @State private var days: Int

    init(mail: MailViewModel, back: CheckBack) {
        self.mail = mail
        self.back = back
        _days = State(initialValue: back.days)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(verbatim: back.question).font(.headline)
            Text(verbatim: "“\(back.title)”").font(.callout)
            Text(verbatim: back.detail).font(.callout).foregroundStyle(.secondary).fixedSize(horizontal: false, vertical: true)
            HStack(spacing: 8) {
                Text("When").foregroundStyle(.secondary)
                Picker("When", selection: $days) { ForEach(CheckBack.choices, id: \.self) { Text(verbatim: CheckBack.text($0)).tag($0) } }.labelsHidden().fixedSize()
            }
            HStack(spacing: 8) {
                Button("Check back") { once { mail.keep(back, in: days) } }.buttonStyle(SabaiButtonStyle())
                Button("No thanks") { mail.decline(back) }.buttonStyle(SabaiButtonStyle(prominent: false))
            }
        }
        .padding(16)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(Color(nsColor: .controlBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.sabai, lineWidth: 2))
    }
}

struct TaskScreen: View {
    @ObservedObject var mail: MailViewModel
    let id: String

    var body: some View {
        if let task = mail.tasks.first(where: { $0.id == id }), let thread = mail.thread(for: id) {
            TaskBody(mail: mail, task: task, thread: thread)
        } else {
            Text("This task is gone.").foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

private struct TaskBody: View {
    @ObservedObject var mail: MailViewModel
    let task: MailTask
    @ObservedObject var thread: TaskThread
    @State private var draft = ""

    var body: some View {
        VStack(spacing: 0) {
            ScrollViewReader { proxy in
                ScrollView {
                    VStack(alignment: .leading, spacing: 16) {
                        header
                        if thread.broughtOver > 0 { Text(verbatim: "Brought over \(thread.broughtOver) messages from Mail.").font(.callout).foregroundStyle(.secondary) }
                        ForEach(thread.entries) { EntryView(entry: $0, mail: mail) }
                        if thread.replying { HStack(spacing: 10) { Mascot(pose: .think, size: 48); Text("Looking through your mail…").foregroundStyle(.secondary) } }
                        if let error = thread.chatError { ErrorText(text: error) }
                        ActionCardHost(mail: mail)
                        Color.clear.frame(height: 1).id("end")
                    }
                    .padding(24).frame(maxWidth: 760, alignment: .leading).frame(maxWidth: .infinity)
                }
                .onChange(of: thread.entries.count) { _ in withAnimation { proxy.scrollTo("end") } }
                .onChange(of: mail.action?.stage) { _ in Task { try? await Task.sleep(nanoseconds: 150_000_000); withAnimation { proxy.scrollTo("end") } } }
            }
            inputBar
        }
    }

    private var header: some View {
        VStack(alignment: .leading, spacing: 8) {
            (Text("Mail › ").foregroundStyle(.secondary) + Text(verbatim: task.title).fontWeight(.semibold)).font(.title2).lineLimit(2)
            HStack(spacing: 10) {
                Text(verbatim: task.paused ? "Paused · \(task.when())" : task.when()).foregroundStyle(.secondary)
                Button("Check now") { mail.checkNow(task.id) }
                    .buttonStyle(SabaiButtonStyle(prominent: false)).disabled(thread.checking || mail.phase != .ready)
                if task.once != nil {
                    Menu(task.lookedBack ? "Check again" : "Change day") { ForEach(CheckBack.choices, id: \.self) { days in Button(CheckBack.text(days)) { mail.checkAgain(task.id, in: days) } } }.fixedSize()
                }
                if thread.checking { ProgressView().controlSize(.small) }
            }
        }
    }

    private var inputBar: some View {
        HStack(spacing: 10) {
            TextField(thread.canAsk ? "Ask about this task" : "Chat is not available yet", text: $draft, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...4).onSubmit(send)
                .disabled(!thread.canAsk).accessibilityLabel("Message")
            if thread.replying {
                Button("Stop", action: thread.stop).buttonStyle(SabaiButtonStyle(prominent: false))
            } else {
                Button("Send", action: send).buttonStyle(SabaiButtonStyle())
                    .disabled(!thread.canAsk || draft.trimmingCharacters(in: .whitespaces).isEmpty)
            }
        }
        .padding(12)
        .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 12))
        .overlay(RoundedRectangle(cornerRadius: 12).stroke(Color.secondary.opacity(0.4)))
        .padding(.horizontal, 24).padding(.bottom, 20).padding(.top, 8)
        .frame(maxWidth: 808)
    }

    private func send() {
        thread.send(draft)
        draft = ""
    }
}

/// Mail, and under it one row per task. Settings stays below.
struct Sidebar: View {
    @ObservedObject var mail: MailViewModel
    @ObservedObject var code: CodeViewModel
    var openSettings: () -> Void
    @State private var renaming: MailTask?
    @State private var newName = ""
    @State private var rescheduling: MailTask?
    @State private var deleting: MailTask?

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Button { mail.openMail() } label: {
                HStack(spacing: 6) {
                    Text("Mail").fontWeight(.semibold).foregroundStyle(mail.selection == .mail ? Color.sabai : Color.primary)
                    Spacer(minLength: 0)
                    if mail.selection != .mail, let run = mail.browseRun { YourTurn(run: run) }
                }.rowStyle(selected: mail.selection == .mail)
            }.buttonStyle(.plain).focusEffectDisabled()
            .accessibilityAddTraits(mail.selection == .mail ? .isSelected : [])
            ForEach(mail.tasks) { task in row(task) }
            if code.visible { CodeSidebar(mail: mail, code: code) }
            Button(action: openSettings) { Text("Settings").rowStyle(selected: false) }
                .buttonStyle(.plain).focusEffectDisabled().padding(.top, 14)
            Spacer()
        }
        .padding(12)
        .frame(width: 190)
        .background(Color.secondary.opacity(0.08))
        .alert("Rename task", isPresented: Binding(get: { renaming != nil }, set: { if !$0 { renaming = nil } })) {
            TextField("Name", text: $newName)
            Button("Rename") { if let task = renaming { mail.renameTask(task.id, to: newName) } }
            Button("Cancel", role: .cancel) {}
        }
        .alert("Delete this task?", isPresented: Binding(get: { deleting != nil }, set: { if !$0 { deleting = nil } })) {
            Button("Delete", role: .destructive) { if let task = deleting { mail.deleteTask(task.id) } }
            Button("Cancel", role: .cancel) {}
        } message: { Text("It stops checking and its results are removed. Your mail is not changed.") }
        .sheet(item: $rescheduling) { ChangeTime(mail: mail, task: $0) }
    }

    private func row(_ task: MailTask) -> some View {
        let selected = mail.selection == .task(task.id)
        return Button { mail.openTask(task.id) } label: {
            VStack(alignment: .leading, spacing: 1) {
                HStack(spacing: 6) {
                    Text(verbatim: task.title).lineLimit(1).foregroundStyle(selected ? Color.sabai : Color.primary)
                    Spacer(minLength: 0)
                    if task.review {
                        Text("Review").font(.caption2.weight(.medium)).foregroundStyle(Color.sabaiAmber)
                            .padding(.horizontal, 6).padding(.vertical, 2).background(Color.sabaiAmber.opacity(0.15), in: Capsule())
                    }
                }
                Text(verbatim: task.paused ? "Paused" : task.when()).font(.caption).foregroundStyle(.secondary).lineLimit(1)
            }
            .rowStyle(selected: selected)
        }
        .buttonStyle(.plain).focusEffectDisabled()
        .padding(.leading, 12)
        .overlay(alignment: .leading) { Rectangle().fill(Color.secondary.opacity(0.3)).frame(width: 1) }
        .accessibilityAddTraits(selected ? .isSelected : [])
        .contextMenu {
            Button("Rename") { newName = task.title; renaming = task }
            if task.once == nil { Button("Change time") { rescheduling = task } }
            Button(task.paused ? "Resume" : "Pause") { mail.togglePause(task.id) }
            Button("Delete", role: .destructive) { deleting = task }
        }
    }
}

/// The question waits in the Mail chat while another screen is open.
private struct YourTurn: View {
    @ObservedObject var run: BrowseRun
    var body: some View {
        if [.yes, .stuck].contains(run.state.nudge) {
            Text("Your turn").font(.caption2.weight(.medium)).foregroundStyle(Color.sabaiAmber)
                .padding(.horizontal, 6).padding(.vertical, 2).background(Color.sabaiAmber.opacity(0.15), in: Capsule())
        }
    }
}

extension View {
    func rowStyle(selected: Bool) -> some View {
        padding(.horizontal, 10).padding(.vertical, 7).frame(maxWidth: .infinity, alignment: .leading)
            .background(selected ? Color.sabai.opacity(0.12) : Color.clear, in: RoundedRectangle(cornerRadius: 8))
            .contentShape(Rectangle())
    }
}

private struct ChangeTime: View {
    @ObservedObject var mail: MailViewModel
    let task: MailTask
    @State private var schedule: TaskSchedule
    @Environment(\.dismiss) private var dismiss

    init(mail: MailViewModel, task: MailTask) {
        self.mail = mail
        self.task = task
        _schedule = State(initialValue: task.schedule)
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 14) {
            Text(verbatim: "When should I check \(task.title)?").font(.headline).lineLimit(2)
            HStack(spacing: 8) { Text("When").foregroundStyle(.secondary); WhenMenu(schedule: $schedule) }
            HStack(spacing: 8) {
                Button("Save") { mail.setSchedule(task.id, schedule); dismiss() }.buttonStyle(SabaiButtonStyle())
                Button("Cancel") { dismiss() }.buttonStyle(SabaiButtonStyle(prominent: false))
            }
        }
        .padding(20).frame(width: 340)
    }
}
