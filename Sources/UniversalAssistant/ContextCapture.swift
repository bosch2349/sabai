import AppKit
import AssistantCore
import PDFKit
import ScreenCaptureKit
import Vision

/// Reads the user's current context. Text-first (Accessibility, AppleScript, files); pixels only on request.
enum ContextCapture {
    static let chromium: Set<String> = ["com.google.Chrome", "com.microsoft.edgemac", "com.brave.Browser",
                                        "company.thebrowser.Browser", "com.vivaldi.Vivaldi"]

    static func snapshot(of app: NSRunningApplication?) -> ContextSnapshot {
        guard let app else { return ContextSnapshot() }
        var s = ContextSnapshot(appName: app.localizedName, bundleID: app.bundleIdentifier)
        s.url = browserURL(app.bundleIdentifier)
        if app.bundleIdentifier == "com.apple.finder" { readFinderSelection(into: &s) }
        guard AXIsProcessTrusted() else { return s }

        let axApp = AXUIElementCreateApplication(app.processIdentifier)
        if chromium.contains(app.bundleIdentifier ?? "") {
            AXUIElementSetAttributeValue(axApp, "AXManualAccessibility" as CFString, kCFBooleanTrue)
        }
        let focused: AXUIElement? = attr(axApp, kAXFocusedUIElementAttribute)
        s.secureFieldFocused = (focused.flatMap { attr($0, kAXSubroleAttribute) as String? }) == kAXSecureTextFieldSubrole
        if s.secureFieldFocused { return s }    // do not read anything else near a password field
        s.selectedText = focused.flatMap { attr($0, kAXSelectedTextAttribute) }
        if let window: AXUIElement = attr(axApp, kAXFocusedWindowAttribute) {
            s.windowTitle = attr(window, kAXTitleAttribute)
            if let doc: String = attr(window, kAXDocumentAttribute), let url = URL(string: doc), url.isFileURL {
                s.documentPath = url.path
                s.documentText = s.documentText ?? readDocument(url)
            }
            s.windowText = WindowText.collect(window)
        }
        return s
    }

    static func attr<T>(_ el: AXUIElement, _ name: String) -> T? {
        var value: CFTypeRef?
        guard AXUIElementCopyAttributeValue(el, name as CFString, &value) == .success else { return nil }
        return value as? T
    }

    // MARK: AppleScript (needs Automation permission per app; failures are silent)

    static func browserURL(_ bundleID: String?) -> String? {
        let script: String
        switch bundleID {
        case "com.apple.Safari": script = "tell application id \"com.apple.Safari\" to get URL of front document"
        case let id? where chromium.contains(id): script = "tell application id \"\(id)\" to get URL of active tab of front window"
        default: return nil
        }
        return runAppleScript(script)
    }

    static func readFinderSelection(into s: inout ContextSnapshot) {
        let script = "tell application id \"com.apple.finder\" to get POSIX path of (item 1 of (get selection) as alias)"
        guard let path = runAppleScript(script) else { return }
        s.documentPath = path
        s.documentText = readDocument(URL(fileURLWithPath: path))
    }

    static func runAppleScript(_ source: String) -> String? {
        var err: NSDictionary?
        return NSAppleScript(source: source)?.executeAndReturnError(&err).stringValue
    }

    /// Text of a PDF or plain-text file, capped. Other types return nil (name/path is still shown).
    static func readDocument(_ url: URL, limit: Int = 20_000) -> String? {
        let size = (try? url.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0
        if url.pathExtension.lowercased() == "pdf" {
            guard size < 50_000_000 else { return nil }
            return PDFDocument(url: url)?.string.map { String($0.prefix(limit)) }
        }
        guard size < 2_000_000, let text = try? String(contentsOf: url, encoding: .utf8) else { return nil }
        return String(text.prefix(limit))
    }

    // MARK: Screen capture + OCR (only when the user presses a capture button)

    enum CaptureError: LocalizedError {
        case noPermission, noWindow, cancelled
        var errorDescription: String? {
            switch self {
            case .noPermission: return "Screen recording permission is missing. Allow it in System Settings > Privacy & Security > Screen & System Audio Recording."
            case .noWindow: return "No window to capture was found."
            case .cancelled: return "Region capture was cancelled."
            }
        }
    }

    static func captureWindow(pid: pid_t) async throws -> Data {
        guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); throw CaptureError.noPermission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let win = content.windows.first(where: { $0.owningApplication?.processID == pid && $0.windowLayer == 0 })
        else { throw CaptureError.noWindow }
        let config = SCStreamConfiguration()
        let scale = min(2.0, 1600 / max(win.frame.width, 1))
        config.width = Int(win.frame.width * scale); config.height = Int(win.frame.height * scale)
        let image = try await SCScreenshotManager.captureImage(contentFilter: SCContentFilter(desktopIndependentWindow: win),
                                                               configuration: config)
        return png(image)
    }

    /// Region capture with the system's own interactive tool.
    /// Returns the image and the name of any blocked app with a window on screen (region may include it).
    static func captureRegion(blockedApps: Set<String>) async throws -> (Data, String?) {
        guard CGPreflightScreenCaptureAccess() else { CGRequestScreenCaptureAccess(); throw CaptureError.noPermission }
        let content = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        let visibleBlocked = content.windows.compactMap(\.owningApplication)
            .first { blockedApps.contains($0.bundleIdentifier) }?.applicationName
        return (try await runRegionTool(), visibleBlocked)
    }

    private static func runRegionTool() async throws -> Data {
        let file = FileManager.default.temporaryDirectory.appendingPathComponent("ua-region-\(UUID().uuidString).png")
        defer { try? FileManager.default.removeItem(at: file) }
        let proc = Process()
        proc.executableURL = URL(fileURLWithPath: "/usr/sbin/screencapture")
        proc.arguments = ["-i", "-x", file.path]
        try proc.run()
        await withCheckedContinuation { c in DispatchQueue.global().async { proc.waitUntilExit(); c.resume() } }
        guard let data = try? Data(contentsOf: file) else { throw CaptureError.cancelled }
        return data
    }

    static func png(_ image: CGImage) -> Data {
        NSBitmapImageRep(cgImage: image).representation(using: .png, properties: [:]) ?? Data()
    }

    /// Returns nil when OCR fails, so the sensitivity guard can fail closed.
    static func ocr(_ pngData: Data) -> String? {
        guard let src = CGImageSourceCreateWithData(pngData as CFData, nil),
              let image = CGImageSourceCreateImageAtIndex(src, 0, nil) else { return nil }
        let request = VNRecognizeTextRequest()
        request.recognitionLevel = .accurate
        request.recognitionLanguages = ["ko-KR", "en-US"]
        do { try VNImageRequestHandler(cgImage: image).perform([request]) } catch { return nil }
        return (request.results ?? []).compactMap { $0.topCandidates(1).first?.string }.joined(separator: "\n")
    }
}

/// Collects visible text from an AX tree with node, depth and time budgets.
enum WindowText {
    static func collect(_ root: AXUIElement, maxChars: Int = 10_000, maxNodes: Int = 4000, budget: TimeInterval = 0.6) -> String? {
        let deadline = Date().addingTimeInterval(budget)
        var out: [String] = [], seen = Set<String>(), count = 0, nodes = 0
        var stack: [(AXUIElement, Int)] = [(root, 0)]
        while let (el, depth) = stack.popLast(), nodes < maxNodes, count < maxChars, Date() < deadline {
            nodes += 1
            let subrole: String = ContextCapture.attr(el, kAXSubroleAttribute) ?? ""
            if subrole == kAXSecureTextFieldSubrole { continue }
            for key in [kAXValueAttribute, kAXTitleAttribute, kAXDescriptionAttribute] {
                if let t: String = ContextCapture.attr(el, key), t.count > 1, !seen.contains(t) {
                    seen.insert(t); out.append(t); count += t.count
                }
            }
            guard depth < 60, let kids: [AXUIElement] = ContextCapture.attr(el, kAXChildrenAttribute) else { continue }
            stack.append(contentsOf: kids.reversed().map { ($0, depth + 1) })
        }
        let text = out.joined(separator: "\n")
        return text.isEmpty ? nil : String(text.prefix(maxChars))
    }
}
