import AssistantCore
import SwiftUI

struct ChatView: View {
    @ObservedObject var model: AssistantModel
    var openSettings: () -> Void

    var body: some View {
        VStack(spacing: 0) {
            header
            modeBar
            Divider()
            ContextBar(model: model)
            Divider()
            messages
            if !model.pending.isEmpty || !model.pendingToolResults.isEmpty { approvals }
            if let error = model.error { errorBar(error) }
            inputBar
        }
        .frame(minWidth: 380, minHeight: 460)
    }

    private var header: some View {
        HStack(spacing: 8) {
            if model.settings.providers.isEmpty {
                Button("Connect an AI…", action: openSettings).buttonStyle(.borderedProminent)
            } else {
                Picker("", selection: $model.settings.selectedProvider) {
                    ForEach(model.settings.providers) { Text($0.name).tag($0.id) }
                }
                .labelsHidden().frame(width: 140)
                Text(model.model.isEmpty ? "No model set" : model.model).font(.caption).lineLimit(1).foregroundStyle(.secondary)
                Label(model.isLocal ? "Local" : "Sent outside", systemImage: model.isLocal ? "lock.laptopcomputer" : "icloud.and.arrow.up")
                    .font(.caption).foregroundStyle(model.isLocal ? .green : .orange)
                    .help(model.isLocal ? "Nothing leaves your device or network" : "Sent to \(model.provider?.name ?? "") servers")
            }
            Spacer()
            Button(action: openSettings) { Image(systemName: "gearshape") }.buttonStyle(.borderless)
        }
        .padding(.horizontal, 10).padding(.top, 28).padding(.bottom, 4)
    }

    private var modeBar: some View {
        HStack {
            Picker("", selection: $model.settings.mode) {
                ForEach(AssistantMode.allCases, id: \.self) { Text($0.rawValue).tag($0) }
            }
            .pickerStyle(.segmented).labelsHidden().frame(width: 230)
            .help("Ask: answers only · Assist: suggests how · Act: runs after approval · Auto: low-risk actions run automatically")
            Spacer()
            if model.stopped {
                Button("Resume") { model.resume() }
            } else {
                Button(role: .destructive) { model.emergencyStop() } label: { Label("Emergency stop", systemImage: "stop.circle.fill") }
                    .foregroundStyle(.red).help("Stop every reply and action now (⌥Esc)")
            }
        }
        .padding(.horizontal, 10).padding(.bottom, 6)
    }

    private var messages: some View {
        ScrollViewReader { proxy in
            ScrollView {
                LazyVStack(alignment: .leading, spacing: 10) {
                    if model.items.isEmpty { emptyState }
                    ForEach(model.items) { MessageRow(item: $0, model: model).id($0.id) }
                }
                .padding(10)
            }
            .onChange(of: model.items.last?.text) { _ in
                if let id = model.items.last?.id { proxy.scrollTo(id, anchor: .bottom) }
            }
        }
    }

    private var emptyState: some View {
        VStack(alignment: .leading, spacing: 6) {
            if model.settings.providers.isEmpty {
                Text("Connect an AI first").font(.headline)
                Text("With an API key, base URL and model ID you can connect any cloud, local, NAS or company AI.")
                    .font(.caption).foregroundStyle(.secondary)
                ForEach(model.detected) { d in
                    Button("Found on this Mac: connect \(d.name)") {
                        let id = model.settings.addConnection(d); model.settings.selectedProvider = id; openSettings()
                    }
                }
            } else {
                Text("How can I help?").font(.headline)
                Text("Try: summarize the email I'm reading · explain this error · translate the selected text").font(.caption).foregroundStyle(.secondary)
                Text("Save a memory: /remember text").font(.caption).foregroundStyle(.secondary)
            }
        }
    }

    private var approvals: some View {
        VStack(alignment: .leading, spacing: 8) {
            ForEach(model.pending) { ApprovalCard(pending: $0, model: model) }
            ForEach(model.pendingToolResults) { r in
                VStack(alignment: .leading, spacing: 4) {
                    Label("Send this tool result to the external AI (\(model.settings.providers.first { $0.id == r.connectionID }?.name ?? ""))?",
                          systemImage: "exclamationmark.shield.fill").foregroundStyle(.orange).font(.callout)
                    ScrollView { Text(r.text).font(.caption.monospaced()).textSelection(.enabled).frame(maxWidth: .infinity, alignment: .leading) }
                        .frame(maxHeight: 100)
                    HStack { Spacer(); Button("Discard") { model.discardToolResult(r) }; Button("Send to external AI") { model.sendToolResult(r) } }
                }
            }
        }
        .padding(8).background(.orange.opacity(0.08))
    }

    private func errorBar(_ error: String) -> some View {
        VStack(alignment: .leading, spacing: 4) {
            Text(error).font(.caption).foregroundStyle(.red).textSelection(.enabled)
            let others = model.settings.providers.filter { $0.id != model.provider?.id && !model.settings.model(for: $0).isEmpty }
            if !others.isEmpty {
                HStack {
                    Text("Retry with another model:").font(.caption)
                    ForEach(others) { p in Button(p.name) { model.retry(with: p) }.controlSize(.small) }
                }
            }
        }
        .padding(8).frame(maxWidth: .infinity, alignment: .leading).background(.red.opacity(0.06))
    }

    private var inputBar: some View {
        HStack(alignment: .bottom) {
            TextField("Ask something (Return to send)", text: $model.input, axis: .vertical)
                .textFieldStyle(.plain).lineLimit(1...6)
                .onSubmit { model.send() }
            if model.streaming {
                Button { model.stopStreaming() } label: { Image(systemName: "stop.fill") }.help("Stop the reply")
            } else {
                Button { model.send() } label: { Image(systemName: "arrow.up.circle.fill").font(.title2) }
                    .buttonStyle(.borderless).disabled(model.input.isEmpty)
            }
            Button { model.newConversation() } label: { Image(systemName: "square.and.pencil") }
                .buttonStyle(.borderless).help("New conversation")
        }
        .padding(10)
    }
}

/// Shows the complete payload that will run. No keyboard shortcut: approval is always a deliberate click.
struct ApprovalCard: View {
    let pending: PendingAction
    @ObservedObject var model: AssistantModel

    var body: some View {
        let a = pending.action
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: a.risk == .high ? "exclamationmark.triangle.fill" : "hand.raised.fill")
                    .foregroundStyle(a.risk == .high ? .red : .orange)
                Text(a.summary).font(.callout.bold())
                if case .typeText = a, let t = model.target?.localizedName { Text("→ \(t)").font(.caption) }
            }
            if case .openURL(let u) = a { Text("Host: \(u.host ?? "?")").font(.callout.bold()) }
            ForEach(a.warnings, id: \.self) { Text("⚠︎ \($0)").font(.caption).foregroundStyle(.red) }
            ScrollView {
                Text(payload(a)).font(.caption.monospaced()).textSelection(.enabled)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .frame(maxHeight: 120)
            HStack { Spacer(); Button("Reject") { model.reject(pending) }; Button("Approve") { model.approve(pending) } }
        }
    }

    func payload(_ a: ProposedAction) -> String {
        switch a {
        case .typeText(let t), .copyToClipboard(let t): return t
        case .openURL(let u): return u.absoluteString
        case .openApp(let n): return n
        case .mcpCall(let s, let t, let args): return "\(s)/\(t)\n\(args)"
        }
    }
}

struct MessageRow: View {
    let item: ChatItem
    @ObservedObject var model: AssistantModel

    var body: some View {
        VStack(alignment: item.role == .user ? .trailing : .leading, spacing: 2) {
            Text(item.text.isEmpty ? "…" : item.text)
                .textSelection(.enabled)
                .padding(8)
                .background(item.role == .user ? Color.accentColor.opacity(0.15) : Color.secondary.opacity(0.08))
                .clipShape(RoundedRectangle(cornerRadius: 8))
            HStack {
                if !item.meta.isEmpty { Text(item.meta).font(.caption2).foregroundStyle(.secondary) }
                if item.role == .assistant && !item.text.isEmpty {
                    Button("Save as memory candidate") { model.saveAsMemory(item) }.buttonStyle(.link).font(.caption2)
                    Button("Copy") {
                        NSPasteboard.general.clearContents(); NSPasteboard.general.setString(item.text, forType: .string)
                    }.buttonStyle(.link).font(.caption2)
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: item.role == .user ? .trailing : .leading)
    }
}

/// Shows exactly what will be sent and lets the user toggle each item.
struct ContextBar: View {
    @ObservedObject var model: AssistantModel

    var body: some View {
        let s = model.snapshot
        VStack(alignment: .leading, spacing: 4) {
            HStack {
                Image(systemName: s.screenshotPNG != nil && model.selection.screenshot ? "eye.fill" : "eye.slash")
                    .foregroundStyle(s.screenshotPNG != nil && model.selection.screenshot ? .orange : .secondary)
                    .help("Screen sharing status")
                Text(s.appName ?? "No app info").font(.caption.bold())
                if let t = s.windowTitle { Text(t).font(.caption).lineLimit(1).foregroundStyle(.secondary) }
                Spacer()
                Button("Capture window") { model.captureScreenshot(region: false) }.controlSize(.small)
                Button("Region") { model.captureScreenshot(region: true) }.controlSize(.small)
            }
            if !AXIsProcessTrusted() {
                Text("Accessibility permission is missing, so only the app name is read (Settings > Privacy > Permissions)").font(.caption2).foregroundStyle(.orange)
            }
            if s.secureFieldFocused {
                Text("A password field was detected, so screen context was not collected").font(.caption2).foregroundStyle(.red)
            }
            FlowToggles(model: model)
            ForEach(model.notes, id: \.self) { Text("• \($0)").font(.caption2).foregroundStyle(.orange) }
        }
        .padding(.horizontal, 10).padding(.vertical, 6)
    }
}

struct FlowToggles: View {
    @ObservedObject var model: AssistantModel

    var body: some View {
        let s = model.snapshot
        HStack(spacing: 10) {
            Toggle("App", isOn: $model.selection.appInfo)
            if s.url != nil { Toggle("URL", isOn: $model.selection.url) }
            if let t = s.selectedText, !t.isEmpty { Toggle("Selection \(t.count) chars", isOn: $model.selection.selection) }
            if s.documentPath != nil { Toggle("Document \(s.documentText?.count ?? 0) chars", isOn: $model.selection.document) }
            if let w = s.windowText { Toggle("Window text \(w.count) chars", isOn: $model.selection.windowText) }
            if s.screenshotPNG != nil { Toggle("Screenshot", isOn: $model.selection.screenshot) }
        }
        .toggleStyle(.checkbox).font(.caption)
    }
}
