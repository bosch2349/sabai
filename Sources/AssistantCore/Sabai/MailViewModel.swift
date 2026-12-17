import Combine
import Foundation

public enum ChatAttachment: Equatable {
    case money(MoneyOverview)
    case mails([MailHit])
    case items([MailItem])
    case memories([Memory])
    case websites([WebTask])
    case outside(Outside)   // not in the mail: the map or the web
    case move(Date)   // what Sabai can do for a move on that day
}

public struct ChatEntry: Identifiable, Equatable {
    public enum Role { case user, assistant }
    public let id = UUID()
    public let role: Role
    public var text: String
    public var attachments: [ChatAttachment] = []
    public var muteDomains: [String] = []   // an alert or briefing: the senders whose alerts "Stop alerts" would turn off
    public var muteDomain: String? { muteDomains.first }
    public var cancels = false   // a numbered list where picking one means: cancel it
}

/// Google signed in as one account while Sabai is set to another: the Connect card asks which to use.
public struct AccountMismatch: Equatable {
    public let signedIn: String
    public let pinned: String
}

@MainActor
public final class MailViewModel: ObservableObject {
    public enum Phase: Equatable { case signedOut, connecting, ready }

    @Published public private(set) var phase = Phase.signedOut
    @Published public private(set) var scanning = false   // runs behind the chat; the user can ask meanwhile
    @Published public private(set) var progress = ""
    @Published public private(set) var error: String?
    @Published public internal(set) var overview: MoneyOverview?
    @Published public internal(set) var entries: [ChatEntry] = []
    @Published public internal(set) var replying = false {
        didSet { if !replying { entries += later; later = [] } }
    }
    @Published public internal(set) var chatError: String?
    @Published public private(set) var mismatch: AccountMismatch?
    public private(set) var chatNotice: String?
    @Published public internal(set) var alertsOn: Bool
    @Published public internal(set) var alertsPromptDismissed: Bool
    @Published public internal(set) var alertsNotice: String?
    @Published public internal(set) var mutedDomains: [String] = []
    @Published public internal(set) var tasks: [MailTask] = []
    @Published public var selection = MailSelection.mail
    @Published public internal(set) var offer: TaskOffer?
    @Published public internal(set) var checkBacks: [CheckBack] = []
    @Published public var heardHelp = false   // the first talk: the user asked what Sabai can help with
    @Published public internal(set) var asksLastOpened = false   // the card that asks to look at when the subscriptions were last opened
    var quietLines: [String: String] = [:]   // by subscription: when it was last opened
    var lookUp: @Sendable ([LastOpened.Target], Date) -> LastOpened.Found
    @Published public var cancelRun: CancelRun?
    @Published public var browseRun: BrowseRun?   // what Sabai is doing on a website; shown in the chat
    @Published public internal(set) var tasksNotice: String?
    @Published public internal(set) var running: Set<String> = []
    @Published public internal(set) var action: ActionCard?
    var needsWebsite: String?   // a task whose website the user was asked for
    @Published public var browsing: WebTask?   // the app opens its website
    @Published public var cancelling: CancelRequest?   // the app opens its website
    @Published public var replyName: String { didSet { defaults.set(WatchText.clean(replyName, max: 60), forKey: "replyName") } }
    public let backend: MailBackend
    let now: () -> Date
    let watch: MailWatch?
    let notifier: AlertNotifier?
    let defaults: UserDefaults
    public let watchOff: Bool   // the Python watch already alerts for this data folder
    let calendar: Calendar
    let taskStore: AccountStore<TaskState>?
    let makeEngine: (MailChatTools) -> MailChatEngine?
    let suggester: ReplySuggester?
    let actionLog: ActionLog
    /// What the user asked Sabai to remember. It is about the person, so it stays when the Gmail account changes.
    public var memory: Store? { didSet { reloadMemories() } }
    @Published public internal(set) var memories: [Memory] = []
    var actionTask: Task<Void, Never>?, overlapTask: Task<Void, Never>?, scanTask: Task<Void, Never>?, suggestTask: Task<Void, Never>?
    public var openAnswer: ((String) async throws -> String)?   // the AI on this Mac, for what is not about the mail; it gets only the question
    public var onReset: (() -> Void)?   // nothing of the old account may stay anywhere else either
    @Published public private(set) var disconnectError: String?

    /// The account whose sign-in is on this Mac, also after that sign-in ended (it is then still in the Keychain).
    public var savedAccount: String? { account ?? lastAccount }

    /// The user's "Disconnect Gmail": the sign-in leaves this Mac and the screen forgets the mailbox. A refusing Keychain is said, not hidden.
    public func disconnectGmail() {
        guard let address = savedAccount else { return }   // the address the user sees, whatever Sabai was set to meanwhile
        do { try backend.disconnect(address) } catch {
            disconnectError = (error as? MailError)?.message ?? "I could not disconnect Gmail."
            return
        }
        disconnectError = nil
        resetForNewAccount()
        account = nil; lastAccount = nil; mismatch = nil; progress = ""; self.error = nil
        phase = .signedOut
    }
    var stamps: [String: String] = [:]   // "draft:<id>" -> what Google held right after Sabai saved it; Undo compares with it
    var heldCard: ActionCard?   // the card with the user's typing, while the permission card is in front of it
    var overviewAt: Date?   // when the scan that made the overview started
    var checking = false, demoWatchShown = false, runningDue = false
    var taskMemory = TaskState()   // the demo keeps its tasks here and writes nothing
    var threads: [String: TaskThread] = [:]
    var declined: [TaskSubject] = []
    var answers: [(subject: TaskSubject, user: UUID, answer: UUID)] = []
    var asking: (subject: TaskSubject, user: UUID)?
    var later: [ChatEntry] = []   // arrived while an answer was pending
    @Published public internal(set) var skipped = 0   // mails the last scan could not read (too large)
    public private(set) var account: String?
    private var lastAccount: String?   // the account the screen shows; `account` is nil while signed out
    private var engine: MailChatEngine?
    private var uses: [ChatAttachment] = []
    private var looked = false   // the AI searched for this answer, even if nothing was found
    var task: Task<Void, Never>?
    private var asked: Set<FollowUp> = []
    private var unheard = ""
    var current = 0   // the number of the question being answered; an older one may not change anything

    private func begin() -> Int { current += 1; return current }


    public init(backend: MailBackend, now: @escaping () -> Date = Date.init, watch: MailWatch? = nil, notifier: AlertNotifier? = nil,
                defaults: UserDefaults = .standard, watchOff: Bool = false, calendar: Calendar = .current,
                makeEngine: @escaping (MailChatTools) -> MailChatEngine? = SystemMailChat.make,
                makeSuggester: () -> ReplySuggester? = SystemReplyWriter.make) {
        self.backend = backend
        self.now = now
        self.watch = watch
        self.notifier = notifier
        self.defaults = defaults
        self.watchOff = watchOff
        self.calendar = calendar
        self.makeEngine = makeEngine
        if backend.isDemo { lookUp = { targets, _ in LastOpened.demo(targets) } } else { lookUp = { targets, now in LastOpened().look(targets, now: now) } }
        suggester = makeSuggester()
        actionLog = ActionLog(dir: watch?.store.dir)
        replyName = defaults.string(forKey: "replyName") ?? NSFullUserName()
        taskStore = watch.map { AccountStore<TaskState>(dir: $0.store.dir) }
        alertsOn = defaults.bool(forKey: "alertsOn")
        alertsPromptDismissed = defaults.bool(forKey: "alertsPromptDismissed")
        engine = newEngine()
        chatNotice = engine == nil ? MailChatText.unavailable : nil
    }

    private func newEngine() -> MailChatEngine? {
        makeEngine(MailChatTools(search: { [weak self] q in
            guard let hits = try await self?.searchMail(q) else { return [] }
            await self?.record(hits)
            return hits
        }))
    }

    /// Every call goes to the account on screen, and is refused when Sabai was switched to another one meanwhile.
    var live: MailBackend { account.map(backend.bound(to:)) ?? backend }
    func searchMail(_ query: String) async throws -> [MailHit] { try await live.search(query) }

    /// Money numbers for this month: after a month change the old month's payments are not shown as this month's.
    public var currentOverview: MoneyOverview? { overview.map { $0.forMonth(of: now(), calendar: calendar) } }

    /// One place where the account changes: another address starts from nothing, so nothing of the old account is shown or saved.
    private func adopt(_ address: String) {
        if let last = lastAccount, last != address { resetForNewAccount() }
        lastAccount = address
        account = address
    }

    private func resetForNewAccount() {
        current += 1
        onReset?()
        stopScan()
        task?.cancel(); actionTask?.cancel(); overlapTask?.cancel(); suggestTask?.cancel()
        task = nil; later = []; replying = false
        action = nil; heldCard = nil; cancelling = nil; browsing = nil; needsWebsite = nil; overview = nil; overviewAt = nil; skipped = 0; entries = []; chatError = nil
        unheard = ""; offer = nil; checkBacks = []; asksLastOpened = false; quietLines = [:]; asking = nil; answers = []; asked = []; uses = []
        tasks = []; declined = []; threads = [:]; running = []; mutedDomains = []; taskMemory = TaskState(); selection = .mail
        tasksNotice = nil; alertsNotice = nil
        defaults.removeObject(forKey: Self.toldMoveKey)
        engine = newEngine()
    }

    private func record(_ hits: [MailHit]) {
        guard !Task.isCancelled else { return }
        looked = true
        if !hits.isEmpty, !uses.contains(.mails(hits)) { uses.append(.mails(hits)) }
    }

    // MARK: sign-in and scan

    /// At launch: a saved account goes straight to the scan.
    public func start() {
        guard phase == .signedOut, let saved = backend.account() else { return }
        adopt(saved)
        startScan()
    }

    public func connect() {
        guard phase == .signedOut else { return }
        error = nil
        phase = .connecting
        launch {
            do {
                let address = try await self.backend.connect()
                try Task.checkCancellation()   // a cancelled sign-in must not set the account
                if let pinned = self.backend.pinnedAccount(), pinned != address {
                    self.mismatch = AccountMismatch(signedIn: address, pinned: pinned)
                    self.phase = .signedOut
                    return
                }
                self.adopt(address)
                self.startScan()
            } catch { self.fail(error, back: .signedOut) }
        }
    }

    public func switchAccount() {
        guard let mismatch, phase == .signedOut else { return }
        do { try backend.use(mismatch.signedIn) } catch { return fail(error, back: .signedOut) }
        self.mismatch = nil
        lastAccount = lastAccount ?? mismatch.pinned   // also after a restart
        adopt(mismatch.signedIn)
        startScan()
    }

    public func keepAccount() {
        guard let mismatch, phase == .signedOut else { return }
        self.mismatch = nil
        adopt(mismatch.pinned)
        startScan()
    }

    public func checkAgain() {
        guard phase == .ready, !replying else { return }
        startScan()
    }

    /// Cancel on the connect card, Stop while scanning. Stopping the scan leaves an answer in progress alone.
    public func cancel() {
        guard phase == .connecting else { return stopScan() }
        task?.cancel()
        task = nil
        phase = account == nil ? .signedOut : .ready
    }

    private func startScan() {
        scanTask?.cancel()
        scanning = true
        let started = now()   // mail that arrives during the scan is not in it, so the scan counts from here
        scanTask = Task { await scan(from: started) }
    }

    private func stopScan() {
        scanTask?.cancel()
        scanTask = nil
        scanning = false
        progress = ""
    }

    private func launch(_ work: @escaping () async -> Void) {
        task?.cancel()
        task = Task { await work() }
    }

    private func scan(from started: Date) async {
        error = nil
        phase = .ready
        progress = "Starting…"
        do {
            let result = try await live.scanned { [weak self] text in Task { @MainActor in self?.showProgress(text) } }
            try Task.checkCancellation()
            overview = MoneyOverview(items: result.items, now: started, skipped: result.skipped)
            overviewAt = started
            skipped = result.skipped
            progress = ""
            scanning = false
            refreshMuted()
            reloadTasks()
            checkForNew()
            if await !bringUpMove() { bringUpUnused() }   // one thing at a time
        } catch { if !Task.isCancelled { scanning = false }; fail(error, back: .ready) }
    }

    private func showProgress(_ text: String) { if scanning { progress = text } }

    func fail(_ failure: Error, back phase: Phase) {
        guard !Task.isCancelled, !(failure is CancellationError) else { return }
        let mailError = failure as? MailError
        error = mailError?.appText ?? failure.localizedDescription
        progress = ""
        if let kind = mailError?.kind, kind != .other { account = nil }   // expired or removed access: show Connect again
        self.phase = account == nil ? .signedOut : phase
    }

    // MARK: chat

    public var followUps: [FollowUp] {
        guard phase == .ready, !replying, let overview = currentOverview else { return [] }
        return FollowUp.next(after: entries.last, overview: overview, asked: asked)
    }

    public func ask(_ followUp: FollowUp) {
        guard phase == .ready, !replying, let overview = currentOverview else { return }
        asked.insert(followUp)
        let asking = ChatEntry(role: .user, text: followUp.question)
        entries.append(asking)
        startAsking(followUp.subject, asking)
        chatError = nil
        let id = begin()
        guard case .sender(let name, let address) = followUp else {
            let mails = followUp.mails(in: overview)
            return show(followUp.answer(count: mails.count) + (followUp == .subscriptions ? FollowUp.endedNote(overview.ended) : ""), .items(mails))
        }
        findMail(FollowUp.query(sender: name, address: address), id, answer: followUp.answer)
    }

    private func findMail(_ query: String, _ id: Int, mention: String? = nil, answer: @escaping (Int) -> String) {
        replying = true
        task = Task { await self.showMail(query, id, mention, answer) }
    }

    /// A search answered by code. `mention`: when no mail is from that name, mail that names them is shown, and said to be that.
    private func showMail(_ query: String, _ id: Int, _ mention: String?, _ answer: (Int) -> String) async {
        defer { if id == current { replying = false } }
        do {
            var hits = try await searchMail(query)
            try Task.checkCancellation()
            guard id == current else { return }
            if hits.isEmpty, let name = mention {
                let named = try await searchMail(FollowUp.query(mention: name))
                try Task.checkCancellation()
                guard id == current else { return }
                if !named.isEmpty { return show(FollowUp.mentionAnswer(name: name), .mails(named)) }
                hits = []
            }
            show(answer(hits.count), .mails(hits))
        } catch { failChat(error, id) }
    }

    /// An answer made by code.
    func show(_ text: String, _ attachment: ChatAttachment?, cancels: Bool = false) {
        quietLines = [:]   // what was seen about opening belongs to that one answer
        let entry = ChatEntry(role: .assistant, text: text, attachments: attachment.map { [$0] } ?? [], cancels: cancels)
        answerShown(entry)
        if !entry.hits.isEmpty { unheard = MailChatText.context(text, entry.hits) }
    }

    public func send(_ text: String) {
        let question = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard phase == .ready, !replying, !question.isEmpty, let engine else { return }
        if isAskedForWebsite, Self.isYes(question) {
            entries += [ChatEntry(role: .user, text: question), ChatEntry(role: .assistant, text: Self.pressYes)]
            return
        }
        if toldWebsite(question) { return }
        if pickedNumber(question) { return }
        if let (text, attachment) = memoryAnswer(question) {
            _ = begin(); chatError = nil
            entries.append(ChatEntry(role: .user, text: question))
            return show(text, attachment)
        }
        if let place = Outside.place(question) {
            _ = begin(); chatError = nil
            entries.append(ChatEntry(role: .user, text: question))
            return show(Outside.answer(question), .outside(place))
        }
        if currentOverview == nil, Self.asksUnused(question) || (FollowUp.cancelTarget(question) == nil && FollowUp.topic(question) != nil) {
            _ = begin(); chatError = nil
            entries.append(ChatEntry(role: .user, text: question))
            return show(scanning ? "I'm still looking for those. Ask me again in a moment." : "I have not looked for those yet. Press Check again first.", nil)
        }
        if Self.asksUnused(question) { return showUnused(question) }
        if Moving.asks(question) { return showMove(question) }
        if FollowUp.cancelTarget(question) == nil, let same = FollowUp.topic(question) { return ask(same) }   // "Cancel a subscription" is not "What am I subscribed to?"
        let id = begin()
        let asking = ChatEntry(role: .user, text: question)
        entries.append(asking)
        startAsking(TaskSubject.names(FollowUp.names(in: question)), asking)
        chatError = nil
        if let name = FollowUp.cancelTarget(question) {
            let found = subscriptions(named: name)
            if opensAtOnce(found, name) { cancelSubscription(found[0]); return show(Self.opened(found[0]), nil) }
            if !found.isEmpty { return show(Self.cancelText(found), .items(found), cancels: found.count > 1) }
        }
        if startedWebTask(question, id) { return }
        if let name = FollowUp.replyTarget(question) { return findMail(FollowUp.query(sender: name, address: ""), id, mention: name) { FollowUp.replyAnswer(count: $0, name: name) } }
        if let name = FollowUp.whoIs(question) { return findMail(FollowUp.query(sender: name, address: ""), id, mention: name) { FollowUp.sender(name, address: "").answer(count: $0) } }
        if let (text, attachment) = FollowUp.answered(question, currentOverview) { return show(text, attachment) }
        if FollowUp.asksNewest(question) { return findMail(FollowUp.newestQuery, id, answer: FollowUp.newest) }
        if let query = FollowUp.meetingQuery(question) { return findMail(query, id, answer: FollowUp.meetings) }
        replying = true
        uses = []; looked = false
        let names = FollowUp.names(in: question)
        if !FollowUp.refersBack(question) { engine.startOver(); unheard = "" }
        reloadMemories()
        // The AI is not given these. The built-in model judged them wrongly, every time it was tried: "3 PM does not fit, you only take
        // meetings in the afternoon". The user's own words are shown under the answer instead.
        let known = MemoryText.about(question, in: memories)
        let prompt = unheard + question + (names.isEmpty ? "" : "\n(Use search_mail for: \(names.joined(separator: " ")))")
        unheard = ""
        task = Task { await self.reply(prompt, engine, id, known, asked: question) }
    }

    private func reply(_ question: String, _ engine: MailChatEngine, _ id: Int, _ known: [Memory], asked: String) async {
        defer { if id == current { replying = false } }
        do {
            let raw = try await ChatReply.ask(question, engine, searched: { self.looked }, reset: { if id == self.current { self.uses = []; self.looked = false } })
            try Task.checkCancellation()
            guard id == current else { return }
            var entry = ChatReply.entry(raw: raw, uses: uses, looked: looked, overview: currentOverview, previous: entries.last { !$0.hits.isEmpty }?.hits ?? [])
            if entry.text == ChatReply.foundNothing, entry.attachments.isEmpty, !Outside.isAboutMail(asked) {
                entry = await answerOpenly(asked)
                guard id == current, !Task.isCancelled else { return }
            }
            if !known.isEmpty { entry.attachments.append(.memories(known)) }
            answerShown(entry)
        } catch { failChat(error, id) }
    }

    private func answerOpenly(_ question: String) async -> ChatEntry {
        let said = Outside.isLive(question) ? "" : Outside.plain((try? await openAnswer?(question)) ?? "")
        return ChatEntry(role: .assistant, text: said.isEmpty ? Outside.webAnswer : said + "\n\n" + Outside.fromAI, attachments: [.outside(Outside(words: question, isMap: false))])
    }

    func failChat(_ error: Error, _ id: Int) {
        if Task.isCancelled || error is CancellationError || id != current { return }
        if let kind = (error as? MailError)?.kind, kind != .other { return fail(error, back: .ready) }   // sign-in ended: Connect card
        chatError = "Sorry, I could not answer that. \((error as? MailError)?.message ?? "Try asking in other words.")"
    }

    public func stopReply() {
        current += 1   // the stopped question may no longer change anything
        task?.cancel()
        replying = false
    }
}
