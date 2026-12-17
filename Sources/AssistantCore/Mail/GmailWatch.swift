import Foundation

extension GmailClient: WatchMailbox {
    static let importantQuery = "is:important in:inbox newer_than:1d"

    static func text(_ value: Any?) -> String? {
        (value as? String) ?? (value as? NSNumber)?.stringValue
    }

    public func profileHistoryId() async throws -> String {
        guard let id = Self.text(try await json("profile", [])["historyId"]) else { throw MailError("The Gmail profile has no history id.") }
        return id
    }

    public func historyPage(since: String, pageToken: String?) async throws -> WatchHistoryPage {
        var params = [("startHistoryId", since), ("historyTypes", "messageAdded"), ("labelId", "INBOX"), ("maxResults", "500")]
        if let pageToken { params.append(("pageToken", pageToken)) }
        let found = try await json("history", params)
        let ids = ((found["history"] as? [[String: Any]]) ?? []).flatMap { ($0["messagesAdded"] as? [[String: Any]]) ?? [] }
            .compactMap { ($0["message"] as? [String: Any])?["id"] as? String }.filter { (try? Self.checkedID($0)) != nil }
        return WatchHistoryPage(ids: ids, next: (found["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }, historyId: Self.text(found["historyId"]))
    }

    public func rawMessage(_ id: String) async throws -> Data? {
        do { return try await fetchRaw(try Self.checkedID(id)) } catch let error as MailError where error.status == 404 { return nil }
    }

    public func importantMails() async throws -> [MailHit] {
        try await hits(query: Self.importantQuery, limit: MailWatch.topMails * 3)
    }
}
