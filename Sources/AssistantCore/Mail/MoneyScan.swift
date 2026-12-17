import Foundation

/// Read-only scan of the signed-in Gmail account for payments, trials, price changes, refunds and expiring points.
public struct MoneyScan {
    public let auth: GoogleAuth
    let makeSource: (String) async throws -> MailSource
    let labeler: MailLabeler?
    let now: () -> Date
    let print: (String) -> Void

    public init(auth: GoogleAuth, labeler: MailLabeler? = AppleClassifier.makeLabeler(), now: @escaping () -> Date = Date.init,
                print: @escaping (String) -> Void = { Swift.print($0, terminator: "") },
                makeSource: ((String) async throws -> MailSource)? = nil) {
        self.auth = auth
        self.labeler = labeler
        self.now = now
        self.print = print
        self.makeSource = makeSource ?? { [auth] address in GmailClient(token: try await auth.accessToken(address), transport: auth.transport) }
    }

    /// `--months N` with N in 1...1200; a missing flag means 12. Anything else is nil, never a silent default.
    public static func parseMonths(_ args: [String]) -> Int? {
        guard let flag = args.firstIndex(of: "--months") else { return 12 }
        guard args.indices.contains(flag + 1), let months = Int(args[flag + 1]), (1...1200).contains(months) else { return nil }
        return months
    }

    public struct Summary {
        public let total: Int
        public let counts: [(label: String, count: Int)]
        public let recurring: Int
        public let path: URL?   // nil when no report was saved
        public let skipped: Int
        public let items: [MailItem]
        public var line: String {
            "[Google sign-in (Gmail API)] \(total) messages checked · \(recurring) likely recurring · "
                + counts.map { "\($0.label) \($0.count)" }.joined(separator: ", ")
                + (skipped > 0 ? " · \(skipped) too large, skipped" : "")
        }
    }

    /// Month-sized windows of 30 days, like the Python scan.
    func sinceMs(months: Int) -> Int64 { Int64(now().addingTimeInterval(-Double(30 * months) * 86400).timeIntervalSince1970 * 1000) }

    func scanGmail(_ source: MailSource, months: Int) async throws -> (total: Int, items: [MailItem], skipped: Int) {
        var total = 0, candidates: [String] = []
        for try await page in source.headerPages(query: MailRules.gmailQuery, sinceMs: sinceMs(months: months), fields: ["Subject"]) {
            total += page.count
            candidates += page.filter { MailRules.classify(HeaderDecoding.decode($0["Subject"])) != nil }.compactMap { $0["id"] }
            print("\rChecking… \(total) messages (\(candidates.count) candidates)")
        }
        print("\n")
        try Task.checkCancellation()
        if !candidates.isEmpty { print("Reading \(candidates.count) payment mails…\n") }
        let found = try await source.parsedMessages(ids: candidates, parse: MailItem.parse)
        return (total, found.items, found.skipped)
    }

    /// Only Google sign-in is supported; an account without a Google token gets a clear error.
    func collect(_ account: String, months: Int) async throws -> (total: Int, items: [MailItem], skipped: Int) {
        switch auth.tokenScope(account) {
        case "readonly": return try await scanGmail(try await makeSource(account), months: months)
        case nil: throw MailError("This account has no Google sign-in. Sign in with: ua-cli google login (other mail providers are not supported in this app yet).", kind: .noSavedLogin)
        default: throw MailError(GoogleConstants.relogin, kind: .legacyScope)
        }
    }

    public func run(account: String, months: Int, rulesOnly: Bool, saveReport: Bool = true) async throws -> Summary {
        let scanned = try await collect(account, months: months)
        var items = scanned.items, method = "rules"
        if !rulesOnly, !items.isEmpty { print("Leaving out the ads…\n") }
        if !rulesOnly { (items, method) = try await AppleClassifier.refine(items, labeler: labeler) }
        try Task.checkCancellation()   // a cancelled scan never leaves a partial report
        let text = MoneyReport.report(account: account, total: scanned.total, items: items, method: method, generated: now(), skipped: scanned.skipped)
        let path = try saveReport ? save(account: account, text: text) : nil
        var counts: [(label: String, count: Int)] = []   // first-seen order, like the Python summary
        for item in items {
            guard let label = MailRules.label(item.category) else { continue }
            if let i = counts.firstIndex(where: { $0.label == label }) { counts[i].count += 1 } else { counts.append((label, 1)) }
        }
        return Summary(total: scanned.total, counts: counts, recurring: MoneyReport.recurring(items).count, path: path, skipped: scanned.skipped, items: items)
    }

    /// <data>/mailscan/report_<account>_<date>.md. A new file only (never follows or overwrites a link), mode 600.
    func save(account: String, text: String) throws -> URL {
        let dir = auth.pin.dataDir.appendingPathComponent("mailscan", isDirectory: true)
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd_HHmmss"
        let stem = "report_\(account.replacingOccurrences(of: "@", with: "_at_"))_\(f.string(from: now()))"
        for attempt in 1...99 {
            let path = dir.appendingPathComponent(attempt == 1 ? "\(stem).md" : "\(stem)-\(attempt).md")
            let fd = open(path.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
            if fd < 0, errno == EEXIST { continue }
            guard fd >= 0 else { break }
            defer { close(fd) }
            let bytes = Array(text.utf8)
            guard write(fd, bytes, bytes.count) == bytes.count else { break }
            return path
        }
        throw MailError("Could not save the report.")
    }
}
