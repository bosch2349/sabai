import AssistantCore
import SwiftUI

struct SettingsView: View {
    @ObservedObject var model: AssistantModel
    @ObservedObject var mail: MailViewModel
    @ObservedObject var code: CodeViewModel
    let phone: PhoneLink

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            if let notice = model.settings.notice { Text(verbatim: notice).font(.callout).foregroundStyle(Color.sabaiAmber) }
            tabs
        }
        .padding()
        .frame(minWidth: 680, minHeight: 480)
    }

    private var tabs: some View {
        TabView(selection: $model.settingsTab) {
            GmailTab(mail: mail, showDisconnect: !mail.backend.isDemo).tabItem { Text("Gmail") }.tag(SettingsTab.gmail)
            AlertsTab(mail: mail).tabItem { Text("Alerts") }.tag(SettingsTab.alerts)
            AITab(model: model).tabItem { Text("AI") }.tag(SettingsTab.ai)
            PrivacySettingsTab(model: model).tabItem { Text("Privacy") }.tag(SettingsTab.privacy)
            if phone.available { PhoneTab(phone: phone).tabItem { Text("iPhone") }.tag(SettingsTab.phone) }
            AdvancedTab(model: model, code: code).tabItem { Text("Advanced") }.tag(SettingsTab.advanced)
        }
    }
}

enum SettingsTab { case gmail, alerts, ai, privacy, phone, advanced }

/// The switch at the top of a tab that holds more than one page.
private struct PagePicker<Page: Hashable>: View {
    @Binding var page: Page
    let pages: [(Page, LocalizedStringKey)]

    var body: some View {
        Picker("Page", selection: $page) { ForEach(pages, id: \.0) { Text($0.1).tag($0.0) } }
            .pickerStyle(.segmented).labelsHidden().fixedSize().frame(maxWidth: .infinity).padding(.top, 8)
    }
}

struct AITab: View {
    enum Page { case connections, memory, usage }
    @ObservedObject var model: AssistantModel
    @State var page = Page.connections

    var body: some View {
        VStack(spacing: 8) {
            PagePicker(page: $page, pages: [(.connections, "Connections"), (.memory, "Memory"), (.usage, "Usage")])
            switch page {
            case .connections: ConnectionsTab(model: model).padding([.horizontal, .bottom])
            case .memory: MemoryTab(model: model).padding([.horizontal, .bottom])
            case .usage: UsageTab(model: model)
            }
        }
    }
}

struct PrivacySettingsTab: View {
    enum Page { case privacy, permissions }
    @ObservedObject var model: AssistantModel
    @State var page = Page.privacy

    var body: some View {
        VStack(spacing: 8) {
            PagePicker(page: $page, pages: [(.privacy, "Privacy"), (.permissions, "Permissions")])
            switch page {
            case .privacy: PrivacyTab(model: model)
            case .permissions: PermissionsTab()
            }
        }
    }
}

struct AdvancedTab: View {
    enum Page { case activity, tools, code }
    @ObservedObject var model: AssistantModel
    @ObservedObject var code: CodeViewModel
    @State var page = Page.activity

    var body: some View {
        VStack(spacing: 8) {
            PagePicker(page: $page, pages: [(.activity, "Activity log"), (.tools, "Tools (MCP)")] + (code.installed ? [(.code, "Code")] : []))
            switch page {
            case .activity: ActivityTab(model: model).padding([.horizontal, .bottom])
            case .tools: MCPTab(model: model).padding([.horizontal, .bottom])
            case .code: CodeTab(code: code)
            }
        }
    }
}

/// Which Google account Sabai reads, and the way to take its sign-in off this Mac.
struct GmailTab: View {
    @ObservedObject var mail: MailViewModel
    let showDisconnect: Bool   // not in the demo, except in the screenshots
    @State private var asking: Bool

    init(mail: MailViewModel, showDisconnect: Bool, asking: Bool = false) {
        self.mail = mail; self.showDisconnect = showDisconnect; _asking = State(initialValue: asking)
    }

    var body: some View {
        Form {
            Section {
                if showDisconnect, let address = mail.savedAccount {
                    LabeledContent(mail.account == nil ? "Sign-in saved for" : "Connected to") { Text(verbatim: address).textSelection(.enabled) }
                    if asking { confirmation } else { Button("Disconnect Gmail", role: .destructive) { asking = true } }
                } else {
                    Text("Not connected to Gmail.").foregroundStyle(.secondary)
                }
                if let error = mail.disconnectError { Text(verbatim: error).font(.callout).foregroundStyle(Color.sabaiAmber) }
                Link("Manage access in your Google Account", destination: URL(string: "https://myaccount.google.com/permissions")!)
            }
            RepliesSection(mail: mail)
        }
        .formStyle(.grouped)
    }

    private var confirmation: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("Sabai removes its Google sign-in from this Mac. Your mail is not changed. Saved tasks and alerts stay on this Mac.")
            if mail.watchOff { Text("The earlier Sabai mail watch on this Mac also stops working.") }
            HStack {
                Button("Disconnect", role: .destructive) { asking = false; mail.disconnectGmail() }
                Button("Cancel") { asking = false }.keyboardShortcut(.defaultAction)   // Return must not disconnect
            }
        }
    }
}

/// The iPhone link: what goes to iCloud is said before it is turned on, and turning it off deletes it there.
struct PhoneTab: View {
    @ObservedObject var phone: PhoneLink
    @State private var asking: Bool

    init(phone: PhoneLink, asking: Bool = false) { self.phone = phone; _asking = State(initialValue: asking) }

    var body: some View {
        Form {
            Section {
                switch phone.state {
                case .off: if asking { agreement } else { off }
                case .turningOn: ProgressView("Turning on…").controlSize(.small)
                case .on: on
                case .turningOff: ProgressView("Deleting from your iCloud…").controlSize(.small)
                }
                if let notice = phone.notice { Text(verbatim: notice).font(.callout).foregroundStyle(Color.sabaiAmber) }
                if phone.leftovers, phone.state == .off {
                    Text("Some items may still be in your iCloud. Sabai keeps trying to delete them while it is open.").font(.callout).foregroundStyle(Color.sabaiAmber)
                }
            }
        }
        .formStyle(.grouped)
    }

    private var off: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("See your news, approve drafts and ask Sabai from your iPhone. The link is off.")
            Button("Turn on…") { asking = true }
        }
    }

    private var agreement: some View {
        VStack(alignment: .leading, spacing: 12) {
            Text("Before you turn it on").font(.headline)
            point("What goes to your iCloud", "News of the day, drafts and events that wait for your approval, your questions and the answers. They can contain text from your mail and calendar.")
            point("What never goes", "Your whole mailbox and your Google sign-in.")
            point("Who can read it", "We cannot. Apple stores it encrypted and holds the keys, unless you use Advanced Data Protection. The kind, state and time of an item are not end-to-end encrypted even then.")
            point("How long it stays", "One day. Older items are deleted when Sabai is next open on your Mac or iPhone. Turning the link off deletes everything.")
            HStack {
                Button("Agree and turn on") { asking = false; Task { await phone.turnOn() } }
                Button("Not now") { asking = false }.keyboardShortcut(.defaultAction)   // Return must not agree
            }
        }
    }

    private func point(_ title: LocalizedStringKey, _ text: LocalizedStringKey) -> some View {
        VStack(alignment: .leading, spacing: 2) { Text(title).fontWeight(.medium); Text(text).foregroundStyle(.secondary) }
            .fixedSize(horizontal: false, vertical: true).accessibilityElement(children: .combine)
    }

    private var on: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text("The link is on. In your iCloud now: ^[\(phone.count) item](inflect: true).")
            Text("Each item is deleted after one day.").foregroundStyle(.secondary)
            Button("Turn off and delete", role: .destructive) { Task { await phone.turnOff() } }
        }
    }
}

extension PhoneLink {
    /// For the demo.
    static func samples() -> [LinkItem] {
        [LinkItem(kind: .news, title: "StreamBox trial ends in 2 days", body: "After that it renews at the regular price."),
         LinkItem(kind: .approval, title: "Reply to Mina", body: "Hi Mina, Friday works for me.", effect: "Sample only. Nothing is saved.")]
    }
}

/// BYOLLM: the user connects any LLM with connector kind + Base URL + (API Key) + Model ID.
struct ConnectionsTab: View {
    @ObservedObject var model: AssistantModel
    @State private var editingID = ""

    var body: some View {
        HStack(alignment: .top, spacing: 12) {
            VStack(alignment: .leading) {
                List(model.settings.providers, selection: $editingID) { c in
                    VStack(alignment: .leading) {
                        Text(c.name)
                        Text(c.isLocal ? "Local" : "External").font(.caption2).foregroundStyle(c.isLocal ? .green : .orange)
                    }.tag(c.id)
                }
                .frame(width: 190)
                Menu("Add connection") {
                    ForEach(ProviderConfig.templates) { t in
                        Button(t.name) { editingID = model.settings.addConnection(t) }
                    }
                }
                ForEach(model.detected) { d in
                    Button("Found: add \(d.name)") { editingID = model.settings.addConnection(d) }.controlSize(.small)
                }
            }
            if let i = model.settings.providers.firstIndex(where: { $0.id == editingID }) {
                ConnectionEditor(model: model, index: i, onDelete: { editingID = "" }).id(editingID)
            } else {
                Text("Pick a connection on the left, or use Add connection to connect an AI.\nSabai chats with the built-in Mac model by default. Your keys and data never go through our servers.")
                    .foregroundStyle(.secondary).frame(maxWidth: .infinity, maxHeight: .infinity)
            }
        }
        .onAppear { editingID = model.settings.selectedProvider }
    }
}

struct ConnectionEditor: View {
    @ObservedObject var model: AssistantModel
    let index: Int
    var onDelete: () -> Void
    @State private var keyInput = ""
    @State private var status = ""
    @State private var available: [String] = []
    @State private var endpoint = ""
    @State private var priceIn = ""
    @State private var priceOut = ""

    var c: ProviderConfig { model.settings.providers[index] }
    var conn: Binding<ProviderConfig> { $model.settings.providers[index] }
    var modelID: Binding<String> { Binding(get: { model.settings.model(for: c) }, set: { model.settings.models[c.id] = $0 }) }
    var key: String { "\(c.id)/\(model.settings.model(for: c))" }
    var caps: Binding<ModelCapabilities> {
        Binding(get: { model.settings.capabilities[key] ?? ModelCapabilities() }, set: { model.settings.capabilities[key] = $0 })
    }

    var body: some View {
        Form {
            TextField("Name", text: conn.name)
            Picker("Connector", selection: conn.format) {
                ForEach(ConnectorRegistry.all, id: \.kind) { Text($0.displayName).tag($0.kind) }
            }
            HStack { TextField("Base URL", text: $endpoint).onSubmit(saveEndpoint); Button("Save", action: saveEndpoint) }
            Toggle("My device or network (this Mac, home NAS, company network): treat as local", isOn: conn.isLocal)
            Toggle("API key required", isOn: conn.needsKey)
            if c.needsKey {
                HStack {
                    SecureField(Keychain.load(account: c.id) == nil ? "API key (saved in the Keychain)" : "Saved · type to replace", text: $keyInput)
                    Button("Save") { status = Keychain.save(keyInput, account: c.id) ? "Saved in the Keychain" : "Save failed"; keyInput = "" }
                        .disabled(keyInput.isEmpty)
                }
                Text("ChatGPT and Claude subscriptions do not include API access. Use an API key from the provider's console.").font(.caption).foregroundStyle(.secondary)
            }
            HStack { TextField("Model ID", text: modelID); Button("List models", action: loadModels) }
            if !available.isEmpty {
                Picker("Models found", selection: modelID) { ForEach(available, id: \.self) { Text($0).tag($0) } }
            }
            Section("Model features (defaults are the safe side)") {
                Toggle("Image input (vision)", isOn: caps.vision)
                Toggle("Streaming", isOn: caps.streaming)
                TextField("Context window (tokens)", value: caps.contextTokens, format: .number)
                TextField("Max output (tokens)", value: caps.maxOutputTokens, format: .number)
                TextField("Output limit field name", text: conn.maxTokensField)
                HStack {
                    Button("Detect features (Ollama)", action: probe)
                    Button("Test connection", action: testConnection)
                }
            }
            if !c.isLocal(model: model.settings.model(for: c)) {
                HStack {
                    TextField("Input $/1M", text: $priceIn); TextField("Output $/1M", text: $priceOut)
                    Button("Save price", action: savePrice)
                }
                Text("External models need a price before they can be used (this protects your cost limit). Enter the values from the provider's price page.").font(.caption).foregroundStyle(.secondary)
            }
            HStack {
                Button("Use this connection") { model.settings.selectedProvider = c.id }
                Spacer()
                Button("Delete connection", role: .destructive) {
                    Keychain.delete(account: c.id)
                    let id = c.id
                    onDelete()
                    model.settings.providers.removeAll { $0.id == id }
                    if model.settings.selectedProvider == id { model.settings.selectedProvider = model.settings.providers.first?.id ?? "" }
                }
            }
            if !status.isEmpty { Text(status).font(.caption).textSelection(.enabled) }
        }
        .onAppear {
            endpoint = c.baseURL.absoluteString
            let price = model.settings.prices[key]
            priceIn = price.map { String($0.inputPerMillion) } ?? ""
            priceOut = price.map { String($0.outputPerMillion) } ?? ""
        }
    }

    func saveEndpoint() {
        guard let url = URL(string: endpoint.trimmingCharacters(in: .whitespaces)), ["http", "https"].contains(url.scheme ?? ""),
              url.host != nil else { status = "Enter an http:// or https:// address"; return }
        model.settings.providers[index].baseURL = url
        status = "Base URL saved"
    }

    func savePrice() {
        guard let i = Double(priceIn), let o = Double(priceOut) else { status = "Enter numbers"; return }
        model.settings.prices[key] = ModelPrice(inputPerMillion: i, outputPerMillion: o); status = "Price saved"
    }

    func loadModels() {
        status = "Loading…"
        let conn = c
        Task {
            do { available = try await LLMClient().listModels(conn, apiKey: Keychain.load(account: conn.id)); status = "\(available.count) model(s)" }
            catch { status = error.localizedDescription }
        }
    }

    func probe() {
        let conn = c, m = model.settings.model(for: c), k = key
        Task {
            if let found = await LLMClient().probeOllama(conn, model: m) {
                var merged = model.settings.capabilities[k] ?? ModelCapabilities()
                merged.vision = found.vision; merged.contextTokens = found.contextTokens
                model.settings.capabilities[k] = merged
                status = "Detected: vision \(found.vision ? "supported" : "not supported"), context \(found.contextTokens) tokens"
            } else { status = "Could not detect (not Ollama, or no reply). Enter the values yourself." }
        }
    }

    /// Sends one tiny prompt. For external models this costs a few tokens (user clicked it).
    func testConnection() {
        status = "Testing…"
        let conn = c, m = model.settings.model(for: c), cap = caps.wrappedValue
        Task {
            var reply = ""
            do {
                let msgs = [ChatMessage(role: .user, text: "Reply with the single word: OK")]
                var small = cap; small.maxOutputTokens = 16
                for try await e in LLMClient().stream(conn, model: m, messages: msgs, apiKey: Keychain.load(account: conn.id), capabilities: small) {
                    if case .text(let t) = e { reply += t }
                }
                status = "Connected: \(reply.prefix(40))"
                model.store.audit("connection-test", "\(conn.name)/\(m) ok")
            } catch { status = "Connection failed: \(error.localizedDescription)" }
        }
    }
}

struct MemoryTab: View {
    @ObservedObject var model: AssistantModel
    @State private var memories: [Memory] = []
    @State private var newText = ""
    @State private var query = ""

    var body: some View {
        VStack(alignment: .leading) {
            HStack {
                TextField("New memory (typed by you = approved)", text: $newText)
                Button("Add") { _ = try? model.store.addMemory(newText, source: "settings", status: .approved); newText = ""; reload() }
                    .disabled(newText.isEmpty)
            }
            HStack {
                TextField("Search", text: $query).onSubmit(reload)
                Button("Search", action: reload)
            }
            List(memories) { m in
                HStack {
                    VStack(alignment: .leading) {
                        Text(m.content)
                        Text("\(m.status == .approved ? "Approved" : "Waiting for approval") · source \(m.source) · created \(m.createdAt.formatted()) · edited \(m.updatedAt.formatted())")
                            .font(.caption2).foregroundStyle(.secondary)
                    }
                    Spacer()
                    if m.status == .pending { Button("Approve") { try? model.store.updateMemory(m.id, status: .approved); reload() } }
                    Button("Delete", role: .destructive) { try? model.store.deleteMemory(m.id); model.store.audit("memory-delete", "\(m.id)"); reload() }
                }
            }
            Text("Memories are stored only on this Mac, and only approved ones are used. The Mail chat uses the Mac's built-in AI. If you choose an external AI in the small chat, memories that match your question are sent to it.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .onAppear(perform: reload)
    }

    func reload() {
        memories = query.isEmpty ? (try? model.store.memories()) ?? [] : (try? model.store.searchMemories(query, limit: 50)) ?? []
    }
}

/// The stronger brain for websites: what leaves the Mac, what it costs, and the user's own key.
struct ClaudeForWebsites: View {
    @Binding var isOn: Bool
    @State private var key = ""
    @State private var status = ""
    @State private var hasKey = Keychain.load(account: ClaudeBrowseBrain.account) != nil

    var body: some View {
        Toggle("Use Claude for tasks on websites", isOn: $isOn)
        Text("Claude can find its way on websites it has never seen, and can go all the way to the payment. Before a button that pays, Sabai shows you what the page says it costs and waits for your Yes. For each step, your request, your answers, and the address and text of the website page go to Anthropic, also what the page shows about you, such as where you live. Mailboxes, calendars, and pages that ask for a password or a card are never sent.").font(.callout).foregroundStyle(.secondary)
        if isOn {
            HStack {
                SecureField("Anthropic API key", text: $key, prompt: Text(hasKey ? "Saved. Paste a new one to replace it." : "Paste it here")).textFieldStyle(.roundedBorder)
                Button("Save") { Task { await save() } }.disabled(key.trimmingCharacters(in: .whitespaces).isEmpty)
                if hasKey { Button("Remove") { Keychain.delete(account: ClaudeBrowseBrain.account); hasKey = false; status = "Removed." } }
            }
            if !status.isEmpty { Text(verbatim: status).font(.callout) }
            Text("Anthropic charges your key for what is used; a Claude subscription does not include this. Sabai stops at your monthly limit in Settings. The key is kept in your Mac's Keychain.").font(.callout).foregroundStyle(.secondary)
        }
    }

    /// Listing the models costs nothing and shows whether the key works.
    private func save() async {
        let new = key.trimmingCharacters(in: .whitespacesAndNewlines)
        key = ""
        guard Keychain.save(new, account: ClaudeBrowseBrain.account) else { status = "The key could not be saved."; return }
        hasKey = true; status = "Saved. Checking…"
        guard let claude = ProviderConfig.templates.first(where: { $0.id == ClaudeBrowseBrain.account }) else { return }
        do { _ = try await LLMClient().listModels(claude, apiKey: new); status = "Saved. The key works." }
        catch LLMError.http(401, _) { status = "Anthropic did not accept this key. Please check it." }
        catch { status = "Saved, but I could not check it now." }
    }
}

struct PrivacyTab: View {
    @ObservedObject var model: AssistantModel
    @State private var newApp = ""
    @State private var signedOut = false
    @AppStorage(MailViewModel.webHelpKey, store: AppDefaults.store) private var webHelp = false
    @AppStorage(MailViewModel.webClaudeKey, store: AppDefaults.store) private var webClaude = false
    @AppStorage(MailViewModel.lastOpenedKey, store: AppDefaults.store) private var lastOpened = false

    var body: some View {
        Form {
            Section("Websites") {
                Toggle("Let Sabai do tasks on websites (trial)", isOn: $webHelp)
                Text("Try “Return the blue shoes”. Sabai works in a window of its own with the Mac's built-in AI, unless you choose Claude below, and asks before it sends anything. It leaves deleting, and without Claude also paying, to you when it recognizes the button. Some pages save a choice or a text the moment it is filled in, and Sabai cannot always see that. It can make mistakes, so read what it asks.").font(.callout).foregroundStyle(.secondary)
                if webHelp { ClaudeForWebsites(isOn: $webClaude) }
            }
            Section("Subscriptions you hardly use") {
                Toggle("Let Sabai check when you last opened your subscriptions", isOn: $lastOpened)
                Text("After reading your mail, or when you ask, Sabai looks for the last visit to their websites in Chrome, Edge, Brave or Arc, and the last day you opened their apps. It keeps none of it, and it does not leave your Mac.").font(.callout).foregroundStyle(.secondary)
            }
            Section("Websites you signed in to") {
                Text("When Sabai opens a website for you, you sign in once and stay signed in on this Mac, as in a browser. Sabai never reads or saves your password.").font(.callout).foregroundStyle(.secondary)
                HStack {
                    Button("Sign out of all websites") { Task { if !CommandLine.arguments.contains("--demo") { await WebSignIns.clear() }; signedOut = true } }
                    if signedOut { Text("Signed out.").foregroundStyle(.secondary) }
                }
            }
            .onAppear { signedOut = false }
            Toggle("Allow screenshots to be sent to external AI (always blocked when sensitive data is detected)", isOn: $model.settings.allowExternalScreenshots)
            Toggle("Show the floating bubble (when off, open the chat with the hotkey or menu bar)", isOn: $model.settings.showBubble)
            Section("Apps blocked from screen access (bundle ID)") {
                ForEach(model.settings.blockedApps.sorted(), id: \.self) { id in
                    HStack { Text(id); Spacer(); Button("Remove") { model.settings.blockedApps.remove(id) } }
                }
                HStack {
                    TextField("For example: com.example.bank", text: $newApp)
                    Button("Add") { model.settings.blockedApps.insert(newApp); newApp = "" }.disabled(newApp.isEmpty)
                    if let id = model.target?.bundleIdentifier {
                        Button("Add the last app (\(model.target?.localizedName ?? id))") { model.settings.blockedApps.insert(id) }
                    }
                }
            }
            Text("Password fields, card numbers (Luhn), national ID numbers, API keys, verification codes and private keys are hidden automatically before anything is sent outside. If the screen content cannot be judged, sending is blocked (fail-closed).")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct PermissionsTab: View {
    @State private var tick = 0

    var body: some View {
        Form {
            row("Accessibility (selected text, window text, typing)", AXIsProcessTrusted(),
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Accessibility")
            row("Screen & system audio recording (capture on request)", CGPreflightScreenCaptureAccess(),
                "x-apple.systempreferences:com.apple.preference.security?Privacy_ScreenCapture")
            row("Automation (browser URL, Finder selection)", nil,
                "x-apple.systempreferences:com.apple.preference.security?Privacy_Automation")
            Section("Hotkeys") {
                LabeledContent("Open or close", value: HotKeys.toggle.label)
                LabeledContent("Emergency stop", value: HotKeys.stop.label)
            }
            Button("Refresh status") { tick += 1 }
            Text("Sabai works without these permissions; only the matching feature is off. The microphone is never used.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
        .id(tick)
    }

    func row(_ title: String, _ granted: Bool?, _ url: String) -> some View {
        HStack {
            Image(systemName: granted == true ? "checkmark.circle.fill" : granted == false ? "xmark.circle" : "questionmark.circle")
                .foregroundStyle(granted == true ? .green : .secondary)
            Text(title)
            Spacer()
            Button("Open System Settings") { NSWorkspace.shared.open(URL(string: url)!) }
        }
    }
}

struct MCPTab: View {
    @ObservedObject var model: AssistantModel
    @State private var name = ""
    @State private var command = ""
    @State private var args = ""
    @State private var output = ""

    var body: some View {
        VStack(alignment: .leading) {
            List {
                ForEach(model.settings.mcpServers) { s in
                    HStack {
                        Text(s.name).bold(); Text("\(s.command) \(s.args.joined(separator: " "))").font(.caption.monospaced())
                        Spacer()
                        Button("List tools") { test(s) }
                        Button("Delete") { model.settings.mcpServers.removeAll { $0 == s } }
                    }
                }
            }
            HStack {
                TextField("Name (for example: files)", text: $name)
                TextField("Command (for example: npx)", text: $command)
                TextField("Arguments (separated by spaces)", text: $args)
                Button("Add") {
                    model.settings.mcpServers.append(MCPServerConfig(name: name, command: command, args: args.split(separator: " ").map(String.init)))
                    name = ""; command = ""; args = ""
                }.disabled(name.isEmpty || command.isEmpty)
            }
            Text("Register an MCP server here to search files on this PC or a NAS. Sabai's basic features work without one. Every MCP tool call runs only after your approval, and results are treated as untrusted data.")
                .font(.caption).foregroundStyle(.secondary)
            ScrollView { Text(output).font(.caption.monospaced()).textSelection(.enabled) }.frame(height: 100)
        }
    }

    func test(_ s: MCPServerConfig) {
        output = "Connecting…"
        Task.detached {
            let text: String
            do {
                let c = MCPClient(config: s); try c.start(); defer { c.stop() }
                text = try c.listTools().map { "\($0.name): \($0.description)" }.joined(separator: "\n")
            } catch { text = error.localizedDescription }
            await MainActor.run { output = text }
        }
    }
}

struct UsageTab: View {
    @ObservedObject var model: AssistantModel

    var body: some View {
        Form {
            LabeledContent("Estimated cost this month", value: String(format: "$%.4f", model.monthCost))
            TextField("Monthly cost limit (USD)", value: $model.settings.monthlyBudgetUSD, format: .number)
            Text("When the limit is reached, external AI calls are blocked. Local models are not limited. The estimate uses the token counts the provider reports and the prices you entered, so it can differ from the real bill. Also set a monthly limit in the provider's console.")
                .font(.caption).foregroundStyle(.secondary)
        }
        .formStyle(.grouped)
    }
}

struct ActivityTab: View {
    @ObservedObject var model: AssistantModel
    @State private var entries: [AuditEntry] = []

    var body: some View {
        VStack(alignment: .leading) {
            Button("Refresh") { entries = (try? model.store.auditLog()) ?? [] }
            Table(entries) {
                TableColumn("Time") { Text($0.at.formatted(date: .numeric, time: .standard)) }.width(150)
                TableColumn("Kind", value: \.kind).width(120)
                TableColumn("Detail", value: \.detail)
            }
        }
        .onAppear { entries = (try? model.store.auditLog()) ?? [] }
    }
}

/// Mac alerts for new mail (off until the user turns them on) and the senders they were turned off for.
struct AlertsTab: View {
    @ObservedObject var mail: MailViewModel

    var body: some View {
        Form {
            Section {
                Toggle("Mac alerts for trials ending, price changes and new payments", isOn: Binding(get: { mail.alertsOn }, set: { on in Task { await mail.setAlerts(on) } }))
                    .disabled(!mail.canAlert)
                Text("Sabai checks for new mail every 30 minutes while it is open. Mail about trials, price changes and payments shows on the Mail screen whether or not this is on; this switch only adds a Mac notification.")
                    .font(.caption).foregroundStyle(.secondary)
                if mail.watchOff {
                    Text("The earlier Sabai mail watch is already sending alerts for this data folder, so the app's own checks are off.").font(.caption).foregroundStyle(.secondary)
                }
                if let notice = mail.alertsNotice { Text(verbatim: notice).font(.callout).foregroundStyle(Color.sabaiAmber) }
            }
            Section("Senders with alerts turned off") {
                if mail.mutedDomains.isEmpty { Text("None.").foregroundStyle(.secondary) }
                ForEach(mail.mutedDomains, id: \.self) { domain in
                    HStack {
                        Text(verbatim: domain)
                        Spacer()
                        Button("Alert me again") { mail.unmute(domain) }
                    }
                }
            }
        }
        .formStyle(.grouped)
    }
}
