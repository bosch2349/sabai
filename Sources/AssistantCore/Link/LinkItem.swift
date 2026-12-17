import Foundation

/// One thing shared between the Mac and the phone through the user's own iCloud.
public struct LinkItem: Equatable, Identifiable, Sendable {
    public enum Kind: String, Sendable { case news, approval, question }
    /// news: done. approval: waiting → approved or declined → running → done or failed. question: waiting → running → done or failed.
    public enum State: String, Sendable { case waiting, approved, declined, running, done, failed }

    public let id: String
    public let kind: Kind
    public var title: String
    public var body: String      // news detail, draft text, or the question
    public var effect: String    // what Approve will do, in plain words
    public var state: State
    public var result = ""       // the answer, or what happened
    public let created: Date
    public let expires: Date

    public init(id: String = UUID().uuidString, kind: Kind, title: String, body: String, effect: String = "",
                state: State? = nil, created: Date = Date(), lasts: TimeInterval = 24 * 3600) {
        self.id = id; self.kind = kind; self.title = title; self.body = body; self.effect = effect
        self.state = state ?? (kind == .news ? .done : .waiting)
        self.created = created; expires = created.addingTimeInterval(lasts)
    }

    init(id: String, kind: Kind, title: String, body: String, effect: String, state: State, result: String, created: Date, expires: Date) {
        self.id = id; self.kind = kind; self.title = title; self.body = body; self.effect = effect
        self.state = state; self.result = result; self.created = created; self.expires = expires
    }

    public func expired(_ now: Date = Date()) -> Bool { now >= expires }

    /// The phone's answer. Nil when there is nothing left to decide.
    public func decided(approve: Bool, now: Date = Date()) -> LinkItem? {
        guard kind == .approval, state == .waiting, !expired(now) else { return nil }
        return with(approve ? .approved : .declined)
    }

    /// The Mac takes the item before doing anything. Nil when it must not run.
    public func claimed(now: Date = Date()) -> LinkItem? {
        guard !expired(now), (kind == .approval && state == .approved) || (kind == .question && state == .waiting) else { return nil }
        return with(.running)
    }

    func with(_ state: State, result: String? = nil) -> LinkItem {
        var copy = self; copy.state = state; copy.result = result ?? self.result; return copy
    }
}

/// The storage does not exist: the link is off.
public struct LinkIsOff: Error {}

/// The storage exists only while the link is on. Until `prepare`, and after `removeAll`, everything else throws `LinkIsOff`.
public protocol LinkStore: Sendable {
    /// Only the Mac calls this, after the user agreed. Safe to call every time.
    func prepare() async throws
    /// Deletes the storage with everything in it.
    func removeAll() async throws
    func all() async throws -> [LinkItem]
    func add(_ item: LinkItem) async throws
    /// Saves `new` only if the stored item is still exactly `old`. False: someone changed it first, so nothing was saved.
    func replace(_ old: LinkItem, with new: LinkItem) async throws -> Bool
    func remove(_ ids: [String]) async throws
}

public extension LinkStore {
    /// Deletes what is older than a day. The Mac and the phone both do it, so it happens when either is next open.
    func sweep(now: Date = Date()) async throws {
        let old = try await all().filter { $0.expired(now) }.map(\.id)
        if !old.isEmpty { try await remove(old) }
    }
}

/// The Mac's side. Each item runs at most once: it is claimed in the store first, and an item found half done is never run again.
public struct LinkWorker: Sendable {
    public typealias Handler = @Sendable (LinkItem) async throws -> String
    let store: LinkStore
    let handle: Handler

    public init(store: LinkStore, handle: @escaping Handler) { self.store = store; self.handle = handle }

    /// Once at start, before the first `step`. ponytail: assumes one Mac; add an owner field when two Macs share an account.
    public func recover() async throws {
        for item in try await store.all() where item.state == .running {
            _ = try await store.replace(item, with: item.with(.failed, result: "I'm not sure this finished. Please check on your Mac."))
        }
    }

    /// Returns the items it ran.
    @discardableResult
    public func step(now: @Sendable () -> Date = { Date() }) async throws -> [LinkItem] {
        var ran: [LinkItem] = []
        for item in try await store.all().sorted(by: { $0.created < $1.created }) {
            guard let claim = item.claimed(now: now()), try await store.replace(item, with: claim) else { continue }
            let finished: LinkItem
            do { finished = claim.with(.done, result: try await handle(claim)) }
            catch { finished = claim.with(.failed, result: "That did not work. Nothing was retried.") }
            _ = try await store.replace(claim, with: finished)
            ran.append(finished)
        }
        return ran
    }
}

/// For tests and the simulator.
public actor MemoryLinkStore: LinkStore {
    private var items: [String: LinkItem]?
    public init(_ items: [LinkItem]? = []) { self.items = items.map { Dictionary(uniqueKeysWithValues: $0.map { ($0.id, $0) }) } }
    public func prepare() { items = items ?? [:] }
    public func removeAll() { items = nil }
    public func all() throws -> [LinkItem] { Array(try open().values) }
    public func add(_ item: LinkItem) throws { _ = try open(); items?[item.id] = item }
    public func replace(_ old: LinkItem, with new: LinkItem) throws -> Bool {
        guard try open()[old.id] == old else { return false }
        items?[old.id] = new; return true
    }
    public func remove(_ ids: [String]) throws { _ = try open(); ids.forEach { items?[$0] = nil } }
    private func open() throws -> [String: LinkItem] { guard let items else { throw LinkIsOff() }; return items }
}
