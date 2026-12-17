import Foundation

/// An alert for the Mail screen and, if the user allows it, a Mac notification. Text is made by code from cleaned mail headers.
public struct WatchAlert: Codable, Equatable {
    public var key: String
    public var text: String
    public var domain: String?
    public var hit: MailHit?   // the mail it is about; kept only for the run that saw it, never saved
    public var more: Int?   // "and N more from <domain>": how many mails were left out of the queue
    enum CodingKeys: String, CodingKey { case key, text, domain, more }

    public init(key: String, text: String, domain: String? = nil, hit: MailHit? = nil, more: Int? = nil) {
        self.key = key; self.text = text; self.domain = domain; self.hit = hit; self.more = more
    }

    /// One alert as is; several as one line of at most 400 characters.
    public static func notificationText(_ batch: [WatchAlert]) -> String {
        let text = batch.count == 1 ? batch[0].text : "\(batch.count) alerts: " + batch.map { String($0.text.prefix(75)) }.joined(separator: " / ")
        return String(text.prefix(400))
    }
}

struct WatchReminder: Codable, Equatable {
    var key: String
    var name: String
    var day: String   // yyyy-MM-dd
    var amount: String?
    var domain: String
}

/// Everything the watch remembers: ids, keys and short texts. No mail bodies or subjects.
struct WatchState: Codable, Equatable {
    var account: String?
    var history: String?
    var sent: [String] = []
    var upcoming: [WatchReminder] = []
    var queue: [WatchAlert] = []
    var backlog: [String] = []
    var day = ""
    var count = 0
    var stopped = false
    var briefed = ""
    var muted: [String] = []
    var unreadTrials: [String] = []   // "day|key" of each trial mail with no single end date the watch saw
    var since: String?   // the day this watch began to see every new mail; trials before it come from the money scan
}

extension WatchState {
    /// A file from an older version, or one with a key missing, still loads. A wrong type is still an error (the file is then kept aside).
    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        func get<T: Decodable>(_ key: CodingKeys, _ fallback: T) throws -> T { try c.decodeIfPresent(T.self, forKey: key) ?? fallback }
        account = try c.decodeIfPresent(String.self, forKey: .account); history = try c.decodeIfPresent(String.self, forKey: .history)
        sent = try get(.sent, []); upcoming = try get(.upcoming, []); queue = try get(.queue, []); backlog = try get(.backlog, [])
        day = try get(.day, ""); count = try get(.count, 0); stopped = try get(.stopped, false); briefed = try get(.briefed, "")
        muted = try get(.muted, []); unreadTrials = try get(.unreadTrials, []); since = try c.decodeIfPresent(String.self, forKey: .since)
    }
}

protocol AccountState: Codable {
    var account: String? { get set }
}

extension WatchState: AccountState {}

/// <data folder>/<name>.json, mode 600, replaced atomically, one writer at a time (<name>.lock). One file per kind of state.
/// The Python watch's watch_state.json and watch_muted.json are never read or written.
struct AccountStore<State: AccountState> {
    let dir: URL
    let name: String
    let fresh: (String) -> State
    var file: URL { dir.appendingPathComponent("\(name).json") }
    var lockFile: URL { dir.appendingPathComponent("\(name).lock") }

    /// The file keeps every account's state side by side. An older file holds one state (with its account): it is read as that account's.
    private struct Accounts: Codable { var accounts: [String: State] }
    private static var unnamed: String { "" }

    /// A fresh state when the file is missing, unreadable, or has nothing for this account.
    func load(account: String) -> State {
        ((try? current(account: account, strict: false)) ?? nil)?.state ?? fresh(account)
    }

    /// A damaged file is an error here, never replaced.
    func read(account: String) throws -> State { try current(account: account, strict: true).state }

    /// Read, change and save under the lock. `strict`: a damaged file is an error instead of being replaced.
    func update<T>(account: String, strict: Bool = false, _ change: (inout State) throws -> T) throws -> T {
        try locked {
            if !strict { quarantineIfDamaged() }
            var (state, all) = try current(account: account, strict: strict)
            let result = try change(&state)
            all.accounts[Self.unnamed] = nil
            all.accounts[account] = state
            try write(all)
            return result
        }
    }

    private func current(account: String, strict: Bool) throws -> (state: State, all: Accounts) {
        let all = (strict ? try read() : (try? read()) ?? nil) ?? Accounts(accounts: [:])
        var state = all.accounts[account] ?? all.accounts[Self.unnamed] ?? fresh(account)
        state.account = account
        return (state, all)
    }

    /// A file that cannot be read is kept as <name>.damaged-<time>.json, so the next save does not destroy it.
    @discardableResult
    func quarantineIfDamaged() -> URL? {
        guard FileManager.default.fileExists(atPath: file.path), (try? read()) == nil else { return nil }
        return OwnerOnly.keepDamaged(file)
    }

    private func read() throws -> Accounts? {
        guard FileManager.default.fileExists(atPath: file.path) else { return nil }
        let data = try Data(contentsOf: file)
        do { return try JSONDecoder().decode(Accounts.self, from: data) } catch {
            if ((try? JSONSerialization.jsonObject(with: data)) as? [String: Any])?["accounts"] != nil { throw error }   // a damaged new-format file is not an old one
        }
        let old = try JSONDecoder().decode(State.self, from: data)
        return Accounts(accounts: [old.account ?? Self.unnamed: old])
    }

    private func write(_ state: Accounts) throws {
        let temp = dir.appendingPathComponent("\(name).json.tmp")
        unlink(temp.path)
        let fd = open(temp.path, O_WRONLY | O_CREAT | O_EXCL | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MailError("Could not save the data file.") }
        let bytes = Array(try JSONEncoder().encode(state))
        let written = Darwin.write(fd, bytes, bytes.count)
        close(fd)
        guard written == bytes.count, rename(temp.path, file.path) == 0 else {
            unlink(temp.path)
            throw MailError("Could not save the data file.")
        }
    }

    private func locked<T>(_ body: () throws -> T) throws -> T {
        OwnerOnly.folder(dir)
        let fd = open(lockFile.path, O_WRONLY | O_CREAT, 0o600)
        guard fd >= 0 else { throw MailError("Could not open the data lock.") }
        defer { close(fd) }
        var tries = 0
        while flock(fd, LOCK_EX | LOCK_NB) != 0 {
            tries += 1
            guard errno == EWOULDBLOCK, tries < 100 else { throw MailError("The data file is busy. Try again in a moment.") }
            usleep(100_000)
        }
        defer { flock(fd, LOCK_UN) }
        return try body()
    }
}

/// <data folder>/app_watch.json: what the alerts watch remembers.
typealias WatchStore = AccountStore<WatchState>

extension AccountStore where State == WatchState {
    init(dir: URL) { self.init(dir: dir, name: "app_watch", fresh: { WatchState(account: $0) }) }
}

/// While the Python watch (launchd) alerts for the default data folder, the app's own checks stay off: no doubles.
public enum PythonWatch {
    public static func isActive(env: [String: String] = ProcessInfo.processInfo.environment,
                                plistExists: () -> Bool = { FileManager.default.fileExists(atPath: NSHomeDirectory() + "/Library/LaunchAgents/com.sabai.watch.plist") }) -> Bool {
        (env["UA_DATA_DIR"] ?? "").isEmpty && plistExists()
    }
}
