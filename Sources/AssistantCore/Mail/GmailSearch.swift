import Foundation

/// One search result, ready to show: plain text only.
public struct MailHit: Equatable, Sendable {
    public let sender: String
    public let address: String   // empty when the From header could not be read
    public let date: Date
    public let subject: String
    public let snippet: String
    public let id: String   // the Gmail message id; empty when the mail is not one Reply can act on
    public init(sender: String, address: String = "", date: Date, subject: String, snippet: String, id: String = "") {
        self.sender = sender; self.address = address; self.date = date; self.subject = subject; self.snippet = snippet; self.id = id
    }
}

extension GmailClient {
    static let maxQueryLength = 200
    static let searchLimit = 5

    /// A trimmed, non-empty query of at most 200 characters.
    static func checkedQuery(_ query: String) throws -> String {
        let q = PyText.strip(String(query.prefix(maxQueryLength)))
        guard !q.isEmpty else { throw MailError("Type something to search for.") }
        return q
    }

    /// The newest mails matching a Gmail search, as sender, date, subject and a short snippet. Read-only.
    public func search(query: String) async throws -> [MailHit] {
        try await hits(query: try Self.checkedQuery(query), limit: Self.searchLimit)
    }

    func hits(query: String, limit: Int) async throws -> [MailHit] {
        let listing = try await json("messages", [("q", query), ("maxResults", String(limit))])
        let ids = try ((listing["messages"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.map(Self.checkedID)
        let params = [("format", "metadata")] + ["From", "Subject"].map { ("metadataHeaders", $0) }
        return try await mapConcurrently(Array(ids.prefix(limit))) { [self] in Self.hit(try await json("messages/\($0)", params)) }
    }

    static func hit(_ message: [String: Any]) -> MailHit {
        let headers = headerMap(message, fields: ["From", "Subject"])
        let from = MailAddress.parseHeader(headers["From"])
        let ms = Double(message["internalDate"] as? String ?? "") ?? 0
        return MailHit(sender: WatchText.clean(from.name.isEmpty ? from.address : from.name, max: 60), address: from.address, date: Date(timeIntervalSince1970: ms / 1000),
                       subject: HeaderDecoding.decode(headers["Subject"]),
                       snippet: PyText.prefix(HTMLEntities.unescape(message["snippet"] as? String ?? ""), 200), id: message["id"] as? String ?? "")
    }
}
