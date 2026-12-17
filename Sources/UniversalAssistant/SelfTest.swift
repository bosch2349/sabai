import AppKit
import AssistantCore

/// `UniversalAssistant --selftest <dir>`: opens the UI, writes evidence (window list, rendered PNGs,
/// captured context) to <dir>, then quits. Rendering our own views needs no Screen Recording permission.
@MainActor
enum SelfTest {
    static func run(_ d: AppDelegate, dir: URL) {
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        let target = NSWorkspace.shared.frontmostApplication
        d.toggle()
        d.openSettings()
        if let mock = ProcessInfo.processInfo.environment["UA_SELFTEST_MOCK"] {   // e.g. http://127.0.0.1:18999/v1
            let p = ProviderConfig(id: "mock", name: "Mock", format: .openAI, baseURL: URL(string: mock)!, needsKey: false, isLocal: true)
            let id = d.model.settings.addConnection(p)
            d.model.settings.selectedProvider = id
            d.model.settings.models[id] = "with-action"
            d.model.settings.mode = .act
            d.model.input = "Type a reply draft into the mail window"
            d.model.send()
        }
        DispatchQueue.main.asyncAfter(deadline: .now() + 2.5) {
            var report: [String: Any] = [
                "accessibilityTrusted": AXIsProcessTrusted(),
                "screenCapturePreflight": CGPreflightScreenCaptureAccess(),
                "frontmostAtLaunch": target?.bundleIdentifier ?? "-",
                "windows": windows(),
            ]
            let s = ContextCapture.snapshot(of: target)
            report["context"] = ["app": s.appName ?? "-", "title": s.windowTitle ?? "-", "url": s.url ?? "-",
                                 "selectedChars": s.selectedText?.count ?? 0, "windowTextChars": s.windowText?.count ?? 0,
                                 "secureField": s.secureFieldFocused]
            render(d.panel, to: dir.appendingPathComponent("panel.png"))
            render(d.bubble, to: dir.appendingPathComponent("bubble.png"))
            if let w = d.settingsWindow { render(w, to: dir.appendingPathComponent("settings.png")) }
            report["chat"] = d.model.items.map { "\($0.role.rawValue): \($0.text) [\($0.meta)]" }
            report["pendingActions"] = d.model.pending.map(\.action.summary)
            report["detectedLocal"] = d.model.detected.map(\.name)
            report["connections"] = d.model.settings.providers.map(\.name)
            report["error"] = d.model.error ?? "-"
            report["storedMessages"] = (try? d.model.store.searchMessages("reply"))?.count ?? -1
            report["audit"] = ((try? d.model.store.auditLog()) ?? []).map { "\($0.kind): \($0.detail)" }
            let data = try? JSONSerialization.data(withJSONObject: report, options: [.prettyPrinted, .sortedKeys])
            try? data?.write(to: dir.appendingPathComponent("selftest.json"))
            NSApp.terminate(nil)
        }
    }

    static func windows() -> [[String: Any]] {
        let pid = ProcessInfo.processInfo.processIdentifier
        let list = CGWindowListCopyWindowInfo([.optionOnScreenOnly], kCGNullWindowID) as? [[String: Any]] ?? []
        return list.filter { ($0[kCGWindowOwnerPID as String] as? Int32) == pid }.map {
            ["layer": $0[kCGWindowLayer as String] ?? -1, "bounds": $0[kCGWindowBounds as String] ?? [:]]
        }
    }

    static func render(_ window: NSWindow, to url: URL) {
        guard let view = window.contentView?.superview ?? window.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds) else { return }
        view.cacheDisplay(in: view.bounds, to: rep)
        try? rep.representation(using: .png, properties: [:])?.write(to: url)
    }
}
