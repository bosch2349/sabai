import Foundation

/// Everything the Mail screen needs from a mailbox. One real (Google), one demo (synthetic).
public protocol MailBackend {
    var isDemo: Bool { get }
    /// The signed-in address, or nil when signed out.
    func account() -> String?
    func connect() async throws -> String
    func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem]
    /// The scan with the number of mails too large to read, so the screen can say so.
    func scanned(progress: @escaping @Sendable (String) -> Void) async throws -> (items: [MailItem], skipped: Int)
    /// The same mailbox, but every call that reads or writes refuses when Sabai is no longer set to this account.
    func bound(to account: String) -> MailBackend
    func search(_ query: String) async throws -> [MailHit]
    /// The account Sabai uses, even when its saved sign-in is gone. Nil before the first sign-in.
    func pinnedAccount() -> String?
    func use(_ address: String) throws
    /// The mailbox the new-mail watch reads. Throws a MailError with a kind when the sign-in ended.
    func watchMailbox() async throws -> WatchMailbox
    /// Demo only: a synthetic briefing and alert, so nothing real is read.
    func demoWatch(now: Date) -> WatchOutcome?
    /// Drafts and events. Throws a MailError with a kind when the second sign-in is missing or ended.
    func actions() throws -> MailActions
    /// The second Google sign-in (drafts and events). Called only from the user's click.
    func allowActions() async throws -> String
    /// Removes Sabai's Google sign-in for the account in use from this Mac. Throws when the Keychain refuses.
    func disconnect(_ account: String) throws
}

extension MailBackend {
    public func scanned(progress: @escaping @Sendable (String) -> Void) async throws -> (items: [MailItem], skipped: Int) { (try await scan(progress: progress), 0) }
    public func bound(to account: String) -> MailBackend { self }
    public func pinnedAccount() -> String? { account() }
    public func use(_ address: String) throws {}
    public func watchMailbox() async throws -> WatchMailbox { throw MailError("New-mail checks are not available here.") }
    public func demoWatch(now: Date) -> WatchOutcome? { nil }
    public func disconnect(_ account: String) throws {}
    public func actions() throws -> MailActions { throw MailError("Saving drafts and events is not available here.") }
    public func allowActions() async throws -> String { throw MailError("Saving drafts and events is not available here.") }
}

/// Mac notifications for alerts. The real one lives in the app target; it must never touch UNUserNotificationCenter outside an app bundle.
public protocol AlertNotifier {
    var available: Bool { get }
    /// Shows the macOS permission prompt. Called only from the user's click.
    func requestPermission() async -> Bool
    func post(_ text: String) async
    /// A task's notification: opening it goes to that task.
    func post(_ text: String, taskID: String) async
}

extension AlertNotifier {
    public func post(_ text: String, taskID: String) async { await post(text) }
}

public struct GoogleMailBackend: MailBackend {
    let auth: GoogleAuth
    let expected: String?   // set by bound(to:): the account on screen
    public let isDemo = false
    public static let months = 12
    public init(auth: GoogleAuth) { self.auth = auth; expected = nil }
    private init(auth: GoogleAuth, expected: String) { self.auth = auth; self.expected = expected }

    public func bound(to account: String) -> MailBackend { GoogleMailBackend(auth: auth, expected: account) }

    /// Called whenever a token is about to be taken: a pin changed elsewhere (ua-cli google use) must not move a read or write to another account.
    private func verified(_ pinned: String?) throws {
        if let expected, pinned != expected { throw MailError.accountChanged }
    }

    public func account() -> String? {
        auth.pin.current().flatMap { auth.hasToken($0) ? $0 : nil }
    }

    public func connect() async throws -> String {
        try await auth.login(scope: "readonly")
    }

    public func pinnedAccount() -> String? { auth.pin.current() }
    public func disconnect(_ account: String) throws { try auth.disconnect(account) }
    public func use(_ address: String) throws { try auth.use(address) }

    public func actions() throws -> MailActions {
        try verified(auth.pin.current())   // first: what another account lacks is not this one's missing permission
        guard let account = auth.pin.current(), auth.hasActToken(account) else { throw MailError("Sabai has no permission to save drafts and events yet.", kind: .noSavedLogin) }
        let auth = self.auth, check = verified
        return GoogleMailActions(readToken: { try check(auth.pin.current()); return try await auth.accessToken(account) },
                                 actToken: { try check(auth.pin.current()); return try await auth.accessToken(account, service: GoogleConstants.actService) }, transport: auth.transport)
    }

    /// The second sign-in must be for the account Sabai uses.
    public func allowActions() async throws -> String {
        try await auth.login(scope: "act") { try Self.checkActAccount(signedIn: $0, pinned: auth.pin.current()) }   // before anything is saved
    }

    static func checkActAccount(signedIn: String, pinned: String?) throws {
        guard signedIn == pinned else {
            throw MailError("That sign-in was for \(signedIn), but Sabai uses \(pinned ?? "another account"). Allow it again with the same account.")
        }
    }

    public func watchMailbox() async throws -> WatchMailbox {
        let address = try auth.signedIn()
        try verified(address)
        return GmailClient(token: try await auth.accessToken(address), transport: auth.transport)
    }

    public func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] { try await scanned(progress: progress).items }

    public func scanned(progress: @escaping @Sendable (String) -> Void) async throws -> (items: [MailItem], skipped: Int) {
        let auth = self.auth, check = verified
        let scan = MoneyScan(auth: auth, print: { text in
            let clean = text.trimmingCharacters(in: .whitespacesAndNewlines)
            if !clean.isEmpty { progress(clean) }
        }, makeSource: { address in try check(auth.pin.current()); return GmailClient(token: try await auth.accessToken(address), transport: auth.transport) })
        let done = try await scan.run(account: try auth.signedIn(), months: Self.months, rulesOnly: false, saveReport: false)
        return (done.items, done.skipped)
    }

    public func search(_ query: String) async throws -> [MailHit] {
        let address = try auth.signedIn()
        try verified(address)
        return try await GmailClient(token: try await auth.accessToken(address), transport: auth.transport).search(query: query)
    }
}
