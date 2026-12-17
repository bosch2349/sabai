import Foundation

/// The mail being answered, read again from Gmail when the reply card opens. The address is the From header only.
public struct ReplySource: Equatable, Sendable {
    public let address: String
    public let name: String
    public let replyTo: String   // empty when the mail has no Reply-To
    public let subject: String
    public let messageID: String
    public let references: String
    public let threadID: String
    public init(address: String, name: String, replyTo: String, subject: String, messageID: String, references: String, threadID: String) {
        self.address = address; self.name = name; self.replyTo = replyTo; self.subject = subject
        self.messageID = messageID; self.references = references; self.threadID = threadID
    }

    public var replyToWarning: String? {
        replyTo.isEmpty || replyTo.lowercased() == address.lowercased() ? nil
            : "This mail asks for replies to \(WatchText.clean(replyTo, max: 100)). Your draft goes to \(address), who sent it."
    }
}

public struct CalendarEvent: Equatable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public let allDay: Bool
    public init(title: String, start: Date, end: Date, allDay: Bool) { self.title = title; self.start = start; self.end = end; self.allDay = allDay }
}

public struct EventRequest: Equatable, Sendable {
    public let title: String
    public let start: Date
    public let end: Date
    public let timeZone: String
    public init(title: String, start: Date, end: Date, timeZone: String) { self.title = title; self.start = start; self.end = end; self.timeZone = timeZone }
}

public enum ActionKind: String, Codable, Sendable { case draft, event }

/// The answer to a save request never arrived. The thing may exist, so it is never asked for again.
public struct ActionUnsure: Error, Equatable {
    public init() {}
}

/// A saved draft or event as Google holds it now. The card is compared with it after saving, and `stamp` changes when anyone edits it.
public struct SavedItem: Equatable, Sendable {
    public var stamp: String   // a draft: its message id (every edit makes a new one); an event: its etag or updated time
    public var to = "", subject = "", body = "", title = ""
    public var hasCcOrBcc = false
    public var start: Date?, end: Date?
    public var guests = 0
    public init(stamp: String, to: String = "", subject: String = "", body: String = "", hasCcOrBcc: Bool = false,
                title: String = "", start: Date? = nil, end: Date? = nil, guests: Int = 0) {
        self.stamp = stamp; self.to = to; self.subject = subject; self.body = body; self.hasCcOrBcc = hasCcOrBcc
        self.title = title; self.start = start; self.end = end; self.guests = guests
    }

    /// What differs from the card the user saw, in words. Empty: it is what the card showed.
    func differences(fromDraftTo address: String, subject shown: String, body written: String) -> [String] {
        var found: [String] = []
        let who = MailAddress.parseHeader(to).address.lowercased()
        if who != address.lowercased() || to.contains(",") { found.append("the recipient") }
        if hasCcOrBcc { found.append("a Cc or Bcc was added") }
        if PyText.flatten(subject) != PyText.flatten(shown) { found.append("the subject") }
        if PyText.flatten(body) != PyText.flatten(PyText.prefix(written.trimmingCharacters(in: .whitespacesAndNewlines), 20_000)) { found.append("the text") }
        return found
    }

    func differences(fromEvent request: EventRequest) -> [String] {
        var found: [String] = []
        if title != request.title { found.append("the title") }
        if start.map({ abs($0.timeIntervalSince(request.start)) >= 1 }) ?? true { found.append("the start") }
        if end.map({ abs($0.timeIntervalSince(request.end)) >= 1 }) ?? true { found.append("the end") }
        if guests > 0 { found.append("guests were added") }
        return found
    }
}

/// Drafts and calendar events. Nothing here can send mail.
public protocol MailActions {
    func replySource(_ messageID: String) async throws -> ReplySource
    func mailText(_ messageID: String) async throws -> String
    func createDraft(raw: Data, threadID: String) async throws -> String
    func createEvent(_ event: EventRequest) async throws -> String
    func events(from: Date, to: Date) async throws -> [CalendarEvent]
    func delete(_ kind: ActionKind, id: String) async throws
    /// nil when Google could not answer.
    func exists(_ kind: ActionKind, id: String) async -> Bool?
    /// The saved draft or event as it is now; nil when Google could not answer or it is gone.
    func readBack(_ kind: ActionKind, id: String) async -> SavedItem?
    /// Create, and report what Google answered with: a draft's message id, an event's etag. That is the baseline Undo compares with.
    func createDraftStamped(raw: Data, threadID: String) async throws -> (id: String, stamp: String?)
    func createEventStamped(_ event: EventRequest) async throws -> (id: String, stamp: String?)
    /// `ifMatch`: delete only if the event is still this version (an etag).
    func delete(_ kind: ActionKind, id: String, ifMatch: String?) async throws
}

extension MailActions {
    public func readBack(_ kind: ActionKind, id: String) async -> SavedItem? { nil }
    public func createDraftStamped(raw: Data, threadID: String) async throws -> (id: String, stamp: String?) { (try await createDraft(raw: raw, threadID: threadID), nil) }
    public func createEventStamped(_ event: EventRequest) async throws -> (id: String, stamp: String?) { (try await createEvent(event), nil) }
    public func delete(_ kind: ActionKind, id: String, ifMatch: String?) async throws { try await delete(kind, id: id) }
}

/// The built-in AI, asked to rewrite a reply from the user's words. Its answer fills the text box and nothing else.
public protocol ReplySuggester {
    func suggest(instructions: String, prompt: String) async throws -> String
}
