import Foundation

/// "Keep this as its own task?": tasks under Mail that check for new mail from one subject. Results are made by code, never by the AI.
extension MailViewModel {
    static let maxTasks = 20
    static let overviewMaxAge: TimeInterval = 3600
    static let tasksDamaged = "I could not read your saved tasks, so I left the file alone. Move tasks.json out of the Sabai data folder to start again."
    public enum RunKind { case scheduled, manual, view }

    // MARK: offer

    func startAsking(_ subject: TaskSubject?, _ question: ChatEntry) {
        offer = nil
        asking = subject.map { ($0, question.id) }
    }

    /// An answer made by code or the AI: it counts for its subject, and the second one brings the offer.
    func answerShown(_ answer: ChatEntry) {
        entries.append(answer)
        guard let (subject, user) = asking else { return }
        asking = nil
        answers.append((subject, user, answer.id))
        let same = answers.filter { $0.subject.isSame(as: subject) }
        guard same.count == 2, !tasks.contains(where: { $0.once == nil && $0.subject.isSame(as: subject) }), !declined.contains(where: { $0.isSame(as: subject) }) else { return }
        let ids = Set(same.flatMap { [$0.user, $0.answer] })
        offer = TaskOffer(subject: subject, bring: entries.filter { ids.contains($0.id) })
    }

    public func keepOffered(when schedule: TaskSchedule) {
        guard let offer, let task = addTask(offer.subject, schedule, bring: offer.bring) else { return }
        self.offer = nil
        openTask(task.id)
    }

    public func declineOffer() {
        guard let offer else { return }
        self.offer = nil
        updateTasks { $0.declined = Array(($0.declined + [offer.subject]).suffix(50)); return true }
    }

    // MARK: tasks

    @discardableResult
    func addTask(_ subject: TaskSubject, _ schedule: TaskSchedule, bring: [ChatEntry] = [], back: CheckBack? = nil, once: Date? = nil) -> MailTask? {
        var task = MailTask(id: UUID().uuidString, title: back?.title ?? subject.label, subject: subject, schedule: schedule, created: back?.at ?? now(), once: once)
        if subject.kind == .topic { task.checkedThrough = min(now(), overviewAt ?? now()) }   // mail between the scan and now is still news
        var full = false
        let saved = updateTasks { state in
            full = state.tasks.filter { $0.once == nil || !$0.lookedBack }.count >= Self.maxTasks
            if !full { state.tasks.append(task) }
            return !full
        }
        if full { tasksNotice = "You can keep up to \(Self.maxTasks) tasks. Delete one first." }
        guard saved else { return nil }
        let thread = self.thread(for: task.id)
        thread?.entries = bring
        thread?.broughtOver = bring.count / 2
        return task
    }

    public func openMail() { selection = .mail }

    public func openTask(_ id: String) {
        guard let task = tasks.first(where: { $0.id == id }) else { return }
        selection = .task(id)
        if task.review { updateTasks { state in state.tasks.indices.filter { state.tasks[$0].id == id }.forEach { state.tasks[$0].review = false }; return true } }
        if thread(for: id)?.entries.isEmpty == true { Task { await runTask(id, .view) } }
    }

    public func renameTask(_ id: String, to title: String) {
        let clean = WatchText.clean(title, max: 40)
        if !clean.isEmpty { change(id) { $0.title = clean } }
    }

    public func setSchedule(_ id: String, _ schedule: TaskSchedule) { change(id) { $0.schedule = schedule } }
    public func togglePause(_ id: String) { change(id) { $0.paused.toggle() } }

    public func deleteTask(_ id: String) {
        updateTasks { state in state.tasks.removeAll { $0.id == id }; return true }
    }

    public func checkNow(_ id: String) { Task { await runTask(id, .manual) } }

    public func thread(for id: String) -> TaskThread? {
        if let found = threads[id] { return found }
        guard let task = tasks.first(where: { $0.id == id }) else { return nil }
        let owner = account
        let thread = TaskThread(term: task.subject.searchTerm, overview: { [weak self] in self?.currentOverview }, search: { [weak self] query in try await self?.searchMail(query) ?? [] },
                                makeEngine: makeEngine, failed: { [weak self] in if self?.account == owner { self?.fail($0, back: .ready) } })
        threads[id] = thread
        return thread
    }

    private func change(_ id: String, _ edit: @escaping (inout MailTask) -> Void) {
        updateTasks { state in state.tasks.indices.filter { state.tasks[$0].id == id }.forEach { edit(&state.tasks[$0]) }; return true }
    }

    // MARK: saving

    /// Changes the saved tasks under the lock and shows the result. A damaged file is reported and left alone.
    @discardableResult
    func updateTasks(_ edit: (inout TaskState) -> Bool) -> Bool {
        guard let account else { return false }
        do {
            var applied = false
            var state = TaskState(account: account)
            if let taskStore {
                try taskStore.update(account: account, strict: true) { applied = edit(&$0); state = $0 }
            } else {
                state = taskMemory
                applied = edit(&state)
                taskMemory = state
            }
            tasksNotice = nil
            apply(state)
            return applied
        } catch {
            tasksNotice = (error as? MailError)?.message ?? Self.tasksDamaged
            return false
        }
    }

    /// After sign-in and on an account switch: this account's tasks, or a notice if the file cannot be read.
    func reloadTasks() {
        guard let account else { return }
        do {
            apply(try taskStore.map { try $0.read(account: account) } ?? taskMemory)
            tasksNotice = nil
        } catch {
            tasksNotice = Self.tasksDamaged
            apply(TaskState(account: account))
        }
    }

    private func apply(_ state: TaskState) {
        tasks = state.tasks
        declined = state.declined
        let live = Set(state.tasks.map(\.id))
        threads = threads.filter { live.contains($0.key) }
        if case .task(let id) = selection, !live.contains(id) { selection = .mail }
    }

    // MARK: running

    /// Due tasks run one after the other, each once, however many planned times were missed.
    public func runDueTasks() {
        guard phase == .ready, !runningDue else { return }
        let quiet = MailWatch.isQuiet(hour: calendar.component(.hour, from: now()))
        let due = tasks.filter { $0.isDue(now: now(), calendar) && !(quiet && $0.once != nil) }.map(\.id)   // looking back is done once, so not at night
        guard !due.isEmpty else { return }
        runningDue = true
        Task {
            defer { runningDue = false }
            for id in due { await runTask(id, .scheduled) }
        }
    }

    func runTask(_ id: String, _ kind: RunKind) async {
        guard phase == .ready, let started = account, !running.contains(id), let task = tasks.first(where: { $0.id == id }),
              let thread = thread(for: id) else { return }
        running.insert(id)
        thread.checking = true
        defer { running.remove(id); thread.checking = false }
        let since = task.once != nil ? task.created : kind == .view ? nil : (task.checkedThrough ?? task.lastRun ?? task.created)
        let checkedAt = now()   // taken before the search: a mail that arrives during it is reported next time
        do {
            guard var found = try await find(task.subject, since: since, refresh: kind != .view) else { return }
            if task.once != nil { found.text = checkBackText(task, found.text, checkedAt) }
            var through = task.subject.kind == .topic ? min(checkedAt, overviewAt ?? checkedAt) : checkedAt   // a topic is only as new as its last scan
            if task.subject.kind == .topic, let newest = found.items.map(\.arrived).max() { through = max(through, min(newest, checkedAt)) }   // mail seen now is not news again
            if task.subject.kind == .topic, let before = task.checkedThrough { through = max(through, min(before, checkedAt)) }   // never back to before the last check
            guard account == started, tasks.contains(where: { $0.id == id }) else { return }   // deleted or switched while it ran
            let seen = selection == .task(id)
            let saved = kind == .view || updateTasks { state in
                guard let i = state.tasks.firstIndex(where: { $0.id == id }) else { return false }
                state.tasks[i].lastRun = checkedAt
                if kind != .view { state.tasks[i].checkedThrough = through }
                state.tasks[i].review = !seen && (found.count > 0 || task.once != nil)
                return true
            }
            guard saved else { return }
            thread.showError(nil)
            thread.addResult(ChatEntry(role: .assistant, text: found.text, attachments: found.attachments))
            if kind == .scheduled, task.once != nil { addEntries([ChatEntry(role: .assistant, text: found.text, attachments: found.attachments)]) }   // also in Mail: the user was promised an answer
            if kind == .scheduled { await notifyTask(task, count: found.count) }
        } catch {
            guard account == started, !(error is CancellationError) else { return }   // another account's work ends quietly
            if let kind = (error as? MailError)?.kind, kind != .other { return fail(error, back: .ready) }
            thread.showError("Could not check for new mail. I will try again later.")
        }
    }

    struct Found {
        var text: String
        var hits: [MailHit] = []
        var items: [MailItem] = []
        var count: Int { hits.count + items.count }
        var attachments: [ChatAttachment] { hits.isEmpty ? (items.isEmpty ? [] : [.items(items)]) : [.mails(hits)] }
    }

    /// New mail since the last run, or the newest mail on a first look. nil: not possible now (no money scan yet).
    private func find(_ subject: TaskSubject, since: Date?, refresh: Bool) async throws -> Found? {
        let day = since.map { WatchEvents.shortDay(WatchEvents.iso($0, calendar)) }
        if let topic = subject.followUp {
            if refresh { try await refreshOverview() }
            guard let overview = currentOverview else { return nil }
            let mails = topic.mails(in: overview)
            guard let since, let day else { return Found(text: topic.answer(count: mails.count), items: mails) }
            let fresh = mails.filter { $0.arrived > since }   // when Gmail received it: the Date header is the sender's word
            return Found(text: fresh.isEmpty ? "Nothing new about \(subject.inSentence) since \(day)\(scanNote())." : "\(Self.new(fresh.count, "mail")) about \(subject.inSentence) since \(day).", items: fresh)
        }
        let hits = try await searchMail(subject.query)
        guard let since, let day else { return Found(text: FollowUp.sender(subject.label, address: "").answer(count: hits.count), hits: hits) }
        let fresh = hits.filter { $0.date > since }
        let atLeast = fresh.count == GmailClient.searchLimit ? "At least " : ""
        return Found(text: fresh.isEmpty ? "Nothing new from \(subject.inSentence) since \(day)." : atLeast + "\(Self.new(fresh.count, "mail")) from \(subject.inSentence) since \(day).", hits: fresh)
    }

    /// Quietly: no change of phase, and the old numbers stay when it fails (then the check fails too, it does not say "nothing new").
    private func refreshOverview() async throws {
        guard overview != nil, let at = overviewAt, now().timeIntervalSince(at) > Self.overviewMaxAge else { return }
        let started = now(), owner = account
        let result = try await live.scanned { _ in }
        guard account == owner else { throw CancellationError() }   // the account changed while it ran: these numbers are not for this screen
        overview = MoneyOverview(items: result.items, now: started, skipped: result.skipped)
        overviewAt = started
        skipped = result.skipped
    }

    /// "Nothing new" is only as true as the scan behind it.
    private func scanNote() -> String {
        guard let at = overviewAt, now().timeIntervalSince(at) > 120 else { return "" }
        let clock = DateFormatter()
        clock.locale = Locale(identifier: "en_US_POSIX"); clock.timeZone = calendar.timeZone; clock.dateFormat = "h:mm a"
        return " (checked up to \(clock.string(from: at)))"
    }

    private static func new(_ count: Int, _ noun: String) -> String { "\(count) new \(noun)\(count == 1 ? "" : "s")" }

    /// Title and count only. Opening it goes to the task.
    private func notifyTask(_ task: MailTask, count: Int) async {
        guard alertsOn, count > 0 || task.once != nil, let notifier, !MailWatch.isQuiet(hour: calendar.component(.hour, from: now())) else { return }
        let news = count == 0 ? "no new mail" : Self.new(count, "mail")
        await notifier.post(task.once == nil ? "\(task.title): \(news)" : "I checked back as you asked: \(news).", taskID: task.id)   // a title made of the user's own words stays inside Sabai
    }
}
