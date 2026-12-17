import AssistantCore
import SwiftUI

private let clock: DateFormatter = {
    let f = DateFormatter(); f.locale = Locale(identifier: "en_US"); f.dateFormat = "h:mm a"; return f
}()

/// The card for the one action in progress: permission, reply draft or calendar event. All text is made by code or typed by the user.
struct ActionCardHost: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        switch mail.action {
        case .permission(_, let notice, let waiting)?: PermissionCard(mail: mail, notice: notice, waiting: waiting)
        case .opening?: HStack(spacing: 10) { ProgressView().controlSize(.small); Text("Getting the mail…").foregroundStyle(.secondary) }.card()
        case .reply(let card)?: ReplyCardView(mail: mail, card: card)
        case .event(let card)?: EventCardView(mail: mail, card: card)
        case .problem(let text, let link)?:
            VStack(alignment: .leading, spacing: 10) {
                ErrorText(text: text)
                ManageLinkButton(link: link)
                Button("Close", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false))
            }.card()
        case nil: EmptyView()
        }
    }
}

private struct PermissionCard: View {
    @ObservedObject var mail: MailViewModel
    let notice: String?
    let waiting: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Allow Sabai to save drafts and events?").font(.headline)
            Text(verbatim: GoogleConstants.notices["act"] ?? "").font(.callout)
            if let notice { Text(verbatim: notice).font(.callout).foregroundStyle(Color.sabaiAmber) }
            if waiting {
                HStack(spacing: 10) {
                    ProgressView().controlSize(.small)
                    Text("Waiting for Google in your browser…")
                    Button("Cancel", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false))
                }
            } else {
                HStack(spacing: 8) {
                    Button("Allow in browser", action: mail.allowActions).buttonStyle(SabaiButtonStyle())
                    Button("Not now", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false))
                }
            }
        }
        .card()
    }
}

private struct ReplyCardView: View {
    @ObservedObject var mail: MailViewModel
    let card: ReplyCard
    @State private var tell = ""

    private var heading: String {
        switch card.written {
        case .refund?: return "Refund request. Saves to Gmail drafts, not sent. They decide if you get a refund."
        case .cancel?: return "Cancellation request. Saves to Gmail drafts, not sent. Nothing is cancelled until you send it and they confirm."
        case nil: return "Saves to Gmail drafts. Not sent."
        }
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text(heading).font(.callout).foregroundStyle(.secondary)
            line("To", card.source.address)
            if let note = card.addressNote { Text(verbatim: note).font(.callout).foregroundStyle(Color.sabaiAmber) }
            if let warning = card.source.replyToWarning { Text(verbatim: warning).font(.callout).foregroundStyle(Color.sabaiAmber) }
            line("Subject", card.subject)
            if editable, card.written == nil { choices; if card.canTell { tellField } }
            TextEditor(text: Binding(get: { card.body }, set: mail.setReplyBody))
                .font(.body).frame(minHeight: 130).padding(6).scrollContentBackground(.hidden)
                .background(Color(nsColor: .textBackgroundColor), in: RoundedRectangle(cornerRadius: 8))
                .overlay(RoundedRectangle(cornerRadius: 8).stroke(Color.secondary.opacity(0.4)))
                .disabled(!editable || card.suggesting).accessibilityLabel("Reply text")
            if let note = card.note { Text(verbatim: note).font(.callout).foregroundStyle(Color.sabaiAmber) }
            if let message = card.message { Text(verbatim: message).font(.callout).foregroundStyle(card.status == .unsure ? Color.sabaiAmber : Color.primary) }
            buttons
        }
        .card()
    }

    private var editable: Bool { card.status.canSave }

    private func line(_ name: String, _ value: String) -> some View {
        HStack(alignment: .firstTextBaseline, spacing: 8) {
            Text(verbatim: name).foregroundStyle(.secondary)
            Text(verbatim: value).textSelection(.enabled)
        }
    }

    private var choices: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 8) { choiceButtons }
            VStack(alignment: .leading, spacing: 8) { choiceButtons }
        }
    }

    private var choiceButtons: some View {
        ForEach(ReplyChoice.allCases, id: \.label) { choice in
            Button { mail.chooseReply(choice) } label: { Text(verbatim: choice.label).lineLimit(1) }.buttonStyle(SabaiButtonStyle(prominent: false))
        }
    }

    private var tellField: some View {
        HStack(spacing: 8) {
            TextField("Tell Sabai what to say", text: $tell).textFieldStyle(.roundedBorder).onSubmit(ask)
            if card.suggesting { ProgressView().controlSize(.small) }
            Button("Write it", action: ask).buttonStyle(SabaiButtonStyle(prominent: false))
                .disabled(card.suggesting || tell.trimmingCharacters(in: .whitespaces).isEmpty)
        }
    }

    private func ask() { mail.suggestReply(tell) }

    @ViewBuilder private var buttons: some View {
        switch card.status {
        case .saved:
            HStack(spacing: 8) {
                if card.undoOffered { Button("Undo", action: mail.undoAction).buttonStyle(SabaiButtonStyle(prominent: false)) }
                Button("Done", action: mail.dismissAction).buttonStyle(SabaiButtonStyle())
            }
        case .undone, .unsure, .left:
            Button("Close", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false))
        default:
            HStack(spacing: 8) {
                Button("Save draft", action: mail.saveDraft).buttonStyle(SabaiButtonStyle()).disabled(!card.canSave || card.status == .saving)
                Button("Cancel", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false)).disabled(card.status == .saving)
            }
        }
    }
}

private struct EventCardView: View {
    @ObservedObject var mail: MailViewModel
    let card: EventCard

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Saves to your calendar. No guests, no invitations.").font(.callout).foregroundStyle(.secondary)
            TextField("Title", text: Binding(get: { card.title }, set: { mail.setEvent(title: $0) })).textFieldStyle(.roundedBorder).disabled(!editable)
            Text("Check the date and time").font(.callout).foregroundStyle(Color.sabaiAmber)
            DatePicker("Date", selection: Binding(get: { card.start }, set: { mail.setEvent(day: $0) }), displayedComponents: .date).disabled(!editable)
            HStack(spacing: 16) {
                DatePicker("Start", selection: Binding(get: { card.start }, set: { mail.setEvent(start: $0) }), displayedComponents: .hourAndMinute)
                DatePicker("End", selection: Binding(get: { card.end }, set: { mail.setEvent(end: $0) }), displayedComponents: .hourAndMinute)
                Spacer(minLength: 0)
            }.disabled(!editable)
            if card.end <= card.start { Text("The end must be after the start.").font(.callout).foregroundStyle(Color.sabaiAmber) }
            overlaps
            if let note = card.note { Text(verbatim: note).font(.callout).foregroundStyle(Color.sabaiAmber) }
            if let message = card.message { Text(verbatim: message).font(.callout) }
            buttons
        }
        .environment(\.locale, Locale(identifier: "en_US"))   // the pickers speak English like the rest of the app
        .card()
    }

    private var editable: Bool { card.status.canSave }

    @ViewBuilder private var overlaps: some View {
        if card.calendarUnread {
            Text("I could not check your calendar for that time.").font(.callout).foregroundStyle(Color.sabaiAmber)
        } else if !card.overlaps.isEmpty {
            VStack(alignment: .leading, spacing: 4) {
                Text("Already on your calendar at that time:").font(.callout.weight(.medium)).foregroundStyle(Color.sabaiAmber)
                ForEach(Array(card.overlaps.enumerated()), id: \.offset) { _, event in
                    Text(verbatim: "\(event.allDay ? "All day" : "\(clock.string(from: event.start))–\(clock.string(from: event.end))") \(event.title)").font(.callout)
                }
            }
        }
    }

    @ViewBuilder private var buttons: some View {
        switch card.status {
        case .saved:
            HStack(spacing: 8) {
                if card.undoOffered { Button("Undo", action: mail.undoAction).buttonStyle(SabaiButtonStyle(prominent: false)) }
                Button("Done", action: mail.dismissAction).buttonStyle(SabaiButtonStyle())
            }
        case .undone, .unsure, .left:
            Button("Close", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false))
        default:
            HStack(spacing: 8) {
                Button("Save event", action: mail.saveEvent).buttonStyle(SabaiButtonStyle()).disabled(!card.canSave || card.status == .saving)
                Button("Cancel", action: mail.dismissAction).buttonStyle(SabaiButtonStyle(prominent: false)).disabled(card.status == .saving)
            }
        }
    }
}

/// The two actions under a mail row.
struct MailActionLinks: View {
    let hit: MailHit
    @ObservedObject var mail: MailViewModel

    var body: some View {
        if !hit.id.isEmpty {
            HStack(spacing: 8) {
                Button("Reply") { mail.replyTo(hit) }
                Button("Add to calendar") { mail.addToCalendar(hit) }
            }
            .buttonStyle(SabaiButtonStyle(prominent: false, small: true)).padding(.top, 4)
        }
    }
}

/// Settings: the name that signs the replies.
struct RepliesSection: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        Section("Replies") {
            TextField("Your name in replies", text: $mail.replyName)
            Text("Sabai signs the reply drafts with this name. It starts as your Mac account's full name.").font(.caption).foregroundStyle(.secondary)
        }
    }
}
