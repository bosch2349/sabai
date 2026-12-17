import AppKit
import AssistantCore

MainActor.assumeIsolated {
    if CommandLine.arguments.contains("--demo") {   // demo never touches the real data folder or the Keychain
        let real = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0].appendingPathComponent("UniversalAssistant", isDirectory: true)
        setenv("UA_DATA_DIR", DemoMode.dataDir(requested: ProcessInfo.processInfo.environment["UA_DATA_DIR"], real: real).path, 1)
        Keychain.disabled = true
    }
    let app = NSApplication.shared
    let delegate = AppDelegate()
    app.delegate = delegate
    app.setActivationPolicy(.regular)
    app.run()
}
