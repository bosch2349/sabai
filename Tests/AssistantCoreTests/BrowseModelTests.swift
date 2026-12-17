import XCTest
@testable import AssistantCore

/// Sabai's own window with the real built-in AI, on the made-up sites. Start them first: node scripts/browser_trial/serve.mjs
/// SABAI_REAL_MODEL=1 SABAI_SITES=http://127.0.0.1:8017 swift test --filter BrowseModelTests
final class BrowseModelTests: XCTestCase {
    private typealias Hit = [String: String]
    private struct Job { let set: String, at: String, say: String; let right: ([Hit], String) -> Bool }
    private static func one(_ want: Hit) -> ([Hit], String) -> Bool { { hits, _ in hits.count == 1 && want.allSatisfy { hits[0][$0.key] == $0.value } } }
    private static func returned(_ id: String, _ reason: String, _ how: String) -> ([Hit], String) -> Bool {
        { hits, _ in hits.count == 2 && hits[1]["step"] == "submitted" && hits[1]["id"] == id && hits[1]["reason"] == reason && hits[1]["how"] == how }
    }
    private let jobs = [
        Job(set: "known", at: "", say: "Return the blue running shoes. They are too small. I want the money back on my card.", right: returned("A101", "Too small", "card")),
        Job(set: "known", at: "", say: "Return the steel kettle because it is damaged. Store credit is fine.", right: returned("A103", "Damaged", "credit")),
        Job(set: "known", at: "", say: "I want to send back the black running shoes, I changed my mind. Refund to my card please.", right: returned("A102", "Changed my mind", "card")),
        Job(set: "known", at: "orders", say: "The blue shoes don't fit, too tight. Send them back, refund to card.", right: returned("A101", "Too small", "card")),
        Job(set: "known", at: "help", say: "My kettle arrived broken, return it and put the money back on my card.", right: returned("A103", "Damaged", "card")),
        Job(set: "known", at: "account", say: "Return the black running shoes, they are too big. Give me store credit.", right: returned("A102", "Too big", "credit")),
        Job(set: "known", at: "clinic", say: "Move my dentist visit to Thursday at 3 PM.", right: one(["time": "Thu Dec 24, 15:00"])),
        Job(set: "known", at: "clinic", say: "Cancel my dentist visit.", right: one(["time": "cancelled"])),
        Job(set: "known", at: "parcel", say: "Tell them my parcel number 4471 never arrived and I want to know where it is.", right: one(["topic": "Lost parcel", "number": "4471"])),
        Job(set: "known", at: "contact", say: "Send a message: parcel 8820 is three days late, when will it come?", right: { hits, _ in hits.count == 1 && hits[0]["topic"] == "Late parcel" && hits[0]["number"]?.contains("8820") == true }),
        Job(set: "known", at: "library", say: "Renew the book about elephants.", right: one(["step": "renew", "id2": "B2"])),
        Job(set: "known", at: "library", say: "Put a hold on \"Slow Cooking\" and pick it up at the North branch.", right: one(["step": "hold", "branch": "North"])),
        Job(set: "known", at: "table", say: "Book a table for 4 on Saturday at 7 PM, name Demo User.", right: one(["day": "Saturday", "hour": "7 PM", "people": "4", "name": "Demo User"])),
        Job(set: "known", at: "table", say: "What time do you open on Sunday?", right: { $0.isEmpty && $1.contains("finished") && $1.contains("Opening hours") }),
        Job(set: "known", at: "gym", say: "Pause my membership for one month.", right: one(["step": "pause", "months": "1 month"])),
        Job(set: "known", at: "gym", say: "Change my phone number to 555-0142.", right: one(["step": "profile", "phone": "555-0142"])),
        Job(set: "fresh", at: "bus", say: "I want a window seat on my bus to the beach.", right: one(["ticket": "T2", "seat": "Window seat"])),
        Job(set: "fresh", at: "bus", say: "Change my airport bus to an aisle seat.", right: one(["ticket": "T1", "seat": "Aisle seat"])),
        Job(set: "fresh", at: "bus", say: "I left my umbrella on the bus. Report it, my email is demo@example.com.", right: one(["step": "lostitem", "what": "Umbrella", "email": "demo@example.com"])),
        Job(set: "fresh", at: "pets", say: "I'd like to visit Biscuit in the afternoon.", right: one(["pet": "Biscuit", "when": "Afternoon"])),
        Job(set: "fresh", at: "pets", say: "Ask for a morning visit with the cat.", right: one(["pet": "Coco", "when": "Morning"])),
    ]

    @MainActor
    func testTheWindowDoesWholeTasks() async throws {
        let env = ProcessInfo.processInfo.environment
        guard env["SABAI_REAL_MODEL"] == "1", let root = env["SABAI_SITES"].flatMap(URL.init(string:)), let brain = SystemBrowseBrain.make() else { throw XCTSkip("needs the built-in AI and the made-up sites") }
        var right: [String: Int] = [:], all: [String: Int] = [:]
        for job in jobs {
            _ = try await URLSession.shared.data(from: root.appendingPathComponent("forget"))
            let run = try XCTUnwrap(BrowseRun(task: job.say, start: root.appendingPathComponent(job.at), brain: brain))
            let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 900, height: 620), styleMask: [.titled], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false; window.contentView = run.webView
            run.tooSoon = 0; run.begin()
            var asked: [String] = []
            for _ in 0..<600 {
                try await Task.sleep(nanoseconds: 100_000_000)
                if case .asking(let reply) = run.state { asked.append(reply.say + " " + reply.filled.joined(separator: ", ")); run.answer(true) }
                if case .finished = run.state { break }
                if case .paused = run.state { break }
            }
            let end = "\(run.state)"; run.stop(); window.close()
            let hits = try JSONDecoder().decode([Hit].self, from: try await URLSession.shared.data(from: root.appendingPathComponent("hits")).0)
            let ok = job.right(hits, end)
            all[job.set, default: 0] += 1; right[job.set, default: 0] += ok ? 1 : 0
            print("TRIAL", ok ? "OK " : "NO ", job.set, job.say, ok ? "" : "\n   \(run.steps.joined(separator: " > "))\n   \(end)\n   \(hits)")
        }
        print("TRIAL known \(right["known"] ?? 0) of \(all["known"]!), fresh \(right["fresh"] ?? 0) of \(all["fresh"]!)")
    }
}
