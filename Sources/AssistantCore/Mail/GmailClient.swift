import Foundation

public typealias HeaderRow = [String: String]

/// What the money scan needs from a mailbox. GmailClient implements it; tests fake it.
public protocol MailSource {
    func headerPages(query: String, sinceMs: Int64, fields: [String]) -> AsyncThrowingStream<[HeaderRow], Error>
    /// Fetches each message and hands its bytes to `parse` inside the same task, so raw mails are never all held at once.
    /// Mails over `GmailClient.maxRawBytes` are skipped and counted.
    func parsedMessages(ids: [String], parse: @escaping @Sendable (Data) -> MailItem?) async throws -> (items: [MailItem], skipped: Int)
}

/// Throttled, retrying Gmail calls (readonly scope).
public final class GmailClient: MailSource {
    static let workers = 6
    static let tries = 7
    static let maxRawBytes = 5_000_000
    static let rateReasons: Set<String> = ["rateLimitExceeded", "userRateLimitExceeded"]   // Gmail sends these as 403, not 429

    private let token: String
    private let transport: HTTPTransport
    private let sleep: (Double) async throws -> Void
    private let throttle = Throttle(perSecond: 40)

    public init(token: String, transport: @escaping HTTPTransport = MailHTTP.urlSession,
                sleep: @escaping (Double) async throws -> Void = { try await Task.sleep(nanoseconds: UInt64($0 * 1e9)) }) {
        self.token = token
        self.transport = transport
        self.sleep = sleep
    }

    static func retryable(status: Int, body: Data) -> Bool {
        if [429, 500, 503].contains(status) { return true }
        guard status == 403, let json = (try? JSONSerialization.jsonObject(with: body)) as? [String: Any],
              let errors = (json["error"] as? [String: Any])?["errors"] as? [[String: Any]] else { return false }
        return !Set(errors.compactMap { $0["reason"] as? String }).isDisjoint(with: rateReasons)
    }

    /// Message ids go into a URL path: only the characters Gmail ids use.
    static func checkedID(_ id: String) throws -> String {
        guard !id.isEmpty, id.utf8.count <= 128, id.unicodeScalars.allSatisfy({ $0.isASCII && ($0.properties.isAlphabetic || $0.properties.numericType != nil || $0 == "-" || $0 == "_") }) else {
            throw MailError("Invalid Gmail message id.")
        }
        return id
    }

    func json(_ path: String, _ params: [(String, String)]) async throws -> [String: Any] {
        var url = GoogleConstants.gmailBase + path
        if !params.isEmpty { url += "?" + MailHTTP.query(params) }
        var request = URLRequest(url: URL(string: url)!, timeoutInterval: 30)
        request.setValue("Bearer \(token)", forHTTPHeaderField: "Authorization")
        for attempt in 0..<Self.tries {
            try await throttle.wait()
            let (data, response) = try await transport(request)
            if (200..<300).contains(response.statusCode) {
                guard let object = (try? JSONSerialization.jsonObject(with: data)) as? [String: Any] else {
                    throw MailError("Gmail sent a reply that is not a JSON object.")
                }
                return object
            }
            if attempt == Self.tries - 1 || !Self.retryable(status: response.statusCode, body: data) {
                throw MailError("Gmail request failed: HTTP \(response.statusCode)", status: response.statusCode)
            }
            try await sleep(min(pow(2, Double(attempt)), 30))
        }
        throw MailError("Gmail request failed")
    }

    /// Runs `work` for every item, at most `workers` at a time, results in input order.
    func mapConcurrently<T: Sendable>(_ ids: [String], _ work: @escaping @Sendable (String) async throws -> T) async throws -> [T] {
        try await withThrowingTaskGroup(of: (Int, T).self) { group in
            var results = [T?](repeating: nil, count: ids.count), started = 0
            func startNext() { let i = started; started += 1; let id = ids[i]; group.addTask { (i, try await work(id)) } }
            while started < min(Self.workers, ids.count) { startNext() }
            while let (i, value) = try await group.next() {
                results[i] = value
                if started < ids.count { startNext() }
            }
            return results.compactMap { $0 }
        }
    }

    static func headerMap(_ message: [String: Any], fields: [String]) -> HeaderRow {
        let headers = ((message["payload"] as? [String: Any])?["headers"] as? [[String: Any]]) ?? []
        var found: [String: String] = [:]
        for h in headers { if let n = h["name"] as? String, let v = h["value"] as? String { found[n.lowercased()] = v } }
        return Dictionary(uniqueKeysWithValues: fields.map { ($0, found[$0.lowercased()] ?? "") })
    }

    /// Header rows of the mails that match `query`, page by page, newest first, until a page holds nothing newer than sinceMs.
    public func headerPages(query: String, sinceMs: Int64, fields: [String]) -> AsyncThrowingStream<[HeaderRow], Error> {
        AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    var page: String?
                    repeat {
                        var params = [("q", "after:\(sinceMs / 1000) \(query)"), ("maxResults", "500")]
                        if let page { params.append(("pageToken", page)) }
                        let listing = try await self.json("messages", params)
                        let ids = try ((listing["messages"] as? [[String: Any]]) ?? []).compactMap { $0["id"] as? String }.map(Self.checkedID)
                        let recent = try await self.recentHeaders(ids, sinceMs: sinceMs, fields: fields)
                        continuation.yield(recent)
                        page = (listing["nextPageToken"] as? String).flatMap { $0.isEmpty ? nil : $0 }
                        if recent.isEmpty { break }
                    } while page != nil
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    private func recentHeaders(_ ids: [String], sinceMs: Int64, fields: [String]) async throws -> [HeaderRow] {
        let params = [("format", "metadata")] + fields.map { ("metadataHeaders", $0) }
        let messages = try await mapConcurrently(ids) { [self] in try await json("messages/\($0)", params) }
        return messages.compactMap { message in
            let internalDate = Int64(message["internalDate"] as? String ?? "") ?? 0
            guard internalDate >= sinceMs, let id = message["id"] as? String else { return nil }
            return Self.headerMap(message, fields: fields).merging(["id": id]) { $1 }
        }
    }

    /// Raw RFC 822 bytes of one message; nil when it is larger than maxRawBytes.
    func fetchRaw(_ id: String) async throws -> Data? { try await fetchRawDated(id)?.raw }

    /// The same, with the time Gmail received the mail.
    func fetchRawDated(_ id: String) async throws -> (raw: Data, received: Date?)? {
        let message = try await json("messages/\(id)", [("format", "raw")])
        guard let raw = message["raw"] as? String else { throw MailError("The Gmail reply has no raw message.") }
        guard raw.utf8.count / 4 * 3 <= Self.maxRawBytes else { return nil }
        let ms = Double(message["internalDate"] as? String ?? "")
        return (BodyDecoding.base64(Data(raw.replacingOccurrences(of: "-", with: "+").replacingOccurrences(of: "_", with: "/").utf8)),
                ms.map { Date(timeIntervalSince1970: $0 / 1000) })
    }

    /// Full RFC 822 bytes for each id, in order (messages over the size limit are left out).
    public func rawMessages(ids: [String]) async throws -> [Data] {
        let checked = try ids.map(Self.checkedID)
        return try await mapConcurrently(checked) { [self] in try await fetchRaw($0) }.compactMap { $0 }
    }

    public func parsedMessages(ids: [String], parse: @escaping @Sendable (Data) -> MailItem?) async throws -> (items: [MailItem], skipped: Int) {
        let checked = try ids.map(Self.checkedID)
        let results = try await mapConcurrently(checked) { [self] id -> (MailItem?, Bool) in
            guard let found = try await fetchRawDated(id) else { return (nil, true) }
            var item = parse(found.raw)
            item?.received = found.received
            item?.id = id
            return (item, false)
        }
        return (results.compactMap(\.0), results.filter(\.1).count)
    }
}
