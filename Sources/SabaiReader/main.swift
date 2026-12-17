import AppKit
import AssistantCore

// The Claude app starts this and talks over stdin and stdout, one JSON request a line. It ends when Claude closes the line.
let app = NSApplication.shared
app.setActivationPolicy(.accessory)
let reader = MainActor.assumeIsolated { PageReader() }
let server = PageServer { try await reader.read($0) }
Task.detached {
    while let line = readLine() {
        guard !line.isEmpty, let reply = await server.reply(to: line) else { continue }
        try? FileHandle.standardOutput.write(contentsOf: Data((reply + "\n").utf8))
    }
    exit(0)
}
app.run()
