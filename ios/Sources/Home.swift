import Foundation

/// What the screen shows. Everything comes from the link; the phone itself never reads mail.
@MainActor
final class Home: ObservableObject {
    @Published private(set) var items: [LinkItem] = []
    @Published private(set) var problem: String?
    let store: LinkStore
    /// The Mac makes the storage when the user turns the link on there, and deletes it when they turn it off.
    @Published private(set) var linked = false

    init(store: LinkStore) { self.store = store }

    var news: [LinkItem] { items.filter { $0.kind == .news && !$0.expired() } }
    var approvals: [LinkItem] { items.filter { $0.kind == .approval && ($0.state != .waiting || !$0.expired()) } }
    var questions: [LinkItem] { items.filter { $0.kind == .question } }

    func refresh() async {
        do {
            try await store.sweep()
            items = try await store.all().sorted { $0.created < $1.created }
            problem = nil; linked = true
        } catch is LinkIsOff { items = []; problem = nil; linked = false } catch { if !(error is CancellationError) { problem = "I can't reach iCloud right now. Check that you are signed in and online." } }
    }

    func decide(_ item: LinkItem, approve: Bool) async {
        guard let decided = item.decided(approve: approve) else { return await refresh() }
        do {
            let saved = try await store.replace(item, with: decided)
            await refresh()
            if !saved { problem = "This was already answered somewhere else." }
        } catch { problem = "Your answer was not saved. Try again." }
    }

    /// False: not sent, so the text stays in the box.
    func ask(_ text: String) async -> Bool {
        do { try await store.add(LinkItem(kind: .question, title: "Question", body: text)) }
        catch { problem = "Your question was not sent. Try again."; return false }
        await refresh()
        return true
    }
}
