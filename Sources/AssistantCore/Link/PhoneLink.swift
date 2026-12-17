#if os(macOS)
import Combine
import Foundation

/// The Mac's side of the iPhone link: off until the user agrees, and nothing stays in iCloud after it is turned off.
@MainActor
public final class PhoneLink: ObservableObject {
    public enum State: Equatable { case off, turningOn, on, turningOff }
    /// Raise it when what goes to iCloud changes: the link is then off until the user agrees again.
    static let terms = 1
    static let unreachable = "I can't reach iCloud right now. Check that you are signed in and online."

    @Published public private(set) var state = State.off
    @Published public private(set) var count = 0   // items in iCloud now
    @Published public private(set) var notice: String?
    /// Something may still be in iCloud although the link is off. Kept on disk, so a restart goes on deleting.
    @Published public private(set) var leftovers: Bool { didSet { defaults.set(leftovers, forKey: "phoneLinkLeftovers") } }

    private let store: LinkStore?
    private let defaults: UserDefaults
    private let signedIn: () async -> Bool
    private let first: () -> [LinkItem]
    private let worker: LinkWorker?
    private let pause: UInt64
    private var loop: Task<Void, Never>?

    /// Without a store there is no link in this app, and no settings tab for it.
    public var available: Bool { store != nil }

    public init(store: LinkStore?, defaults: UserDefaults, pause: Double = 3, signedIn: @escaping () async -> Bool = { true },
                first: @escaping () -> [LinkItem] = { [] }, handle: @escaping LinkWorker.Handler) {
        self.store = store; self.defaults = defaults; self.signedIn = signedIn; self.first = first
        self.pause = UInt64(pause * 1_000_000_000)
        worker = store.map { LinkWorker(store: $0, handle: handle) }
        leftovers = defaults.bool(forKey: "phoneLinkLeftovers")
    }

    private var agreed: Bool {
        get { defaults.integer(forKey: "phoneLinkTerms") == Self.terms }
        set { defaults.set(newValue ? Self.terms : 0, forKey: "phoneLinkTerms") }
    }

    /// At launch. An agreement to older terms ends here: what it left in iCloud is deleted.
    public func start() async {
        guard store != nil, state == .off else { return }
        if agreed, !leftovers {
            state = .on
            do { try await worker?.recover() } catch { report(error) }
        } else if defaults.integer(forKey: "phoneLinkTerms") != 0 { agreed = false; leftovers = true }
        if state == .on || leftovers { run() }
    }

    /// The user agreed on the screen that says what goes to iCloud.
    public func turnOn() async {
        guard let store, state == .off else { return }
        state = .turningOn; notice = nil
        guard await signedIn() else { return refuse("This Mac is not signed in to iCloud. Sign in under System Settings, then try again.") }
        do {
            if leftovers { try await store.removeAll() }
            leftovers = true   // until the agreement is saved: a crash in between must not leave anything behind
            try await store.prepare()
            for item in first() where state == .turningOn { try await store.add(item) }
            guard state == .turningOn else { return await clear() }   // turned off meanwhile
            agreed = true; leftovers = false; state = .on
            await cycle(); run()
        } catch { if state == .turningOn { refuse(Self.unreachable) }; run() }
    }

    private func refuse(_ why: String) { notice = why; state = .off }

    /// Stops first, then deletes everything. What cannot be deleted now is tried again until it is gone.
    public func turnOff(because why: String? = nil) async {
        guard state == .on || state == .turningOn else { return }
        agreed = false; leftovers = true; state = .turningOff; notice = why
        loop?.cancel()
        await clear()
        state = .off
        if leftovers { run() }
    }

    private func clear() async {
        do { try await store?.removeAll(); leftovers = false; count = 0 } catch {}
    }

    private func run() {
        loop?.cancel()
        loop = Task { [weak self] in
            while !Task.isCancelled, let self, self.state == .on || self.leftovers {
                try? await Task.sleep(nanoseconds: self.pause)
                if !Task.isCancelled { await self.cycle() }
            }
        }
    }

    /// Deletes what is older than a day, then does what the phone asked.
    func cycle(now: @escaping @Sendable () -> Date = { Date() }) async {
        guard let store, let worker else { return }
        guard state == .on else { if state == .off, leftovers { await clear() }; return }
        do {
            try await store.sweep(now: now())
            try await worker.step(now: now)
            let left = try await store.all().count
            if state == .on { count = left; notice = nil }
        } catch { report(error) }
    }

    private func report(_ error: Error) {
        guard state == .on else { return }
        guard error is LinkIsOff else { return notice = Self.unreachable }
        agreed = false; state = .off; count = 0   // deleted in iCloud settings, or turned off on another Mac
        notice = "The iPhone link was turned off, because its storage in iCloud is gone."
    }
}
#endif
