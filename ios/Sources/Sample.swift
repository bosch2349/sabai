#if targetEnvironment(simulator)
import Foundation

/// The simulator has no iCloud account, so it gets sample items and a pretend Mac running the real worker.
enum Sample {
    static let store = MemoryLinkStore([
        LinkItem(kind: .news, title: "StreamBox trial ends in 2 days", body: "After that it renews at the regular price.", created: Date(timeIntervalSinceNow: -4)),
        LinkItem(kind: .news, title: "Mina is waiting for your answer", body: "The mail asks about plans this week.", created: Date(timeIntervalSinceNow: -3)),
        LinkItem(kind: .approval, title: "Reply to Mina", body: "Hi Mina, Friday works for me. Does 7 PM at the Thai place sound good?",
                 effect: "Saves to your Gmail drafts. It is not sent.", created: Date(timeIntervalSinceNow: -2)),
        LinkItem(kind: .approval, title: "Dinner with Mina", body: "Friday, 7:00 PM to 8:30 PM",
                 effect: "Adds to your calendar. Nobody is invited.", created: Date(timeIntervalSinceNow: -1)),
    ])

    static func runPretendMac() async {
        let worker = LinkWorker(store: store) { item in
            guard item.kind == .question else { return "Done. This was a sample, nothing was saved." }
            return item.body.lowercased().contains("subscri")
                ? "You have 2 monthly subscriptions: CloudNote for $9.99 and FitBuddy for $14.99. That is $24.98 a month."
                : "This is a sample, so I can only answer about subscriptions for now."
        }
        while !Task.isCancelled { _ = try? await worker.step(); try? await Task.sleep(nanoseconds: 1_500_000_000) }
    }
}
#endif
