import Foundation

/// Gmail drafts and Google Calendar events. Reads use the read sign-in, writes the second one. Every write is one request, never repeated.
/// No call here reaches a send endpoint.
public struct GoogleMailActions: MailActions {
    static let calendarBase = "https://www.googleapis.com/calendar/v3/calendars/primary/events"
    let readToken: () async throws -> String
    let actToken: () async throws -> String
    let transport: HTTPTransport

    public init(readToken: @escaping () async throws -> String, actToken: @escaping () async throws -> String,
                transport: @escaping HTTPTransport = MailHTTP.urlSession) {
        self.readToken = readToken; self.actToken = actToken; self.transport = transport
    }

    /// The read sign-in ending is not the drafts permission ending: it is reported as a signed-out Gmail, not as a missing second permission.
    private func gmail() async throws -> GmailClient {
        do { return GmailClient(token: try await readToken(), transport: transport) } catch let error as MailError where error.kind != .other && error.kind != .signedOut {
            throw MailError(error.message, kind: .signedOut)
        }
    }

    public func replySource(_ messageID: String) async throws -> ReplySource {
        let fields = ["From", "Reply-To", "Subject", "Message-ID", "References"]
        let message = try await gmail().json("messages/\(try GmailClient.checkedID(messageID))", [("format", "metadata")] + fields.map { ("metadataHeaders", $0) })
        let h = GmailClient.headerMap(message, fields: fields)
        let from = MailAddress.parseHeader(h["From"])
        guard !from.address.isEmpty else { throw MailError("I could not read who sent this mail, so I can't reply to it.") }
        let rawReplyTo = PyText.strip(h["Reply-To"] ?? "")
        let replyTo = MailAddress.parseHeader(rawReplyTo).address
        return ReplySource(address: from.address, name: WatchText.clean(from.name, max: 60), replyTo: replyTo.isEmpty && !rawReplyTo.isEmpty ? "an address I could not read" : replyTo,
                           subject: HeaderDecoding.decode(h["Subject"]), messageID: h["Message-ID"] ?? "", references: h["References"] ?? "",
                           threadID: message["threadId"] as? String ?? "")
    }

    public func mailText(_ messageID: String) async throws -> String {
        guard let raw = try await gmail().rawMessages(ids: [messageID]).first else { return "" }
        return PyText.prefix(MailItem.bodyText(MimeParser.parse(raw)), 5000)
    }

    public func createDraft(raw: Data, threadID: String) async throws -> String { try await createDraftStamped(raw: raw, threadID: threadID).id }

    public func createDraftStamped(raw: Data, threadID: String) async throws -> (id: String, stamp: String?) {
        var message: [String: Any] = ["raw": raw.base64EncodedString().replacingOccurrences(of: "+", with: "-").replacingOccurrences(of: "/", with: "_")]
        if !threadID.isEmpty { message["threadId"] = threadID }
        let reply = try await write("POST", GoogleConstants.gmailBase + "drafts", ["message": message])
        return (try await created(reply), (reply["message"] as? [String: Any])?["id"] as? String)   // every edit of a draft makes a new message id
    }

    public func createEvent(_ event: EventRequest) async throws -> String { try await createEventStamped(event).id }

    public func createEventStamped(_ event: EventRequest) async throws -> (id: String, stamp: String?) {
        let zone = TimeZone(identifier: event.timeZone) ?? .current
        let local = DateFormatter()
        local.locale = Locale(identifier: "en_US_POSIX"); local.timeZone = zone; local.dateFormat = "yyyy-MM-dd'T'HH:mm:ss"
        func point(_ date: Date) -> [String: String] { ["dateTime": local.string(from: date), "timeZone": zone.identifier] }
        let body: [String: Any] = ["summary": event.title, "start": point(event.start), "end": point(event.end)]   // no guests
        let reply = try await write("POST", Self.calendarBase + "?sendUpdates=none", body)
        return (try await created(reply), (reply["etag"] as? String) ?? (reply["updated"] as? String))
    }

    private func created(_ reply: [String: Any]) async throws -> String {
        guard let id = reply["id"] as? String, Self.safe(id) else { throw ActionUnsure() }   // Google answered, but not with what was made
        return id
    }

    public func delete(_ kind: ActionKind, id: String) async throws { try await delete(kind, id: id, ifMatch: nil) }

    /// An event is deleted only if its etag is still `ifMatch` (412 otherwise). Gmail drafts have no such guard.
    public func delete(_ kind: ActionKind, id: String, ifMatch: String?) async throws {
        let guarded = kind == .event ? ifMatch.map { ["If-Match": $0] } ?? [:] : [:]
        do { _ = try await write("DELETE", try url(kind, id) + (kind == .event ? "?sendUpdates=none" : ""), nil, headers: guarded) } catch let error as MailError where [404, 410].contains(error.status ?? 0) {}   // already gone
    }

    public func exists(_ kind: ActionKind, id: String) async -> Bool? {
        guard let url = try? url(kind, id), let token = try? await actToken() else { return nil }
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await transport(request) else { return nil }
        switch response.statusCode {
        case 200..<300: return kind == .event ? ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["status"] as? String != "cancelled" : true
        case 404, 410: return false
        default: return nil
        }
    }

    public func events(from: Date, to: Date) async throws -> [CalendarEvent] {
        let utc = ISO8601DateFormatter()
        let query = MailHTTP.query([("timeMin", utc.string(from: from)), ("timeMax", utc.string(from: to)), ("singleEvents", "true"), ("orderBy", "startTime"), ("maxResults", "50")])
        var request = URLRequest(url: URL(string: Self.calendarBase + "?" + query)!, timeoutInterval: 30)
        request.setValue("Bearer \(try await actToken())", forHTTPHeaderField: "Authorization")
        let (data, response) = try await transport(request)
        guard (200..<300).contains(response.statusCode) else { throw Self.failure(response.statusCode, body: data) }
        guard let items = ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["items"] as? [[String: Any]] else {
            throw MailError("Google's calendar answer could not be read.")   // not "no events"
        }
        return items.compactMap(Self.event)
    }

    public func readBack(_ kind: ActionKind, id: String) async -> SavedItem? {
        guard let base = try? url(kind, id), let token = try? await actToken() else { return nil }
        var request = URLRequest(url: URL(string: kind == .draft ? base + "?format=raw" : base)!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        guard let (data, response) = try? await transport(request), (200..<300).contains(response.statusCode),
              let json = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else { return nil }
        return kind == .draft ? Self.draftCopy(json) : Self.eventCopy(json)
    }

    private static func draftCopy(_ json: [String: Any]) -> SavedItem? {
        guard let message = json["message"] as? [String: Any], let stamp = message["id"] as? String, let raw = message["raw"] as? String else { return nil }
        let parsed = MimeParser.parse(BodyDecoding.base64(Data(raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").utf8)))
        return SavedItem(stamp: stamp, to: parsed.header("to") ?? "", subject: HeaderDecoding.decode(parsed.header("subject")), body: MailItem.bodyText(parsed),
                         hasCcOrBcc: !PyText.strip(parsed.header("cc") ?? "").isEmpty || !PyText.strip(parsed.header("bcc") ?? "").isEmpty)
    }

    private static func eventCopy(_ json: [String: Any]) -> SavedItem? {
        guard let stamp = (json["etag"] as? String) ?? (json["updated"] as? String) else { return nil }
        return SavedItem(stamp: stamp, title: json["summary"] as? String ?? "", start: moment(json["start"])?.date, end: moment(json["end"])?.date,
                         guests: (json["attendees"] as? [Any])?.count ?? 0)
    }

    // MARK: requests

    private static func safe(_ id: String) -> Bool { id.matches(#"^[A-Za-z0-9_-]{1,200}\z"#) }

    private func url(_ kind: ActionKind, _ id: String) throws -> String {
        guard Self.safe(id) else { throw MailError("Invalid id.") }
        return (kind == .draft ? GoogleConstants.gmailBase + "drafts/" : Self.calendarBase + "/") + id
    }

    /// Google also sends 403 for "too many requests": that is not a lost permission, and nothing was saved.
    static func failure(_ status: Int, body: Data = Data()) -> MailError {
        if status == 403, GmailClient.retryable(status: 403, body: body) { return MailError("Google is busy right now. Nothing was saved. Try again in a minute.", status: 429) }
        if status == 401 || status == 403 { return MailError("Google did not allow that.", kind: .noSavedLogin, status: status) }
        return MailError("Google refused the request: HTTP \(status)", status: status)
    }

    /// One request. When no answer arrives (timeout, lost connection, a server error) the thing may exist: ActionUnsure.
    private func write(_ method: String, _ url: String, _ body: [String: Any]?, headers: [String: String] = [:]) async throws -> [String: Any] {
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.httpMethod = method
        for (name, value) in headers { request.setValue(value, forHTTPHeaderField: name) }
        request.setValue("Bearer \(try await actToken())", forHTTPHeaderField: "Authorization")
        if let body {
            request.setValue("application/json", forHTTPHeaderField: "Content-Type")
            request.httpBody = try JSONSerialization.data(withJSONObject: body)
        }
        let data: Data, response: HTTPURLResponse
        do { (data, response) = try await transport(request) } catch { throw ActionUnsure() }
        guard (200..<300).contains(response.statusCode) else {
            if response.statusCode >= 500 { throw ActionUnsure() }
            throw Self.failure(response.statusCode, body: data)
        }
        return ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any]) ?? [:]
    }

    private static func event(_ item: [String: Any]) -> CalendarEvent? {
        guard item["status"] as? String != "cancelled", let start = moment(item["start"]), let end = moment(item["end"]) else { return nil }
        return CalendarEvent(title: WatchText.clean(item["summary"] as? String ?? "(No title)", max: 80), start: start.date, end: end.date, allDay: start.allDay)
    }

    private static func moment(_ value: Any?) -> (date: Date, allDay: Bool)? {
        guard let point = value as? [String: Any] else { return nil }
        if let text = point["dateTime"] as? String {
            let plain = ISO8601DateFormatter(), fractional = ISO8601DateFormatter()
            fractional.formatOptions = [.withInternetDateTime, .withFractionalSeconds]
            return (plain.date(from: text) ?? fractional.date(from: text)).map { ($0, false) }
        }
        let day = DateFormatter()
        day.locale = Locale(identifier: "en_US_POSIX"); day.dateFormat = "yyyy-MM-dd"
        return (point["date"] as? String).flatMap { day.date(from: $0) }.map { ($0, true) }
    }
}
