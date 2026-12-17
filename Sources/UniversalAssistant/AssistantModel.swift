import AppKit
import AssistantCore
import SwiftUI

struct ChatItem: Identifiable, Equatable {
    let id = UUID()
    var role: ChatMessage.Role
    var text: String
    var meta = ""
}

struct PendingAction: Identifiable, Equatable {
    let id = UUID()
    let action: ProposedAction
    let connectionID: String          // the connection active when proposed; tool results go only there
}

/// MCP output waiting for the user's OK before it is sent to an external AI.
struct PendingToolResult: Identifiable, Equatable {
    let id = UUID()
    let text: String
    let action: ProposedAction
    let connectionID: String
}

/// History entry plus where its context came from: context captured while talking to a local model
/// skipped the external-only checks, so it must not silently flow to an external model later.
struct HistoryEntry {
    var message: ChatMessage
    var plainText: String
    var externalSafe: Bool
}

@MainActor
final class AssistantModel: ObservableObject {
    @Published var settings = AppSettings.load() {
        didSet { settings.save(); auditSettingsChange(from: oldValue) }
    }
    @Published var settingsTab = SettingsTab.gmail
    @Published var items: [ChatItem] = []
    @Published var input = ""
    @Published var snapshot = ContextSnapshot()
    @Published var selection = ContextSelection()
    @Published var notes: [String] = []
    @Published var streaming = false
    @Published var pending: [PendingAction] = []
    @Published var pendingToolResults: [PendingToolResult] = []
    @Published var error: String?
    @Published var stopped = false
    @Published var monthCost = 0.0
    @Published var detected: [ProviderConfig] = []

    let store: Store
    let policy = ActionPolicy()
    var target: NSRunningApplication?
    private var conversationID: Int?
    private var history: [HistoryEntry] = []
    private var tainted = false
    private var streamTask: Task<Void, Never>?
    private var actionTasks: [UUID: Task<Void, Never>] = [:]
    private var lastUserText = ""

    init() {
        let demo = CommandLine.arguments.contains("--demo")   // made-up mail only: the real memories and chats stay closed
        store = try! Store(path: demo ? ":memory:" : AppSettings.directory.appendingPathComponent("assistant.sqlite").path)
        monthCost = (try? store.monthCost()) ?? 0
        if settings.providers.isEmpty { Task { detected = await LLMClient().detectLocal() } }
    }

    var guardian: SensitivityGuard { SensitivityGuard(blockedApps: settings.blockedApps) }
    var provider: ProviderConfig? { settings.provider }
    var model: String { provider.map { settings.model(for: $0) } ?? "" }
    var modelKey: String { "\(provider?.id ?? "")/\(model)" }
    var capabilities: ModelCapabilities { provider.map { settings.capabilities(for: $0, model: model) } ?? ModelCapabilities() }
    var isLocal: Bool { provider?.isLocal(model: model) ?? true }

    // MARK: context

    func refreshContext(from app: NSRunningApplication?) {
        target = app
        snapshot = ContextCapture.snapshot(of: app)
        selection = ContextSelection()
        selection.windowText = (snapshot.selectedText ?? "").isEmpty
        notes = []
    }

    func captureScreenshot(region: Bool) {
        Task {
            do {
                let shot = region ? try await ContextCapture.captureRegion(blockedApps: settings.blockedApps)
                                  : (try await ContextCapture.captureWindow(pid: target?.processIdentifier ?? -1), nil)
                snapshot.screenshotPNG = shot.0
                snapshot.blockedAppVisible = shot.1
                snapshot.ocrText = ContextCapture.ocr(shot.0)
                selection.screenshot = true
                store.audit("capture", "\(region ? "region" : "window") \(shot.0.count) bytes, OCR \(snapshot.ocrText?.count ?? -1) chars, blockedVisible=\(shot.1 ?? "-")")
            } catch { self.error = error.localizedDescription }
        }
    }

    // MARK: chat

    func send() {
        let text = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !text.isEmpty, !streaming else { return }
        input = ""
        if text.hasPrefix("/remember ") {
            let content = String(text.drop { $0 != " " }.dropFirst())
            _ = try? store.addMemory(content, source: "user-command", status: .approved)
            items.append(ChatItem(role: .assistant, text: "Saved to memory: \(content)", meta: "local"))
            return
        }
        guard let p = provider else { error = "No AI is connected. Add one in Settings > AI."; return }
        ask(text, connection: p, model: model)
    }

    /// Fail-closed gate for any model call. Returns an error message or nil.
    private func gate(_ p: ProviderConfig, _ m: String) -> String? {
        if stopped || policy.stopped { return "Emergency stop is on. Press Resume." }
        if m.isEmpty { return "Set a model ID for \(p.name) in Settings." }
        if streaming { return "The previous reply is still in progress." }
        guard !p.isLocal(model: m) else { return nil }
        if settings.prices["\(p.id)/\(m)"] == nil {
            return "No price is set for this external model, so the cost limit cannot be enforced. Enter the $/1M token prices in Settings > AI."
        }
        if monthCost >= settings.monthlyBudgetUSD {
            return String(format: "The monthly cost limit ($%.2f) was reached, so external AI calls are blocked.", settings.monthlyBudgetUSD)
        }
        return nil
    }

    func ask(_ text: String, connection p: ProviderConfig, model m: String) {
        error = nil
        if let why = gate(p, m) { error = why; return }
        let external = !p.isLocal(model: m)
        let caps = settings.capabilities(for: p, model: m)
        lastUserText = text
        var ctx = ContextComposer.prepare(snapshot, selection: selection, external: external, guardian: guardian, visionCapable: caps.vision)
        if !settings.allowExternalScreenshots && external && ctx.imagePNG != nil {
            ctx.imagePNG = nil; ctx.notes.append("The screenshot was not sent to the external AI. You can allow it in Settings > Privacy.")
        }
        notes = ctx.notes
        let memories = (try? store.searchMemories(text)) ?? []
        if ctx.tainted || !memories.isEmpty { tainted = true }
        let built = ContextComposer.messages(history: [], userText: text, context: ctx, memories: memories)
        history.append(HistoryEntry(message: built.last!.withoutImage, plainText: text, externalSafe: external || ctx.text == nil))
        items.append(ChatItem(role: .user, text: text, meta: ctx.text == nil ? "" : "Screen context included"))
        selection.screenshot = false   // a screenshot is sent once, never silently re-sent
        var outgoing = messages(for: p, model: m)
        outgoing[outgoing.count - 1].imagePNG = ctx.imagePNG
        stream(p, m, outgoing, memories: memories.count)
    }

    /// System rules + history, with local-only context stripped for external models and trimmed to the context window.
    private func messages(for p: ProviderConfig, model m: String) -> [ChatMessage] {
        let external = !p.isLocal(model: m)
        var stripped = 0
        let hist = history.map { e -> ChatMessage in
            guard external, !e.externalSafe else { return e.message }
            stripped += 1
            return ChatMessage(role: e.message.role, text: e.plainText)
        }
        if stripped > 0 { notes.append("\(stripped) context item(s) collected for a local model were not sent to external AI") }
        let fitted = TokenBudget.fit([ChatMessage(role: .system, text: PromptGuard.systemRules)] + hist,
                                     caps: settings.capabilities(for: p, model: m))
        if fitted.dropped > 0 { notes.append("Left out \(fitted.dropped) older message(s) that did not fit the context window") }
        return fitted.messages
    }

    private func stream(_ p: ProviderConfig, _ m: String, _ messages: [ChatMessage], memories: Int) {
        if conversationID == nil { conversationID = try? store.newConversation(title: String(lastUserText.prefix(40))) }
        let chars = messages.map(\.text.count).reduce(0, +)
        store.audit(p.isLocal(model: m) ? "send-local" : "send-external",
                    "\(p.name)/\(m): \(chars) chars, image=\(messages.last?.imagePNG != nil), memories=\(memories), notes=\(notes.joined(separator: "; "))")
        if let id = conversationID, messages.last?.role == .user {
            _ = try? store.addMessage(conversation: id, role: "user", content: lastUserText, provider: p.id, model: m)
        }
        streaming = true
        items.append(ChatItem(role: .assistant, text: "", meta: "\(p.name) · \(m)"))
        let index = items.count - 1
        let key = p.needsKey ? Keychain.load(account: p.id) : nil
        let caps = settings.capabilities(for: p, model: m)
        streamTask = Task {
            var input: Int?, output: Int?
            do {
                for try await event in LLMClient().stream(p, model: m, messages: messages, apiKey: key, capabilities: caps) {
                    switch event {
                    case .text(let t): items[index].text += t
                    case .usage(let i, let o): input = i ?? input; output = o ?? output
                    default: break
                    }
                }
                // Cancelling the consumer ends the stream without an error: check explicitly so a
                // stopped reply never proposes actions.
                if Task.isCancelled { cancelled(index, p, m, chars: chars) } else { finish(index, p, m, chars: chars, input: input, output: output) }
            } catch is CancellationError {
                cancelled(index, p, m, chars: chars)
            } catch {
                self.error = error.localizedDescription
                items[index].meta += " · failed"
            }
            streaming = false
        }
    }

    private func cancelled(_ index: Int, _ p: ProviderConfig, _ m: String, chars: Int) {
        items[index].meta += " · stopped (action proposals ignored)"
        recordCost(p, m, input: nil, output: nil, chars: chars, replyChars: items[index].text.count)
    }

    private func finish(_ index: Int, _ p: ProviderConfig, _ m: String, chars: Int, input: Int?, output: Int?) {
        let reply = items[index].text
        history.append(HistoryEntry(message: ChatMessage(role: .assistant, text: reply), plainText: reply, externalSafe: true))
        if let id = conversationID {
            _ = try? store.addMessage(conversation: id, role: "assistant", content: reply, provider: p.id, model: m,
                                      inputTokens: input, outputTokens: output)
        }
        if let i = input, let o = output { items[index].meta += " · tokens \(i)/\(o)" }
        if let cost = recordCost(p, m, input: input, output: output, chars: chars, replyChars: reply.count) {
            items[index].meta += String(format: " · $%.4f%@", cost, input == nil ? " (estimated)" : "")
        }
        propose(ActionParser.parse(reply), connectionID: p.id)
    }

    /// Records cost for external models. Missing usage is estimated from characters, never counted as zero.
    @discardableResult
    private func recordCost(_ p: ProviderConfig, _ m: String, input: Int?, output: Int?, chars: Int, replyChars: Int) -> Double? {
        guard !p.isLocal(model: m), let price = settings.prices["\(p.id)/\(m)"] else { return nil }
        let i = input ?? chars / 2, o = output ?? replyChars / 2
        let cost = price.cost(input: i, output: o)
        store.audit("cost", String(cost)); monthCost += cost
        return cost
    }

    /// Claude for websites keeps to the same emergency stop and monthly limit.
    func whyNoClaude() -> String? {
        if stopped || policy.stopped { return "Emergency stop is on. Press Resume first." }
        guard AppDefaults.store.bool(forKey: MailViewModel.webClaudeKey), Keychain.load(account: ClaudeBrowseBrain.account) != nil else { return "Claude is turned off in Settings, so I stopped." }
        guard monthCost >= settings.monthlyBudgetUSD else { return nil }
        return String(format: "Your monthly limit for outside AI ($%.2f) is reached, so I stopped. You can change it in Settings.", settings.monthlyBudgetUSD)
    }
    func countClaude(_ input: Int, _ output: Int) {
        let price = settings.prices["\(ClaudeBrowseBrain.account)/\(ClaudeBrowseBrain.model)"] ?? ClaudeBrowseBrain.price, cost = price.cost(input: input, output: output)
        store.audit("cost", String(cost)); monthCost += cost
    }

    func retry(with p: ProviderConfig) {
        if let last = history.last, last.message.role == .user { history.removeLast() }
        ask(lastUserText, connection: p, model: settings.model(for: p))
    }

    func stopStreaming() { streamTask?.cancel() }

    func newConversation() {
        stopStreaming(); items = []; history = []; tainted = false; conversationID = nil
        pending = []; pendingToolResults = []; notes = []
    }

    func saveAsMemory(_ item: ChatItem) {
        // AI-written text is a suggestion until approved in Settings > Memory.
        _ = try? store.addMemory(item.text, source: "chat:\(item.meta)", status: .pending)
        notes.append("Saved as a memory candidate. Approve it in Settings > AI > Memory before it is used.")
    }

    // MARK: actions

    private func propose(_ actions: [ProposedAction], connectionID: String) {
        for action in actions {
            switch policy.decide(action, mode: settings.mode, tainted: tainted) {
            case .deny(let why):
                store.audit("action-denied", "\(action.summary): \(why)")
                items.append(ChatItem(role: .assistant, text: "Proposed action not run: \(why)", meta: action.summary))
            case .needsApproval: pending.append(PendingAction(action: action, connectionID: connectionID))
            case .autoRun: execute(action, approvedBy: "auto", connectionID: connectionID)
            }
        }
    }

    func approve(_ p: PendingAction) { pending.removeAll { $0 == p }; execute(p.action, approvedBy: "user", connectionID: p.connectionID) }

    func reject(_ p: PendingAction) {
        pending.removeAll { $0 == p }
        store.audit("action-rejected", p.action.summary)
    }

    private func execute(_ action: ProposedAction, approvedBy: String, connectionID: String) {
        guard !policy.stopped else { error = "Emergency stop is on."; return }
        policy.recordExecution()
        store.audit("action-start", "\(action.summary) (approved by: \(approvedBy))")
        let servers = settings.mcpServers, guardian = guardian, target = target, policy = policy
        let id = UUID()
        actionTasks[id] = Task {
            defer { actionTasks[id] = nil }
            do {
                let result = try await Executor.run(action, target: target, policy: policy, guardian: guardian, mcpServers: servers)
                guard !Task.isCancelled, !policy.stopped else { store.audit("action-result-dropped", "stopped"); return }
                store.audit("action-done", action.summary)
                items.append(ChatItem(role: .assistant, text: "Done: \(action.summary)", meta: "action"))
                if let result { handleToolResult(result, from: action, connectionID: connectionID) }
            } catch {
                store.audit("action-failed", "\(action.summary): \(error.localizedDescription)")
                self.error = error.localizedDescription
            }
        }
    }

    /// Tool output is untrusted and may contain private data (NAS files…): it goes only to the connection
    /// that proposed the call, and to an external one only after a second approval.
    private func handleToolResult(_ result: String, from action: ProposedAction, connectionID: String) {
        guard let p = settings.providers.first(where: { $0.id == connectionID }) else { return }
        var text = String(result.prefix(ContextComposer.maxChars))
        if case .redacted(let clean, _) = guardian.scan(text: text) { text = clean }
        let pendingResult = PendingToolResult(text: text, action: action, connectionID: connectionID)
        if p.isLocal(model: settings.model(for: p)) { sendToolResult(pendingResult) } else { pendingToolResults.append(pendingResult) }
    }

    func sendToolResult(_ r: PendingToolResult) {
        pendingToolResults.removeAll { $0 == r }
        guard let p = settings.providers.first(where: { $0.id == r.connectionID }) else { return }
        let m = settings.model(for: p)
        if let why = gate(p, m) { error = why; store.audit("tool-result-blocked", why); return }
        tainted = true
        let wrapped = PromptGuard.wrap(r.text, source: r.action.summary) + "\n\nContinue your answer based on the tool result above."
        history.append(HistoryEntry(message: ChatMessage(role: .user, text: wrapped), plainText: "(tool result)", externalSafe: true))
        items.append(ChatItem(role: .user, text: "(tool result sent, \(r.text.count) characters)", meta: r.action.summary))
        stream(p, m, messages(for: p, model: m), memories: 0)
    }

    func discardToolResult(_ r: PendingToolResult) {
        pendingToolResults.removeAll { $0 == r }
        store.audit("tool-result-discarded", r.action.summary)
    }

    // MARK: emergency stop

    func emergencyStop() {
        policy.emergencyStop(); stopped = true
        stopStreaming()
        actionTasks.values.forEach { $0.cancel() }
        pending.removeAll(); pendingToolResults.removeAll()
        store.audit("emergency-stop", "Emergency stop by the user")
    }

    func resume() { policy.resume(); stopped = false; store.audit("resume", "Emergency stop cleared") }

    // MARK: audit of security-relevant settings

    private func auditSettingsChange(from old: AppSettings) {
        let s = settings
        if old.mode != s.mode { store.audit("setting", "mode \(old.mode.rawValue) → \(s.mode.rawValue)") }
        if old.selectedProvider != s.selectedProvider { store.audit("setting", "connection \(old.selectedProvider) → \(s.selectedProvider)") }
        if old.blockedApps != s.blockedApps { store.audit("setting", "blocked apps \(old.blockedApps.count) → \(s.blockedApps.count)") }
        if old.mcpServers != s.mcpServers { store.audit("setting", "MCP servers \(s.mcpServers.map(\.name))") }
        if old.providers != s.providers { store.audit("setting", "connection list \(s.providers.map { "\($0.name)=\($0.baseURL.host ?? "")" })") }
        if old.allowExternalScreenshots != s.allowExternalScreenshots { store.audit("setting", "external screenshots \(s.allowExternalScreenshots)") }
        if old.monthlyBudgetUSD != s.monthlyBudgetUSD { store.audit("setting", "monthly limit \(s.monthlyBudgetUSD)") }
    }
}

extension ChatMessage {
    var withoutImage: ChatMessage { ChatMessage(role: role, text: text) }
}
