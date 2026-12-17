import Foundation

/// Folders and files made by Sabai are for the owner only, new or old (an earlier version made some with looser modes).
enum OwnerOnly {
    static func folder(_ url: URL) {
        try? FileManager.default.createDirectory(at: url, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        chmod(url.path, 0o700)
    }
    static func file(_ url: URL) { chmod(url.path, 0o600) }

    /// A file that cannot be read is moved aside, never overwritten: <name>.damaged-<time>.<ext>. nil when there was nothing to move.
    @discardableResult
    static func keepDamaged(_ url: URL, at date: Date = Date()) -> URL? {
        guard FileManager.default.fileExists(atPath: url.path) else { return nil }
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX"); f.dateFormat = "yyyyMMdd-HHmmss"
        let stem = url.deletingPathExtension().lastPathComponent, ext = url.pathExtension
        for n in 0..<100 {
            let target = url.deletingLastPathComponent().appendingPathComponent("\(stem).damaged-\(f.string(from: date))\(n == 0 ? "" : "-\(n)").\(ext)")
            if !FileManager.default.fileExists(atPath: target.path), rename(url.path, target.path) == 0 { return target }
        }
        return nil
    }
}

/// <data folder>/app_actions.jsonl, mode 600: what Sabai saved, so Undo deletes only that. Ids, kind, account and time; no titles or addresses.
/// Without a folder (the demo) it lives in memory only.
final class ActionLog {
    struct Entry: Codable, Equatable {
        var at: String
        var kind: ActionKind
        var id: String?
        var account: String
        var undo: String?
    }

    let dir: URL?
    private var memory: [Entry] = []
    init(dir: URL?) { self.dir = dir }

    private var file: URL? { dir?.appendingPathComponent("app_actions.jsonl") }

    private func entries() -> [Entry] {
        guard let file else { return memory }
        guard let data = try? Data(contentsOf: file) else { return [] }
        let text = String(decoding: data, as: UTF8.self)   // one bad byte spoils one line, not the list
        return text.split(separator: "\n").compactMap { try? JSONDecoder().decode(Entry.self, from: Data($0.utf8)) }
    }

    func append(_ kind: ActionKind, id: String, account: String, at date: Date = Date()) throws {
        try add(Entry(at: ISO8601DateFormatter().string(from: date), kind: kind, id: id, account: account, undo: nil))
    }

    func markUndone(_ kind: ActionKind, id: String, account: String, at date: Date = Date()) throws {
        try add(Entry(at: ISO8601DateFormatter().string(from: date), kind: kind, id: nil, account: account, undo: id))
    }

    func canUndo(_ kind: ActionKind, id: String, account: String) -> Bool {
        let mine = entries().filter { $0.account == account && $0.kind == kind }
        return mine.contains { $0.id == id } && !mine.contains { $0.undo == id }
    }

    private func add(_ entry: Entry) throws {
        guard let dir, let file else { memory.append(entry); return }
        OwnerOnly.folder(dir)
        let encoder = JSONEncoder()
        encoder.outputFormatting = [.sortedKeys]
        let broken = ((try? Data(contentsOf: file))?.last ?? 10) != 10   // a half-written last line must not join this one
        let line = Array((broken ? Data("\n".utf8) : Data()) + (try encoder.encode(entry) + Data("\n".utf8)))
        let fd = open(file.path, O_WRONLY | O_CREAT | O_APPEND | O_NOFOLLOW, 0o600)
        guard fd >= 0 else { throw MailError("Could not save the undo list.") }
        defer { close(fd) }
        fchmod(fd, 0o600)
        guard write(fd, line, line.count) == line.count else { throw MailError("Could not save the undo list.") }
    }
}
