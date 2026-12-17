import Foundation

// Connection test only, with sample data: SabaiLinkTest post | work <seconds> | list | approve <id> | clear | off
let store = CloudLinkStore()
let stamp = DateFormatter(); stamp.dateFormat = "HH:mm:ss.SSS"
func say(_ text: String) { print("\(stamp.string(from: Date())) \(text)"); fflush(stdout) }

func post() async throws {
    let samples = [LinkItem(kind: .news, title: "StreamBox trial ends in 2 days", body: "After that it renews at the regular price."),
                   LinkItem(kind: .approval, title: "Reply to Mina", body: "Hi Mina, Friday works for me. Does 7 PM at the Thai place sound good?",
                            effect: "Sample only. Nothing is saved.")]
    for item in samples { try await store.add(item); say("posted \(item.kind.rawValue) \(item.id)") }
}

func work(_ seconds: Double) async throws {
    let worker = LinkWorker(store: store) { item in
        say("running \(item.kind.rawValue) \(item.id)")
        return item.kind == .question ? "Your Mac got your question: \(item.body)" : "Your Mac got your approval. This was a sample."
    }
    try await worker.recover()
    say("working")
    let end = Date().addingTimeInterval(seconds)
    while Date() < end {
        do { for item in try await worker.step() { say("finished \(item.id) \(item.state.rawValue)") } } catch { say("retry: \(error.localizedDescription)") }
        try await Task.sleep(nanoseconds: 3_000_000_000)
    }
}

let arguments = CommandLine.arguments
do {
    guard await CloudLinkStore.signedIn() else { say("This Mac is not signed in to iCloud."); exit(1) }
    if arguments.last == "off" {
        try await store.removeAll(); try await store.removeAll()
        do { _ = try await store.all(); say("still there") } catch is LinkIsOff { say("gone, and the app can tell") }
        exit(0)
    }
    try await store.prepare()
    switch arguments.dropFirst().first {
    case "post": try await post()
    case "work": try await work(Double(arguments.dropFirst(2).first ?? "") ?? 60)
    case "approve":
        guard let item = try await store.all().first(where: { $0.id == arguments.last }), let yes = item.decided(approve: true) else { say("nothing to approve"); exit(1) }
        say("approve saved: \(try await store.replace(item, with: yes))")
        say("stale second answer saved: \(try await store.replace(item, with: item.decided(approve: false)!))")
    case "clear": try await store.remove(store.all().map(\.id)); say("cleared")
    default: for item in try await store.all() { say("\(item.kind.rawValue) \(item.id) \(item.state.rawValue) \(item.result)") }
    }
} catch { say("error: \(error)"); exit(1) }
