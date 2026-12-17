import SQLite3
import XCTest
@testable import AssistantCore

private var utc: Calendar { var c = Calendar(identifier: .gregorian); c.timeZone = TimeZone(identifier: "UTC")!; return c }
private func at(_ d: Int, _ hour: Int = 9, month: Int = 12) -> Date { utc.date(from: DateComponents(year: 2026, month: month, day: d, hour: hour))! }

private final class TaskBackend: MailBackend {
    let isDemo = false
    var saved: String? = "me@example.com"
    var hits: [MailHit] = []
    var items: [MailItem] = []
    var searchError: Error?
    var delay: UInt64 = 0
    var queries: [String] = []
    var scanError: Error?
    var scans = 0
    func account() -> String? { saved }
    func connect() async throws -> String { "me@example.com" }
    func scan(progress: @escaping @Sendable (String) -> Void) async throws -> [MailItem] {
        scans += 1
        if let scanError, scans > 1 { throw scanError }
        return items
    }
    func search(_ query: String) async throws -> [MailHit] {
        if query == Moving.query { return [] }   // Sabai's own look for a move after each scan; these tests count the tasks' searches
        queries.append(query)
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        if let searchError { throw searchError }
        return hits
    }
}

private final class TaskEngine: MailChatEngine {
    let tools: MailChatTools
    var heard: [String] = []
    var delay: UInt64 = 0
    init(_ tools: MailChatTools) { self.tools = tools }
    func reply(to text: String) async throws -> String {
        heard.append(text)
        if delay > 0 { try await Task.sleep(nanoseconds: delay) }
        _ = try await tools.search(text)
        return "Mina asks if you are free."
    }
}

private final class TaskNotifier: AlertNotifier {
    var available = true
    var posts: [(text: String, task: String?)] = []
    func requestPermission() async -> Bool { true }
    func post(_ text: String) async { posts.append((text, nil)) }
    func post(_ text: String, taskID: String) async { posts.append((text, taskID)) }
}

private func hit(_ day: Int, _ hour: Int = 8, sender: String = "Mina") -> MailHit {
    MailHit(sender: sender, address: "\(sender.lowercased())@example.com", date: at(day, hour), subject: "Secret subject", snippet: "Secret snippet")
}

@MainActor
final class TaskTests: XCTestCase {
    var dir: URL!
    var clock = at(8, 9)
    fileprivate let backend = TaskBackend()
    fileprivate let notifier = TaskNotifier()
    fileprivate var engines: [TaskEngine] = []
    var defaults: UserDefaults!

    override func setUp() {
        dir = FileManager.default.temporaryDirectory.appendingPathComponent("tasks-\(UUID().uuidString)")
        defaults = UserDefaults(suiteName: "tasks-\(UUID().uuidString)")
        backend.hits = [hit(7)]
    }
    override func tearDown() { try? FileManager.default.removeItem(at: dir) }

    private func model(watchOff: Bool = false, backend: TaskBackend? = nil, saved: Bool = true) -> MailViewModel {
        MailViewModel(backend: backend ?? self.backend, now: { self.clock }, watch: saved ? MailWatch(dataDir: dir, calendar: utc) : nil, notifier: notifier,
                      defaults: defaults, watchOff: watchOff, calendar: utc, makeEngine: { tools in let e = TaskEngine(tools); self.engines.append(e); return e })
    }

    private func until(_ done: @escaping () -> Bool) async {
        for _ in 0..<300 where !done() { try? await Task.sleep(nanoseconds: 10_000_000) }
    }

    private func ready(_ vm: MailViewModel) async {
        vm.start()
        await until { vm.phase == .ready && !vm.scanning }
        try? await Task.sleep(nanoseconds: 30_000_000)
    }

    private func mina(_ vm: MailViewModel) async {
        vm.ask(.sender("Mina", address: "mina@example.com"))
        await until { !vm.replying }
    }

    /// A task made through the offer, its first check done.
    private func keepMina(_ vm: MailViewModel, _ schedule: TaskSchedule = .daily) async -> MailTask {
        await mina(vm); await mina(vm)
        vm.keepOffered(when: schedule)
        return vm.tasks[0]
    }

    private func tasksFile() -> URL { dir.appendingPathComponent("tasks.json") }

    // MARK: checking back

    private func returned(_ vm: MailViewModel, days: Int = 7) {
        vm.websiteFinished(WebTask(task: "Return the blue shoes", start: URL(string: "https://www.stride.com/")!, name: "Stride"), said: "Done.", sentAt: clock)
        vm.keep(vm.checkBacks[0], in: days)
    }

    func testCheckBackIsOfferedOnlyAfterSomethingWasSentAndKeptOnlyOnYes() async {
        let vm = model()
        await ready(vm)
        let place = WebTask(task: "Return the blue shoes", start: URL(string: "https://stride.com/")!, name: "Stride")
        vm.websiteFinished(place, said: "Open until 5 PM.")
        XCTAssertEqual(vm.checkBacks, [])
        vm.websiteFinished(place, said: "Done.", sentAt: clock)
        XCTAssertEqual(vm.checkBacks.last?.days, 7)
        XCTAssertEqual(vm.tasks, [])
        vm.decline(vm.checkBacks[0])
        XCTAssertEqual(vm.checkBacks, [])
        XCTAssertEqual(vm.tasks, [])
    }

    func testItChecksOnceOnTheDayAndSaysSoEvenWhenNothingCame() async {
        let vm = model()
        await ready(vm)
        vm.alertsOn = true
        returned(vm)
        XCTAssertEqual(vm.tasks.first?.when(utc), "On Dec 15")
        clock = at(15, 8)
        vm.runDueTasks()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(backend.queries, [])
        clock = at(15, 9)
        vm.runDueTasks()
        await until { self.notifier.posts.count == 1 }
        XCTAssertEqual(backend.queries, ["from:stride.com"])
        XCTAssertEqual(notifier.posts.first?.text, "I checked back as you asked: no new mail.")   // nothing of the user's words
        XCTAssertEqual(notifier.posts.first?.task, vm.tasks[0].id)
        let said = vm.entries.last?.text ?? ""
        XCTAssertTrue(said.contains("“Return the blue shoes”") && said.contains("Nothing new from stride.com since Dec 8.") && said.contains("your bank or card"), said)
        XCTAssertTrue(vm.tasks[0].review)
        XCTAssertEqual(vm.tasks[0].when(utc), "Checked Dec 15")
        clock = at(20, 9)
        vm.runDueTasks()
        try? await Task.sleep(nanoseconds: 100_000_000)
        XCTAssertEqual(backend.queries.count, 1)
    }

    func testAMissedDayIsDoneLaterAfterARestartButNotAtNight() async {
        let first = model()
        await ready(first)
        returned(first)
        backend.hits = [hit(10, sender: "Stride"), hit(7, sender: "Stride")]
        clock = at(20, 23)
        let vm = model()
        await ready(vm)
        XCTAssertEqual(backend.queries, [])
        clock = at(21, 10)
        vm.runDueTasks()
        await until { vm.tasks[0].review }
        XCTAssertTrue(vm.entries.last?.text.contains("1 new mail from stride.com since Dec 8.") == true, vm.entries.last?.text ?? "")
        XCTAssertEqual(vm.entries.last?.hits.count, 1)   // the mail from before is not shown as news
    }

    func testLookingEarlierDoesNotUseUpTheDay() async {
        let vm = model()
        await ready(vm)
        returned(vm)
        let id = vm.tasks[0].id
        clock = at(10, 9)
        await vm.runTask(id, .manual)
        XCTAssertTrue(vm.thread(for: id)?.entries.last?.text.hasPrefix("I check this again on Dec 15.") == true)
        XCTAssertTrue(vm.tasks[0].isDue(now: at(15, 9), utc))
        await vm.runTask(id, .scheduled)
        vm.checkAgain(id, in: 14)
        XCTAssertEqual(vm.tasks[0].when(utc), "On Dec 24")
        XCTAssertTrue(vm.tasks[0].isDue(now: at(24, 9), utc))
    }

    func testAFailedCheckIsTriedAgain() async {
        let vm = model()
        await ready(vm)
        returned(vm)
        backend.searchError = MailError("offline")
        clock = at(15, 9)
        await vm.runTask(vm.tasks[0].id, .scheduled)
        XCTAssertTrue(vm.tasks[0].isDue(now: clock, utc))
    }

    func testACancelledServiceIsLookedForByItsOwnDomainOnly() async {
        let vm = model()
        await ready(vm)
        func asked(_ name: String, _ sender: String) -> String? {
            vm.cancelFinished(CancelRequest(name: name, start: URL(string: "https://x.com/")!, mails: [MailItem(category: "subscription", date: Date(), sender: sender, name: name, subject: "", amount: nil, snippet: "", link: nil)]), said: "Cancelled")
            return vm.checkBacks.last?.subject.query
        }
        XCTAssertEqual(asked("CloudNote", "billing@mail.cloudnote.com"), "from:cloudnote.com")
        XCTAssertEqual(asked("CloudNote", "receipts@stripe.com"), "from:receipts@stripe.com")
        XCTAssertEqual(vm.checkBacks.last?.days, 30)
    }

    func testASecretInTheWordsIsNotSaved() async {
        let vm = model()
        await ready(vm)
        vm.websiteFinished(WebTask(task: "Return the shoes, my password is hunter2", start: URL(string: "https://stride.com/")!, name: "Stride"), said: "Done.", sentAt: clock)
        XCTAssertEqual(vm.checkBacks.last?.title, "stride.com")
        XCTAssertEqual(MailViewModel.short("Return the blue shoes. They are too small."), "Return the blue shoes")
        XCTAssertEqual(MailViewModel.short("Return the blue shoes at stride.com"), "Return the blue shoes at stride.com")
        XCTAssertEqual(MailViewModel.short(String(repeating: "shoes ", count: 20)), "shoes shoes shoes shoes shoes shoes shoes shoes shoes…")
    }

    // MARK: picking by number

    private func twoSubscriptions(_ prepare: (MailViewModel) -> Void = { _ in }) async -> MailViewModel {
        func item(_ name: String, _ month: Int) -> MailItem {
            MailItem(category: "subscription", date: at(3, month: month), sender: "billing@\(name.lowercased()).com", name: name, subject: "Your receipt", amount: "$9.99", snippet: "")
        }
        backend.items = [item("CloudNote", 11), item("CloudNote", 12), item("FitBuddy", 11), item("FitBuddy", 12)]
        let vm = model()
        prepare(vm)
        await ready(vm)
        return vm
    }

    private func listed(_ vm: MailViewModel) -> [MailItem] { if case .items(let items)? = vm.entries.last?.attachments.first { return items }; return [] }

    func testANumberUnderWhichOneShallICancelCancelsThatOne() async {
        let vm = await twoSubscriptions()
        vm.send("Cancel a subscription")
        let list = listed(vm)
        XCTAssertEqual(list.count, 2)
        XCTAssertNil(vm.cancelling)
        vm.send("3")
        XCTAssertNil(vm.cancelling)
        XCTAssertEqual(vm.entries.last?.text, "Please pick a number from 1 to 2.")
        vm.send("2")
        XCTAssertEqual(vm.cancelling?.name, list[1].name)
        vm.pick(list[0], cancels: true)   // a second click on the list that is no longer the last thing said
        XCTAssertEqual(vm.cancelling?.name, list[1].name)
    }

    func testANumberUnderAPlainListOrLaterOnlyShows() async {
        let vm = await twoSubscriptions()
        vm.ask(.subscriptions)
        let list = listed(vm)
        vm.send("1")
        XCTAssertNil(vm.cancelling)
        XCTAssertEqual(listed(vm), [list[0]])
        vm.send("Cancel a subscription")
        vm.send("What are you?")
        await until { !vm.replying }
        vm.send("1")   // the question about cancelling is no longer the last thing said
        XCTAssertNil(vm.cancelling)
    }

    // MARK: subscriptions the user hardly uses

    func testHardlyUsedAsksFirstThenNamesOnlyTheQuietOnes() async {
        let vm = await twoSubscriptions()
        let looks = Looks()
        vm.lookUp = { targets, _ in
            looks.targets += targets
            return .init(use: [targets[0].key: .recent, targets[1].key: .quiet(nil)], places: ["Chrome"])
        }
        vm.send("Which subscriptions do I never use?")
        XCTAssertTrue(vm.asksLastOpened)
        vm.allowLastOpened(false)
        XCTAssertEqual(looks.targets, [])
        vm.showUnused("Which do I hardly use?")
        vm.send("yes")
        XCTAssertEqual(looks.targets, [])   // only the button counts
        await until { !vm.replying }
        vm.allowLastOpened(true)
        await until { !vm.replying }
        XCTAssertEqual(looks.targets.count, 2)
        XCTAssertEqual(looks.targets.compactMap(\.site).sorted(), ["cloudnote.com", "fitbuddy.com"])
        XCTAssertEqual(listed(vm).map(\.subscriptionKey), [looks.targets[1].key])
        XCTAssertNil(vm.cancelling)
        XCTAssertTrue(vm.cancelLine(listed(vm)[0]).hasSuffix(".com, no visit in 30 days"))
        vm.showUnused("Which do I hardly use?")
        await until { !vm.replying }
        XCTAssertFalse(vm.asksLastOpened)
        XCTAssertEqual(looks.targets.count, 4)
    }

    func testSabaiBringsItUpByItselfOnceAMonth() async {
        func start(_ use: LastOpened.Use) async -> MailViewModel {
            let vm = await twoSubscriptions { $0.lookUp = { targets, _ in .init(use: [targets[0].key: use], places: ["Chrome"]) } }
            await until { !vm.replying }
            return vm
        }
        let first = await start(.quiet(nil))
        XCTAssertTrue(first.asksLastOpened)
        XCTAssertTrue(first.entries.isEmpty)
        first.allowLastOpened(false)
        let declined = await start(.quiet(nil))
        XCTAssertFalse(declined.asksLastOpened)   // "No" is not asked again
        XCTAssertTrue(declined.entries.isEmpty)
        defaults.set(true, forKey: MailViewModel.lastOpenedKey)
        let used = await start(.recent)
        XCTAssertTrue(used.entries.isEmpty)   // nothing to say
        let told = await start(.quiet(nil))
        XCTAssertEqual(told.entries.count, 1)
        XCTAssertNil(told.cancelling)
        XCTAssertTrue(told.entries[0].text.contains("I looked at Chrome and your Mac apps"))
        let news = model()   // the morning news came first: it still asks
        news.entries = [ChatEntry(role: .assistant, text: "Good morning.")]
        XCTAssertFalse(news.userSpoke)
        let again = await start(.quiet(nil))
        XCTAssertTrue(again.entries.isEmpty)
    }

    private final class Looks: @unchecked Sendable { var targets: [LastOpened.Target] = [] }

    /// A made-up browser history; the user's own is never opened by a test.
    private func history(_ rows: [(String, Double)], now: Date) throws -> URL {
        let support = dir.appendingPathComponent(UUID().uuidString), folder = support.appendingPathComponent("Google/Chrome/Default")
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        var db: OpaquePointer?
        sqlite3_open(folder.appendingPathComponent("History").path, &db)
        sqlite3_exec(db, "CREATE TABLE urls (url TEXT, last_visit_time INTEGER)", nil, nil, nil)
        for (url, days) in rows {
            let time = Int64((now.timeIntervalSince1970 - days * 86400 + 11_644_473_600) * 1_000_000)
            sqlite3_exec(db, "INSERT INTO urls VALUES ('\(url)', \(time))", nil, nil, nil)
        }
        sqlite3_close(db)
        return support
    }

    func testTheLastVisitIsReadPerSite() throws {
        let now = at(8)
        let support = try history([("https://www.netflix.com/browse", 45), ("https://netflix.com/", 60), ("https://hulu.com/x", 2), ("https://notnetflix.com/", 1),
                                   ("https://a.com/?u=https://netflix.com/", 1), ("https://old.com/", 89)], now: now)
        let found = LastOpened(support: support, apps: []).look([("n", "Netflix", "netflix.com"), ("h", "Hulu", "hulu.com"), ("g", "Gym", "gym.com"), ("x", "Shop", nil)]
            .map { .init(key: $0.0, name: $0.1, site: $0.2) }, now: now)
        XCTAssertEqual(found.places, ["Chrome"])
        XCTAssertEqual(found.use["h"], .recent)
        XCTAssertEqual(found.use["g"], .quiet(nil))
        XCTAssertNil(found.use["x"])
        guard case .quiet(let day?)? = found.use["n"] else { return XCTFail() }
        XCTAssertEqual(now.timeIntervalSince(day) / 86400, 45, accuracy: 0.01)
    }

    func testAShortOrUnusedHistoryCannotTell() throws {
        let gym = [LastOpened.Target(key: "g", name: "Gym", site: "gym.com")]
        let two = try history([("https://a.com/", 80), ("https://a.com/", 1)], now: at(8)), short = try history([("https://gym.com/", 3)], now: at(8))
        try FileManager.default.createDirectory(at: two.appendingPathComponent("Arc/User Data"), withIntermediateDirectories: true)
        try FileManager.default.moveItem(at: short.appendingPathComponent("Google/Chrome/Default"), to: two.appendingPathComponent("Arc/User Data/Default"))
        XCTAssertEqual(LastOpened(support: two, apps: []).look(gym, now: at(8)).use, ["g": .recent])   // a new browser still knows what was visited
        for rows in [[("https://a.com/", 3.0)], [("https://a.com/", 80), ("https://b.com/", 20)], []] {
            XCTAssertEqual(LastOpened(support: try history(rows, now: at(8)), apps: []).look(gym, now: at(8)).use, [:])
        }
    }

    func testOnlyTheServicesOwnSiteIsLookedFor() {
        func site(_ name: String, _ sender: String) -> String? { LastOpened.site(MailItem(category: "subscription", date: at(1), sender: sender, name: name, subject: "", snippet: "")) }
        XCTAssertEqual(site("Netflix", "info@members.netflix.com"), "netflix.com")
        XCTAssertNil(site("CloudNote", "receipts@stripe.com"))
        XCTAssertNil(site("Gmail", "someone@gmail.com"))
    }

    // MARK: calling the user

    func testTheUserIsCalledOncePerAbsence() {
        var nudger = Nudger()
        XCTAssertNil(nudger.call(.yes, away: false))
        XCTAssertEqual(nudger.call(.yes, away: true), .yes)
        XCTAssertNil(nudger.call(.wait, away: true))
        XCTAssertEqual(nudger.call(.done, away: true), .done)
        nudger.back()
        XCTAssertEqual(nudger.call(.wait, away: true), .wait)
    }

    private struct FirstStep: BrowseBrain {
        func choose(_ prompt: String, among choices: [String]) async throws -> String { choices.first { $0.contains("Send it") } ?? choices.last! }
        func write(_ prompt: String) async throws -> String { "" }
    }

    func testOnlyTheYesButtonCountsAndTheAnswerStaysInTheChat() async throws {
        let vm = model()
        await ready(vm)
        let pages = ["/": "<h1>Return</h1><form action='/sent'><button>Send it</button></form>", "/sent": "<h1>Your return is on its way</h1>"]
        let run = try XCTUnwrap(BrowseRun(task: "Return the shoes", start: URL(string: "https://stride.com/")!, brain: FirstStep(), demoPages: pages, tick: 50_000_000))
        run.onAnswer = vm.websiteAnswered
        vm.browseRun = run
        run.begin()
        await until { vm.isAskedForWebsite }
        guard case .asking(let reply) = run.state else { return XCTFail("\(run.state)") }
        vm.send("Yes please")
        XCTAssertEqual(vm.entries.last?.text, MailViewModel.pressYes)
        XCTAssertEqual(run.state, .asking(reply))
        XCTAssertNil(run.sentAt)
        run.answer(true)
        XCTAssertEqual(vm.entries.last?.text, MailViewModel.pressYes)   // too soon after the question
        try await Task.sleep(nanoseconds: 800_000_000)
        run.answer(true)
        XCTAssertEqual(vm.entries.last?.text, "Yes")
        XCTAssertTrue(vm.entries.dropLast().last?.text.hasPrefix(reply.say) == true)
        await until { run.sentAt != nil }
        XCTAssertNotNil(run.sentAt)
        run.stop()
        XCTAssertFalse(MailViewModel.isYes("OK, what did Mina send?"))
    }

    func testTwoFinishedWebsitesGiveTwoOffersAndAMailboxGivesNone() async {
        let vm = model()
        await ready(vm)
        for host in ["stride.com", "kettle.com", "naver.com"] {
            vm.websiteFinished(WebTask(task: "Return it", start: URL(string: "https://\(host)/")!, name: host), said: "Done.", sentAt: at(8, 7))
        }
        XCTAssertEqual(vm.checkBacks.map(\.subject.key), ["stride.com", "kettle.com"])
        vm.keep(vm.checkBacks[0], in: 3)
        XCTAssertEqual(vm.checkBacks.map(\.subject.key), ["kettle.com"])
        XCTAssertEqual(vm.tasks.first?.created, at(8, 7))   // a confirmation that came before Sabai was finished still counts
    }

    // MARK: fixes

    func testEachAccountKeepsItsOwnTasksAndMutes() async {
        let vm = model()
        await ready(vm)
        _ = await keepMina(vm)
        vm.mute("netflix.com")
        let other = TaskBackend()
        other.saved = "other@example.com"
        let second = model(backend: other)
        await ready(second)
        XCTAssertNotNil(second.addTask(TaskSubject.names(["Zed"])!, .daily))
        second.mute("shop.com")
        let back = model()
        await ready(back)
        XCTAssertEqual(back.tasks.map(\.title), ["Mina"])
        XCTAssertEqual(back.mutedDomains, ["netflix.com"])
        XCTAssertEqual(second.tasks.map(\.title), ["Zed"])
        XCTAssertEqual(second.mutedDomains, ["shop.com"])
    }

    func testAnOldSingleAccountFileIsMigratedNotLost() async throws {
        let old = TaskState(account: "me@example.com", tasks: [MailTask(id: "t1", title: "Old", subject: TaskSubject.names(["Old"])!, schedule: .daily, created: at(1))])
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try JSONEncoder().encode(old).write(to: tasksFile())
        let other = TaskBackend()
        other.saved = "other@example.com"
        let second = model(backend: other)
        await ready(second)
        XCTAssertEqual(second.tasks, [])
        XCTAssertNotNil(second.addTask(TaskSubject.names(["Zed"])!, .daily))
        let vm = model()
        await ready(vm)
        XCTAssertEqual(vm.tasks.map(\.title), ["Old"])
    }

    func testAMoneyTaskRefreshesAnOldOverviewAndSaysWhenItCouldNot() async {
        let vm = model()
        backend.items = [item("trial_ending", nil, date: at(6))]
        await ready(vm)
        vm.ask(.trials); vm.ask(.trials)
        vm.keepOffered(when: .daily)
        let id = vm.tasks[0].id
        clock = at(8, 9).addingTimeInterval(1800)
        vm.checkNow(id)
        await until { !vm.running.contains(id) }
        XCTAssertEqual(backend.scans, 1)   // under an hour: the overview is reused
        clock = at(8, 11)
        backend.items.append(item("trial_ending", nil, date: at(8, 10)))
        vm.checkNow(id)
        await until { vm.thread(for: id)?.entries.last?.text.hasPrefix("1 new mail") == true }
        XCTAssertEqual(vm.thread(for: id)?.entries.last?.text, "1 new mail about free trials since Dec 8.")
        XCTAssertEqual(vm.phase, .ready)
        clock = at(8, 13)
        backend.scanError = MailError("down")
        vm.checkNow(id)
        await until { vm.thread(for: id)?.chatError != nil }
        XCTAssertEqual(vm.thread(for: id)?.chatError, "Could not check for new mail. I will try again later.")
        XCTAssertFalse(vm.thread(for: id)?.entries.last?.text.contains("Nothing new") == true)
        XCTAssertEqual(vm.overview?.trials.count, 2)   // the old numbers stay
    }

    func testLastRunIsTheTimeBeforeTheSearch() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        clock = at(8, 10)
        backend.delay = 150_000_000
        vm.checkNow(task.id)
        try? await Task.sleep(nanoseconds: 40_000_000)
        clock = at(8, 11)
        await until { !vm.running.contains(task.id) && vm.tasks[0].lastRun != nil }
        XCTAssertEqual(vm.tasks[0].lastRun, at(8, 10))
    }

    func testCreatingATaskDoesNotRunItAndSinceCountsFromCreation() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        try? await Task.sleep(nanoseconds: 150_000_000)
        XCTAssertEqual(backend.queries.count, 2)   // only the two questions
        XCTAssertEqual(vm.thread(for: task.id)?.entries.count, 4)
        XCTAssertNil(vm.tasks[0].lastRun)
        clock = at(9, 9)
        vm.runDueTasks()
        await until { vm.thread(for: task.id)?.entries.count == 5 }
        XCTAssertEqual(vm.thread(for: task.id)?.entries.last?.text, "Nothing new from Mina since Dec 8.")   // the Dec 7 mail is older than the task
    }

    // MARK: the offer

    func testSecondQuestionAboutTheSameSenderOffersATaskAndKeepingItBringsTheTwoPairs() async {
        let vm = model()
        await ready(vm)
        await mina(vm)
        XCTAssertNil(vm.offer)
        await mina(vm)
        XCTAssertEqual(vm.offer?.text, "You've asked about Mina twice. Keep this as its own task?")
        vm.keepOffered(when: .mondays)
        let task = vm.tasks[0]
        XCTAssertEqual(task.title, "Mina")
        XCTAssertEqual(task.schedule, .mondays)
        XCTAssertEqual(vm.selection, .task(task.id))
        XCTAssertNil(vm.offer)
        let thread = vm.thread(for: task.id)
        XCTAssertEqual(thread?.broughtOver, 2)
        XCTAssertEqual(thread?.entries.prefix(4).map(\.role), [.user, .assistant, .user, .assistant])
        await until { thread?.entries.count == 5 }
        XCTAssertEqual(thread?.entries.last?.text, "Here is the only mail I found from Mina.")
    }

    func testATypedNameAndAButtonAreTheSameSubject() async {
        let vm = model()
        await ready(vm)
        vm.send("What did Mina say?")
        await until { !vm.replying }
        XCTAssertNil(vm.offer)
        await mina(vm)
        XCTAssertEqual(vm.offer?.subject.label, "Mina")
    }

    func testMoneyTopicIsOfferedInPlainWords() async {
        let vm = model()
        backend.items = [item("trial_ending", nil, date: at(6))]
        await ready(vm)
        vm.ask(.trials); vm.ask(.trials)
        XCTAssertEqual(vm.offer?.text, "You've asked about free trials twice. Keep this as its own task?")
        vm.keepOffered(when: .daily)
        XCTAssertEqual(vm.tasks.map(\.title), ["Free trials"])
    }

    func testNoThanksIsRememberedAndATaskStopsOffers() async {
        let vm = model()
        await ready(vm)
        await mina(vm); await mina(vm)
        vm.declineOffer()
        XCTAssertNil(vm.offer)
        await mina(vm); await mina(vm)
        XCTAssertNil(vm.offer)
        let again = model()   // after a restart
        await ready(again)
        await mina(again); await mina(again)
        XCTAssertNil(again.offer)
    }

    func testANewQuestionHidesTheOffer() async {
        let vm = model()
        await ready(vm)
        await mina(vm); await mina(vm)
        XCTAssertNotNil(vm.offer)
        vm.ask(.trials)
        XCTAssertNil(vm.offer)
    }

    func testAnOldCardIsNotOfferedForSomeoneWhoAlreadyHasATask() async {
        let vm = model()
        await ready(vm)
        _ = await keepMina(vm)
        vm.openMail()
        await mina(vm); await mina(vm)
        XCTAssertNil(vm.offer)
    }

    // MARK: saving

    func testTheFileHoldsNoMailTextAndIsPrivate() async throws {
        let vm = model()
        await ready(vm)
        _ = await keepMina(vm)
        let text = try String(contentsOf: tasksFile())
        XCTAssertFalse(text.contains("Secret"), text)
        XCTAssertFalse(text.contains("Plans"), text)
        let mode = try FileManager.default.attributesOfItem(atPath: tasksFile().path)[.posixPermissions] as? Int
        XCTAssertEqual(mode, 0o600)
    }

    func testTasksComeBackAfterARestartAndTheirResultsAreFetchedAgain() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        let again = model()
        await ready(again)
        XCTAssertEqual(again.tasks.map(\.id), [task.id])
        XCTAssertEqual(again.thread(for: task.id)?.entries.count, 0)
        again.openTask(task.id)
        await until { again.thread(for: task.id)?.entries.count == 1 }
        XCTAssertEqual(again.thread(for: task.id)?.entries.count, 1)
        XCTAssertNil(again.tasks[0].lastRun)   // looking does not count as a run
    }

    func testADamagedFileIsReportedAndNeverReplaced() async throws {
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        try Data("{not json".utf8).write(to: tasksFile())
        let vm = model()
        await ready(vm)
        XCTAssertNotNil(vm.tasksNotice)
        XCTAssertEqual(vm.tasks, [])
        XCTAssertNil(vm.addTask(TaskSubject.names(["Mina"])!, .daily))
        XCTAssertEqual(try String(contentsOf: tasksFile()), "{not json")
    }

    func testAtMostTwentyTasks() async {
        let vm = model()
        await ready(vm)
        for n in 0..<20 { XCTAssertNotNil(vm.addTask(TaskSubject.names(["Person\(n)"])!, .daily)) }
        XCTAssertNil(vm.addTask(TaskSubject.names(["One"])!, .daily))
        XCTAssertEqual(vm.tasks.count, 20)
        XCTAssertTrue(vm.tasksNotice?.contains("20") == true)
    }

    func testAnotherAccountDoesNotSeeTheTasks() async {
        let vm = model()
        await ready(vm)
        _ = await keepMina(vm)
        let other = TaskBackend()
        other.saved = "other@example.com"
        let second = model(backend: other)
        await ready(second)
        XCTAssertEqual(second.tasks, [])
    }

    func testTitlesFromMailAreCleanedAndCapped() {
        let subject = TaskSubject.sender(name: "Mina\u{202E}\nEvil " + String(repeating: "x", count: 80), address: "m@example.com")
        XCTAssertLessThanOrEqual(subject.label.count, 40)
        XCTAssertFalse(subject.label.contains("\n"))
        XCTAssertFalse(subject.label.unicodeScalars.contains("\u{202E}"))
    }

    func testRenameCleansAndIgnoresEmpty() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        vm.renameTask(task.id, to: "  \n ")
        XCTAssertEqual(vm.tasks[0].title, "Mina")
        vm.renameTask(task.id, to: "Mina\u{202E} plans")
        XCTAssertEqual(vm.tasks[0].title, "Mina plans")
    }

    // MARK: running

    func testADueTaskRunsOnceHoweverManyTimesWereMissedAndSaysWhatIsNew() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.hits = [hit(10), hit(12), hit(5)]
        clock = at(15, 9)   // a week of planned times passed
        vm.runDueTasks()
        let thread = vm.thread(for: task.id)
        await until { thread?.entries.count == 6 }
        XCTAssertEqual(thread?.entries.last?.text, "2 new mails from Mina since Dec 8.")
        XCTAssertEqual(thread?.entries.last?.hits.count, 2)
        XCTAssertEqual(vm.tasks[0].lastRun, clock)
        let queries = backend.queries.count
        vm.runDueTasks()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(backend.queries.count, queries)
    }

    func testNothingNewSetsNoBadgeAndNewMailSetsOneUntilOpened() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        vm.openMail()
        clock = at(9, 9)
        vm.runDueTasks()
        let thread = vm.thread(for: task.id)
        await until { thread?.entries.count == 6 }
        XCTAssertEqual(thread?.entries.last?.text, "Nothing new from Mina since Dec 8.")
        XCTAssertFalse(vm.tasks[0].review)
        backend.hits = [hit(10)]
        clock = at(10, 9)
        vm.runDueTasks()
        await until { thread?.entries.count == 7 }
        XCTAssertEqual(thread?.entries.last?.text, "1 new mail from Mina since Dec 9.")
        XCTAssertTrue(vm.tasks[0].review)
        vm.openTask(task.id)
        XCTAssertFalse(vm.tasks[0].review)
        XCTAssertEqual(vm.selection, .task(task.id))
    }

    func testAResultOnTheOpenTaskIsNotMarkedForReview() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.hits = [hit(10)]
        clock = at(10, 9)
        vm.runDueTasks()
        await until { vm.thread(for: task.id)?.entries.count == 6 }
        XCTAssertFalse(vm.tasks[0].review)
    }

    func testPausedTasksDoNotRunAndResumeRuns() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        vm.togglePause(task.id)
        clock = at(10, 9)
        vm.runDueTasks()
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertEqual(vm.thread(for: task.id)?.entries.count, 4)
        vm.togglePause(task.id)
        vm.runDueTasks()
        await until { vm.thread(for: task.id)?.entries.count == 5 }
        XCTAssertEqual(vm.thread(for: task.id)?.entries.count, 5)
    }

    func testTheRegularCheckRunsTasksEvenWhenThePythonWatchIsOn() async {
        let vm = model(watchOff: true)
        await ready(vm)
        let task = await keepMina(vm)
        clock = at(10, 9)
        vm.checkForNew()
        await until { vm.thread(for: task.id)?.entries.count == 5 }
        XCTAssertEqual(vm.thread(for: task.id)?.entries.count, 5)
    }

    func testTwoTasksDueTogetherEachRunOnce() async {
        let vm = model()
        await ready(vm)
        let first = await keepMina(vm)
        let second = vm.addTask(TaskSubject.names(["Netflix"])!, .daily)!
        await until { vm.thread(for: second.id)?.entries.count == 1 }
        clock = at(10, 9)
        let before = backend.queries.count
        vm.runDueTasks()
        await until { vm.thread(for: second.id)?.entries.count == 2 && vm.thread(for: first.id)?.entries.count == 6 }
        XCTAssertEqual(backend.queries.count, before + 2)
        XCTAssertEqual(vm.tasks.map(\.lastRun), [clock, clock])
    }

    func testMoneyTopicTasksUseTheMoneyScan() async {
        let vm = model()
        backend.items = [item("trial_ending", nil, date: at(6))]
        await ready(vm)
        let task = vm.addTask(TaskSubject.topic(.trials)!, .daily)!
        vm.openTask(task.id)
        await until { vm.thread(for: task.id)?.entries.count == 1 }
        XCTAssertEqual(vm.thread(for: task.id)?.entries.last?.text, "I found 1 mail about a free trial ending.")
        clock = at(9, 9)
        vm.runDueTasks()
        await until { vm.thread(for: task.id)?.entries.count == 2 }
        XCTAssertEqual(vm.thread(for: task.id)?.entries.last?.text, "Nothing new about free trials since Dec 8.")
        XCTAssertTrue(backend.queries.isEmpty)
    }

    // MARK: notifications

    func testNotificationHasTitleAndCountOnlyAndOpensTheTask() async {
        defaults.set(true, forKey: "alertsOn")
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.hits = [hit(10), hit(10, 9)]
        clock = at(10, 10)
        vm.runDueTasks()
        await until { !self.notifier.posts.isEmpty }
        XCTAssertEqual(notifier.posts.map(\.text), ["Mina: 2 new mails"])
        XCTAssertEqual(notifier.posts.first?.task, task.id)
    }

    func testNoNotificationWhenAlertsAreOffNothingIsNewOrItIsQuiet() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm, TaskSchedule(weekday: nil, hour: 23))
        backend.hits = [hit(10)]
        clock = at(10, 23)
        vm.runDueTasks()
        await until { vm.thread(for: task.id)?.entries.count == 6 }
        XCTAssertTrue(notifier.posts.isEmpty)   // alerts off
        defaults.set(true, forKey: "alertsOn")
        let on = model()
        await ready(on)
        clock = at(11, 23)   // quiet hours: the result shows, nothing is posted
        on.runDueTasks()
        await until { on.thread(for: task.id)?.entries.count == 1 }
        try? await Task.sleep(nanoseconds: 50_000_000)
        XCTAssertTrue(notifier.posts.isEmpty)
    }

    // MARK: trouble

    func testATaskDeletedWhileItRunsLeavesNothingBehind() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.delay = 150_000_000
        vm.checkNow(task.id)
        await until { vm.running.contains(task.id) }
        vm.deleteTask(task.id)
        await until { vm.running.isEmpty }
        XCTAssertEqual(vm.tasks, [])
        XCTAssertNil(vm.thread(for: task.id))
        XCTAssertEqual(vm.selection, .mail)
        XCTAssertEqual(model().tasks, [])
    }

    func testASignInThatEndedReturnsToConnectAndKeepsTheLastRun() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.searchError = MailError("", kind: .noSavedLogin)
        clock = at(10, 9)
        vm.checkNow(task.id)
        await until { vm.phase == .signedOut }
        XCTAssertEqual(vm.phase, .signedOut)
        XCTAssertEqual(vm.tasks[0].lastRun, task.lastRun)
        XCTAssertNotEqual(vm.tasks[0].lastRun, clock)
    }

    func testOtherTroubleIsSaidOnTheTaskAndTriedAgainLater() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        backend.searchError = MailError("Gmail is busy")
        vm.checkNow(task.id)
        await until { vm.thread(for: task.id)?.chatError != nil }
        XCTAssertNotNil(vm.thread(for: task.id)?.chatError)
        XCTAssertEqual(vm.phase, .ready)
        backend.searchError = nil
        vm.checkNow(task.id)
        await until { vm.thread(for: task.id)?.chatError == nil }
        XCTAssertNil(vm.thread(for: task.id)?.chatError)
    }

    func testPlannedTimesAcrossDaylightSavingChanges() {
        var ny = Calendar(identifier: .gregorian)
        ny.timeZone = TimeZone(identifier: "America/New_York")!
        func local(_ m: Int, _ d: Int, _ h: Int, _ min: Int = 0) -> Date { ny.date(from: DateComponents(year: 2026, month: m, day: d, hour: h, minute: min))! }
        func task(_ hour: Int, lastRun: Date) -> MailTask {
            MailTask(id: "t", title: "T", subject: TaskSubject.names(["T"])!, schedule: TaskSchedule(weekday: nil, hour: hour), created: lastRun, lastRun: lastRun)
        }
        // Spring forward: 2:00 AM does not exist on Mar 8. It is due at 3:00 and not again.
        let before = task(2, lastRun: local(3, 7, 12))
        XCTAssertFalse(before.isDue(now: local(3, 8, 1, 59), ny))
        XCTAssertTrue(before.isDue(now: local(3, 8, 3, 10), ny))
        XCTAssertFalse(task(2, lastRun: local(3, 8, 3, 10)).isDue(now: local(3, 8, 20), ny))
        // Fall back: 1:00 AM happens twice on Nov 1. It runs for the first one only.
        let first = at(1, 5, month: 11).addingTimeInterval(300)   // 01:05 EDT; 1:00 comes round again an hour later
        XCTAssertEqual(ny.component(.hour, from: first), 1)
        XCTAssertFalse(task(1, lastRun: first).isDue(now: first.addingTimeInterval(5400), ny))
        XCTAssertTrue(task(1, lastRun: first).isDue(now: local(11, 2, 1, 30), ny))
    }

    func testScheduleWordsAndWeekdays() {
        XCTAssertEqual(TaskSchedule.daily.text, "Every day 8:00 AM")
        XCTAssertEqual(TaskSchedule.mondays.text, "Mondays 9:00 AM")
        XCTAssertEqual(TaskSchedule(weekday: 6, hour: 0).text, "Fridays 12:00 AM")
        XCTAssertEqual(TaskSchedule(weekday: nil, hour: 15).text, "Every day 3:00 PM")
        let monday = MailTask(id: "t", title: "T", subject: TaskSubject.names(["T"])!, schedule: .mondays, created: at(1, 0), lastRun: at(7, 9))
        XCTAssertFalse(monday.isDue(now: at(13, 12), utc))
        XCTAssertFalse(monday.isDue(now: at(14, 8), utc))
        XCTAssertTrue(monday.isDue(now: at(14, 10), utc))   // Dec 14, 2026 is a Monday
    }

    // MARK: the task's own conversation

    func testQuestionsOnATaskAreSeparateAndSearchItsSubject() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        let mainCount = vm.entries.count
        let thread = vm.thread(for: task.id)!
        thread.send("Is she free Thursday?")
        await until { !thread.replying }
        XCTAssertEqual(vm.entries.count, mainCount)
        XCTAssertEqual(engines.count, 2)   // its own AI session
        XCTAssertTrue(engines[1].heard.last?.contains("(Use search_mail for: Mina)") == true)
        XCTAssertEqual(thread.entries.suffix(2).map(\.role), [.user, .assistant])
    }

    func testAResultThatArrivesDuringAnAnswerGoesAfterIt() async {
        let vm = model()
        await ready(vm)
        let task = await keepMina(vm)
        let thread = vm.thread(for: task.id)!
        engines[1].delay = 120_000_000
        thread.send("Is she free Thursday?")
        await until { thread.replying }
        clock = at(10, 9)
        backend.hits = [hit(10)]
        vm.checkNow(task.id)
        await until { self.backend.queries.count >= 2 }
        try? await Task.sleep(nanoseconds: 40_000_000)
        XCTAssertEqual(thread.entries.count, 5)   // the result waits
        await until { !thread.replying }
        XCTAssertEqual(thread.entries.suffix(3).map(\.role), [.user, .assistant, .assistant])
        XCTAssertEqual(thread.entries.last?.text, "1 new mail from Mina since Dec 8.")
    }

    func testAnAlertDuringAnAnswerLandsAfterIt() async {
        backend.delay = 100_000_000
        let vm = model()
        await ready(vm)
        vm.ask(.sender("Mina", address: "mina@example.com"))
        XCTAssertTrue(vm.replying)
        vm.append(WatchOutcome(alerts: [WatchAlert(key: "k", text: "New payment: Shop")]))
        XCTAssertEqual(vm.entries.map(\.text).filter { $0.hasPrefix("New payment") }.count, 0)
        await until { !vm.replying }
        XCTAssertEqual(vm.entries.map(\.role), [.user, .assistant, .assistant])
        XCTAssertEqual(vm.entries.last?.text, "New payment: Shop")
    }
}

final class FilePermissionTests: XCTestCase {
    func testDatabaseFilesAndNewFolderAreOwnerOnly() throws {
        let dir = FileManager.default.temporaryDirectory.appendingPathComponent("perm-\(UUID().uuidString)")
        try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: dir) }
        let path = dir.appendingPathComponent("assistant.sqlite").path
        FileManager.default.createFile(atPath: path, contents: nil, attributes: [.posixPermissions: 0o644])   // an old file
        let store = try Store(path: path)
        try store.db.exec("CREATE TABLE IF NOT EXISTS probe(x INT); INSERT INTO probe VALUES (1);")
        for suffix in ["", "-wal", "-shm"] {
            let mode = try FileManager.default.attributesOfItem(atPath: path + suffix)[.posixPermissions] as? Int
            XCTAssertEqual(mode, 0o600, "assistant.sqlite\(suffix)")
        }
        let fresh = dir.appendingPathComponent("made-by-app").path
        setenv("UA_DATA_DIR", fresh, 1)
        defer { unsetenv("UA_DATA_DIR") }
        _ = AppSettings.directory
        XCTAssertEqual(try FileManager.default.attributesOfItem(atPath: fresh)[.posixPermissions] as? Int, 0o700)
    }
}
