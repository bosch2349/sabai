import AppKit
import AssistantCore

/// Runs approved actions. Every path re-checks the emergency stop and the sensitivity guard.
enum Executor {
    enum ExecError: LocalizedError {
        case stopped, noAccessibility, noTarget, blocked(String), failed(String)
        var errorDescription: String? {
            switch self {
            case .stopped: return "Stopped by emergency stop."
            case .noAccessibility: return "Accessibility permission is missing, so text cannot be typed."
            case .noTarget: return "There is no app to type into."
            case .blocked(let r): return "Blocked: \(r)"
            case .failed(let m): return m
            }
        }
    }

    static let maxDuration: TimeInterval = 30
    static let terminals: Set<String> = ["com.apple.Terminal", "com.googlecode.iterm2", "dev.warp.Warp-Stable",
                                         "com.mitchellh.ghostty", "net.kovidgoyal.kitty", "io.alacritty", "com.github.wez.wezterm"]

    /// Returns text to feed back into the conversation (MCP results), or nil.
    static func run(_ action: ProposedAction, target: NSRunningApplication?, policy: ActionPolicy,
                    guardian: SensitivityGuard, mcpServers: [MCPServerConfig]) async throws -> String? {
        if policy.stopped { throw ExecError.stopped }
        switch action {
        case .copyToClipboard(let text):
            NSPasteboard.general.clearContents(); NSPasteboard.general.setString(text, forType: .string)
        case .openURL(let url):
            NSWorkspace.shared.open(url)
        case .openApp(let name):
            try openApp(name)
        case .typeText(let text):
            try await type(text, into: target, policy: policy, guardian: guardian)
        case .mcpCall(let server, let tool, let args):
            guard let cfg = mcpServers.first(where: { $0.name == server }) else { throw ExecError.failed("Unknown MCP server: \(server)") }
            let client = MCPClient(config: cfg)
            return try await withTaskCancellationHandler {
                try await Task.detached {
                    try client.start()
                    defer { client.stop() }
                    return try client.callTool(tool, argumentsJSON: args)
                }.value
            } onCancel: { client.stop() }    // emergency stop kills the server process
        }
        return nil
    }

    static func openApp(_ name: String) throws {
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/bin/open")
        proc.arguments = ["-a", name]
        try proc.run(); proc.waitUntilExit()
        if proc.terminationStatus != 0 { throw ExecError.failed("App not found: \(name)") }
    }

    static func type(_ text: String, into target: NSRunningApplication?, policy: ActionPolicy, guardian: SensitivityGuard) async throws {
        guard AXIsProcessTrusted() else { throw ExecError.noAccessibility }
        guard let target, !target.isTerminated else { throw ExecError.noTarget }
        target.activate()
        try await Task.sleep(nanoseconds: 350_000_000)
        let snap = ContextCapture.snapshot(of: target)          // re-check right before typing
        if case .block(let reason) = guardian.check(app: snap.bundleID, secureFieldFocused: snap.secureFieldFocused) {
            throw ExecError.blocked(reason)
        }
        if terminals.contains(snap.bundleID ?? "") && text.contains(where: { $0.isNewline }) {
            throw ExecError.blocked("Text with line breaks is not typed into a terminal (it could run commands)")
        }
        let start = Date()
        let units = Array(text.utf16)
        for chunkStart in stride(from: 0, to: units.count, by: 16) {
            if policy.stopped { throw ExecError.stopped }
            if Date().timeIntervalSince(start) > maxDuration { throw ExecError.failed("Time limit (\(Int(maxDuration)) s) exceeded") }
            if NSWorkspace.shared.frontmostApplication?.processIdentifier != target.processIdentifier {
                throw ExecError.failed("The target app left the front, so typing stopped.")
            }
            var chunk = Array(units[chunkStart..<min(chunkStart + 16, units.count)])
            for keyDown in [true, false] {
                let e = CGEvent(keyboardEventSource: nil, virtualKey: 0, keyDown: keyDown)
                e?.keyboardSetUnicodeString(stringLength: chunk.count, unicodeString: &chunk)
                e?.post(tap: .cghidEventTap)
            }
            try await Task.sleep(nanoseconds: 15_000_000)
        }
    }
}
