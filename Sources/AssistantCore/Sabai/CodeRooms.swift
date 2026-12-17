import Foundation

/// One saved Claude Code conversation. Everything here is untrusted text from a file Claude Code wrote.
public struct CodeRoom: Identifiable, Equatable {
    public let id: String            // the session id, always a valid UUID
    public let title: String
    public let folder: String?       // where the conversation ran; nil when the file does not say
    public let lastRequest: String?
    public let lastReply: String?
    public let modified: Date

    public var folderName: String { folder.map { CodeText.cap(($0 as NSString).lastPathComponent, 60, singleLine: true) } ?? "" }

    public init(id: String, title: String, folder: String?, lastRequest: String?, lastReply: String?, modified: Date) {
        self.id = id; self.title = title; self.folder = folder
        self.lastRequest = lastRequest; self.lastReply = lastReply; self.modified = modified
    }
}

public enum CodeText {
    public static let maxPrompt = 8000

    /// Plain text, no control or invisible formatting characters (bidi overrides included), at most `max` characters.
    public static func cap(_ text: String, _ max: Int, singleLine: Bool = false) -> String {
        let hidden: (Unicode.Scalar) -> Bool = { $0.properties.generalCategory == .format || CharacterSet.controlCharacters.contains($0) }
        var clean = String(text.unicodeScalars.filter { $0 == "\n" || $0 == "\t" || !hidden($0) })
        if singleLine { clean = clean.split(whereSeparator: \.isNewline).joined(separator: " ") }
        clean = clean.trimmingCharacters(in: .whitespacesAndNewlines)
        return clean.count > max ? String(clean.prefix(max)) + "…" : clean
    }

    /// Why a message must not be sent, or nil. A leading "/" would run as a Claude Code command in -p mode.
    public static func refusal(for text: String) -> String? {
        if text.trimmingCharacters(in: .whitespacesAndNewlines).hasPrefix("/") { return "Slash commands are not supported here, so I sent nothing." }
        return text.count > maxPrompt ? "This message is too long, so I sent nothing." : nil
    }

    /// How Claude Code names a project folder: every UTF-16 unit that is not an ASCII letter or digit becomes "-".
    public static func projectFolderName(for path: String) -> String {
        String(path.utf16.map { u in (u >= 48 && u <= 57) || (u >= 65 && u <= 90) || (u >= 97 && u <= 122) ? Character(Unicode.Scalar(u)!) : "-" })
    }

    public static func isSessionID(_ text: String) -> Bool { UUID(uuidString: text) != nil && text.count == 36 }
}

/// Reads at most `window` bytes from each end of a file. Never the whole of a large file.
enum BoundedLines {
    static let window = 256 * 1024

    /// `head` and `tail` hold only whole lines. `whole` is true when the file fit in the two windows,
    /// so `tail` then holds every line of the file and `head` is empty.
    static func read(_ url: URL, window: Int = BoundedLines.window) -> (head: [Data], tail: [Data], whole: Bool)? {
        guard let handle = try? FileHandle(forReadingFrom: url) else { return nil }
        defer { try? handle.close() }
        guard let size = try? handle.seekToEnd() else { return nil }
        if size <= UInt64(window * 2) {
            try? handle.seek(toOffset: 0)
            guard let data = try? handle.read(upToCount: Int(size)) else { return nil }
            return ([], lines(data, dropFirst: false, dropLast: false), true)
        }
        try? handle.seek(toOffset: 0)
        let head = (try? handle.read(upToCount: window)) ?? Data()
        try? handle.seek(toOffset: size - UInt64(window))
        let tail = (try? handle.read(upToCount: window)) ?? Data()
        return (lines(head, dropFirst: false, dropLast: head.last != 10), lines(tail, dropFirst: true, dropLast: false), false)
    }

    /// A line cut by the window boundary is dropped, never parsed.
    private static func lines(_ data: Data, dropFirst: Bool, dropLast: Bool) -> [Data] {
        var parts = data.split(separator: 10, omittingEmptySubsequences: false).map { Data($0) }
        if dropLast, !parts.isEmpty { parts.removeLast() }
        if dropFirst, !parts.isEmpty { parts.removeFirst() }
        return parts.filter { !$0.isEmpty }
    }
}

/// Collects the fields of one conversation. Any key may be missing; nothing here throws.
struct RoomFields {
    var customTitle: String?, agentName: String?, aiTitle: String?, lastPrompt: String?
    var cwd: String?, relocated: String?
    let project: String     // the transcript's own folder name; only a folder that encodes to it is believed
    var request: String?, reply: String?

    mutating func absorb(_ line: Data, turns: Bool) {
        guard let json = (try? JSONSerialization.jsonObject(with: line)) as? [String: Any],
              let kind = json["type"] as? String else { return }
        switch kind {
        case "custom-title": customTitle = Self.text(json["customTitle"]) ?? customTitle
        case "agent-name": agentName = Self.text(json["agentName"]) ?? agentName
        case "ai-title": aiTitle = Self.text(json["aiTitle"]) ?? aiTitle
        case "last-prompt": lastPrompt = Self.text(json["lastPrompt"]) ?? lastPrompt
        case "relocated": relocated = relocated ?? trusted(json["relocatedCwd"])
        case "user", "assistant": absorbTurn(json, kind: kind, withText: turns)
        default: break
        }
    }

    private mutating func absorbTurn(_ json: [String: Any], kind: String, withText: Bool) {
        if json["isSidechain"] as? Bool == true { return }
        cwd = cwd ?? trusted(json["cwd"])   // the first trusted folder: a later one can be another project with the same encoding
        guard withText, json["isMeta"] as? Bool != true, let text = Self.messageText(json) else { return }
        if kind == "assistant" { reply = text; return }
        let origin = (json["origin"] as? [String: Any])?["kind"] as? String
        if origin == nil || origin == "human", !text.hasPrefix("<") { request = text }
    }

    /// A folder Claude cd'ed into later (a cloned repo with its own hooks) does not encode to this project, so it is never used.
    private func trusted(_ value: Any?) -> String? {
        guard let path = Self.text(value), CodeText.projectFolderName(for: path) == project else { return nil }
        return path
    }

    private static func text(_ value: Any?) -> String? {
        guard let s = value as? String, !s.isEmpty else { return nil }
        return s
    }

    private static func messageText(_ json: [String: Any]) -> String? {
        let content = (json["message"] as? [String: Any])?["content"]
        if let s = content as? String { return s.isEmpty ? nil : s }
        let parts = (content as? [[String: Any]])?.compactMap { $0["type"] as? String == "text" ? $0["text"] as? String : nil }
        let joined = parts?.joined(separator: "\n") ?? ""
        return joined.isEmpty ? nil : joined
    }
}

public enum RoomReader {
    /// Title order: the name the user gave, the agent name, Claude's own title, the last request, the folder.
    /// Nil for an empty conversation.
    public static func room(at url: URL, modified: Date) -> CodeRoom? {
        let id = url.deletingPathExtension().lastPathComponent.lowercased()
        guard CodeText.isSessionID(id), isRegularFile(url), let read = BoundedLines.read(url) else { return nil }
        var fields = RoomFields(project: url.deletingLastPathComponent().lastPathComponent)
        read.head.forEach { fields.absorb($0, turns: false) }
        read.tail.forEach { fields.absorb($0, turns: true) }
        let request = fields.request ?? fields.lastPrompt
        guard request != nil || fields.reply != nil else { return nil }
        let folder = fields.cwd ?? fields.relocated
        let name = folder.map { ($0 as NSString).lastPathComponent }
        let title = fields.customTitle ?? fields.agentName ?? fields.aiTitle ?? request ?? name ?? "Conversation"
        return CodeRoom(id: id, title: CodeText.cap(title, 80, singleLine: true), folder: folder,
                        lastRequest: request.map { CodeText.cap($0, 400) }, lastReply: fields.reply.map { CodeText.cap($0, 1200) }, modified: modified)
    }

    /// Not a symlink, a FIFO or anything else that could point elsewhere or block.
    static func isRegularFile(_ url: URL) -> Bool {
        var info = stat()
        return lstat(url.path, &info) == 0 && (info.st_mode & S_IFMT) == S_IFREG
    }

    public static func clearCache() { cacheLock.lock(); cache = [:]; cacheLock.unlock() }

    private static let cacheLock = NSLock()
    nonisolated(unsafe) private static var cache: [String: (stamp: String, room: CodeRoom?)] = [:]

    /// Parsed again only when the file's size or modification date changed.
    static func cachedRoom(at url: URL, size: Int, modified: Date) -> CodeRoom? {
        let stamp = "\(size) \(Int(modified.timeIntervalSince1970 * 1000))"
        cacheLock.lock(); let hit = cache[url.path]; cacheLock.unlock()
        if let hit, hit.stamp == stamp { return hit.room }
        let room = room(at: url, modified: modified)
        cacheLock.lock(); cache[url.path] = (stamp, room); cacheLock.unlock()
        return room
    }

    /// The newest conversations under `root` (~/.claude/projects). Sub-agent transcripts sit one folder deeper and are not listed.
    public static func rooms(under root: URL, limit: Int = 300) -> [CodeRoom] {
        let fm = FileManager.default
        let folders = (try? fm.contentsOfDirectory(at: root, includingPropertiesForKeys: nil)) ?? []
        var files: [(url: URL, date: Date, size: Int)] = []
        for folder in folders {
            let urls = (try? fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: nil)) ?? []
            for url in urls where url.pathExtension == "jsonl" && CodeText.isSessionID(url.deletingPathExtension().lastPathComponent) {
                let values = try? url.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey])
                if let size = values?.fileSize, size > 0 { files.append((url, values?.contentModificationDate ?? .distantPast, size)) }
            }
        }
        return files.sorted { $0.date > $1.date }.prefix(limit).compactMap { cachedRoom(at: $0.url, size: $0.size, modified: $0.date) }
    }
}
