import Foundation

/// What the assistant knows about the user's current screen. Captured locally on hotkey;
/// nothing leaves the Mac until the user sends a message with the item still included.
public struct ContextSnapshot: Equatable {
    public var appName: String?
    public var bundleID: String?
    public var windowTitle: String?
    public var selectedText: String?
    public var url: String?
    public var documentPath: String?
    public var documentText: String?
    public var windowText: String?
    public var screenshotPNG: Data?
    public var ocrText: String?
    public var secureFieldFocused = false
    public var blockedAppVisible: String?     // set by region capture when a blocked app's window is on screen

    public init(appName: String? = nil, bundleID: String? = nil, windowTitle: String? = nil, selectedText: String? = nil,
                url: String? = nil, documentPath: String? = nil, documentText: String? = nil, windowText: String? = nil,
                screenshotPNG: Data? = nil, ocrText: String? = nil, secureFieldFocused: Bool = false) {
        self.appName = appName; self.bundleID = bundleID; self.windowTitle = windowTitle; self.selectedText = selectedText
        self.url = url; self.documentPath = documentPath; self.documentText = documentText; self.windowText = windowText
        self.screenshotPNG = screenshotPNG; self.ocrText = ocrText; self.secureFieldFocused = secureFieldFocused
    }
}

/// Which captured items the user chose to include.
public struct ContextSelection: Equatable {
    // Documents are opt-in: a file selected in Finder may be unrelated to the question (tax PDF, .env).
    public var appInfo = true, selection = true, url = true, document = false, windowText = false, screenshot = false
    public init() {}
}

public struct PreparedContext: Equatable {
    public var text: String?          // wrapped, redacted text block
    public var imagePNG: Data?
    public var notes: [String]        // what was redacted/blocked, shown to the user
    public var tainted: Bool
}

public enum ContextComposer {
    public static let maxChars = 12_000

    /// Applies the user's selection and the sensitivity guard. `external` = provider is not local.
    public static func prepare(_ s: ContextSnapshot, selection: ContextSelection, external: Bool,
                               guardian: SensitivityGuard, visionCapable: Bool) -> PreparedContext {
        var notes: [String] = []
        if case .block(let reason) = guardian.check(app: s.bundleID, secureFieldFocused: s.secureFieldFocused) {
            return PreparedContext(text: nil, imagePNG: nil, notes: ["화면 맥락 제외: \(reason)"], tainted: false)
        }
        var lines: [String] = []
        if selection.appInfo {
            if let a = s.appName { lines.append("앱: \(a)") }
            if let t = s.windowTitle, !t.isEmpty { lines.append("창 제목: \(t)") }
        }
        if selection.url, let u = s.url { lines.append("URL: \(u)") }
        if selection.selection, let t = s.selectedText, !t.isEmpty { lines.append("선택한 텍스트:\n\(t)") }
        if selection.document, let p = s.documentPath { lines.append("문서: \(p)") }
        if selection.document, let d = s.documentText, !d.isEmpty { lines.append("문서 내용:\n\(d)") }
        if selection.windowText, let w = s.windowText, !w.isEmpty { lines.append("창 텍스트:\n\(w)") }

        var image: Data?
        if selection.screenshot, let png = s.screenshotPNG {
            let verdict = external && s.blockedAppVisible != nil
                ? .block(reason: "화면에 민감 앱(\(s.blockedAppVisible!)) 창이 보입니다")
                : guardian.checkScreenshot(ocrText: s.ocrText, external: external)
            switch verdict {
            case .block(let reason): notes.append("스크린샷 제외: \(reason)")
            default:
                if visionCapable { image = png }
                if let ocr = s.ocrText, !ocr.isEmpty { lines.append("화면 OCR 텍스트:\n\(ocr)") }
                if !visionCapable { notes.append("이 모델은 이미지를 받지 않아 OCR 텍스트만 보냅니다") }
            }
        }
        guard !lines.isEmpty || image != nil else { return PreparedContext(text: nil, imagePNG: nil, notes: notes, tainted: false) }

        var body = lines.joined(separator: "\n\n")
        if body.count > maxChars { body = String(body.prefix(maxChars)) + "\n…(잘림)"; notes.append("맥락이 \(maxChars)자로 잘렸습니다") }
        if case .redacted(let clean, let findings) = guardian.scan(text: body) {
            body = clean; notes.append("민감정보 가림: \(findings.joined(separator: ", "))")
        }
        return PreparedContext(text: PromptGuard.wrap(body, source: s.appName ?? "screen"), imagePNG: image, notes: notes, tainted: true)
    }

    /// Builds the message list sent to the model.
    public static func messages(history: [ChatMessage], userText: String, context: PreparedContext?,
                                memories: [Memory]) -> [ChatMessage] {
        // Memories are reference data, not instructions: wrapped like any other untrusted content.
        var user = userText
        if let ctx = context?.text { user = ctx + "\n\n사용자 요청: " + userText }
        if !memories.isEmpty {
            let block = PromptGuard.wrap(memories.map { "- \($0.content)" }.joined(separator: "\n"), source: "memory")
            user = "사용자가 승인한 메모리(참고용):\n" + block + "\n\n" + user
        }
        let system = PromptGuard.systemRules
        return [ChatMessage(role: .system, text: system)] + history
            + [ChatMessage(role: .user, text: user, imagePNG: context?.imagePNG)]
    }
}
