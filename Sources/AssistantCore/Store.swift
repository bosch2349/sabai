import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

public enum StoreError: Error { case sqlite(String) }

/// Thin SQLite wrapper. Values are bound as Int64 / Double / String / nil.
public final class Database {
    private var db: OpaquePointer?
    private let lock = NSLock()

    public init(path: String) throws {
        Self.keepPrivate(path)
        guard sqlite3_open(path, &db) == SQLITE_OK else { throw StoreError.sqlite("open \(path)") }
        try exec("PRAGMA journal_mode=WAL; PRAGMA foreign_keys=ON;")
        Self.keepPrivate(path)
    }

    /// The database and its -wal and -shm files are for the owner only, new or old.
    static func keepPrivate(_ path: String) {
        guard path != ":memory:" else { return }   // no file at all
        close(open(path, O_WRONLY | O_CREAT, 0o600))
        for suffix in ["", "-wal", "-shm"] { chmod(path + suffix, 0o600) }
    }
    deinit { sqlite3_close(db) }

    public func exec(_ sql: String) throws {
        lock.lock(); defer { lock.unlock() }
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
            let msg = err.map { String(cString: $0) } ?? "exec"; sqlite3_free(err)
            throw StoreError.sqlite(msg)
        }
    }

    @discardableResult
    public func run(_ sql: String, _ args: [Any?] = []) throws -> Int64 {
        _ = try query(sql, args)
        lock.lock(); defer { lock.unlock() }
        return sqlite3_last_insert_rowid(db)
    }

    public func query(_ sql: String, _ args: [Any?] = []) throws -> [[String: Any]] {
        lock.lock(); defer { lock.unlock() }
        var stmt: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw StoreError.sqlite(String(cString: sqlite3_errmsg(db)))
        }
        defer { sqlite3_finalize(stmt) }
        for (i, arg) in args.enumerated() { bind(stmt, Int32(i + 1), arg) }
        var rows: [[String: Any]] = []
        while true {
            let rc = sqlite3_step(stmt)
            if rc == SQLITE_DONE { break }
            guard rc == SQLITE_ROW else { throw StoreError.sqlite(String(cString: sqlite3_errmsg(db))) }
            rows.append(readRow(stmt))
        }
        return rows
    }

    private func bind(_ stmt: OpaquePointer?, _ idx: Int32, _ value: Any?) {
        switch value {
        case let v as Int: sqlite3_bind_int64(stmt, idx, Int64(v))
        case let v as Int64: sqlite3_bind_int64(stmt, idx, v)
        case let v as Double: sqlite3_bind_double(stmt, idx, v)
        case let v as String: sqlite3_bind_text(stmt, idx, v, -1, SQLITE_TRANSIENT)
        default: sqlite3_bind_null(stmt, idx)
        }
    }

    private func readRow(_ stmt: OpaquePointer?) -> [String: Any] {
        var row: [String: Any] = [:]
        for c in 0..<sqlite3_column_count(stmt) {
            let name = String(cString: sqlite3_column_name(stmt, c))
            switch sqlite3_column_type(stmt, c) {
            case SQLITE_INTEGER: row[name] = Int(sqlite3_column_int64(stmt, c))
            case SQLITE_FLOAT: row[name] = sqlite3_column_double(stmt, c)
            case SQLITE_TEXT: row[name] = String(cString: sqlite3_column_text(stmt, c))
            default: break
            }
        }
        return row
    }
}

public struct StoredMessage: Equatable {
    public let id: Int, conversationID: Int, role: String, content: String, provider: String, model: String
}

public struct Memory: Equatable, Identifiable {
    public enum Status: String { case pending, approved }
    public let id: Int
    public var content: String, kind: String, source: String, status: Status
    public let createdAt: Date, updatedAt: Date
}

public struct AuditEntry: Equatable, Identifiable {
    public let id: Int, at: Date, kind: String, detail: String
}

/// Conversations, memories and the audit log, all in one local SQLite file.
/// Search uses FTS5 with the trigram tokenizer so Korean words match inside "계약서를" etc.
public final class Store {
    public let db: Database

    public init(path: String) throws {
        db = try Database(path: path)
        try db.exec(Self.schema)
    }

    static let schema = """
    CREATE TABLE IF NOT EXISTS conversations(id INTEGER PRIMARY KEY, title TEXT, created_at REAL);
    CREATE TABLE IF NOT EXISTS messages(id INTEGER PRIMARY KEY,
      conversation_id INTEGER REFERENCES conversations(id) ON DELETE CASCADE,
      role TEXT, content TEXT, provider TEXT, model TEXT, input_tokens INT, output_tokens INT, created_at REAL);
    CREATE VIRTUAL TABLE IF NOT EXISTS messages_fts USING fts5(content, content='messages', content_rowid='id', tokenize='trigram');
    CREATE TRIGGER IF NOT EXISTS messages_ai AFTER INSERT ON messages BEGIN
      INSERT INTO messages_fts(rowid, content) VALUES (new.id, new.content); END;
    CREATE TRIGGER IF NOT EXISTS messages_ad AFTER DELETE ON messages BEGIN
      INSERT INTO messages_fts(messages_fts, rowid, content) VALUES('delete', old.id, old.content); END;
    CREATE TABLE IF NOT EXISTS memories(id INTEGER PRIMARY KEY, content TEXT NOT NULL, kind TEXT, source TEXT,
      status TEXT NOT NULL CHECK(status IN ('pending','approved')), created_at REAL, updated_at REAL);
    CREATE VIRTUAL TABLE IF NOT EXISTS memories_fts USING fts5(content, content='memories', content_rowid='id', tokenize='trigram');
    CREATE TRIGGER IF NOT EXISTS memories_ai AFTER INSERT ON memories BEGIN
      INSERT INTO memories_fts(rowid, content) VALUES (new.id, new.content); END;
    CREATE TRIGGER IF NOT EXISTS memories_ad AFTER DELETE ON memories BEGIN
      INSERT INTO memories_fts(memories_fts, rowid, content) VALUES('delete', old.id, old.content); END;
    CREATE TRIGGER IF NOT EXISTS memories_au AFTER UPDATE ON memories BEGIN
      INSERT INTO memories_fts(memories_fts, rowid, content) VALUES('delete', old.id, old.content);
      INSERT INTO memories_fts(rowid, content) VALUES (new.id, new.content); END;
    CREATE TABLE IF NOT EXISTS audit_log(id INTEGER PRIMARY KEY, at REAL, kind TEXT, detail TEXT);
    """

    // MARK: conversations

    public func newConversation(title: String) throws -> Int {
        Int(try db.run("INSERT INTO conversations(title, created_at) VALUES(?, ?)", [title, now()]))
    }

    public func conversations(limit: Int = 50) throws -> [(id: Int, title: String)] {
        try db.query("SELECT id, title FROM conversations ORDER BY id DESC LIMIT ?", [limit])
            .map { ($0["id"] as! Int, $0["title"] as? String ?? "") }
    }

    public func deleteConversation(_ id: Int) throws {
        try db.run("DELETE FROM messages WHERE conversation_id = ?", [id])
        try db.run("DELETE FROM conversations WHERE id = ?", [id])
    }

    @discardableResult
    public func addMessage(conversation: Int, role: String, content: String, provider: String = "",
                           model: String = "", inputTokens: Int? = nil, outputTokens: Int? = nil) throws -> Int {
        Int(try db.run("""
            INSERT INTO messages(conversation_id, role, content, provider, model, input_tokens, output_tokens, created_at)
            VALUES(?,?,?,?,?,?,?,?)
            """, [conversation, role, content, provider, model, inputTokens, outputTokens, now()]))
    }

    public func messages(conversation: Int) throws -> [StoredMessage] {
        try db.query("SELECT * FROM messages WHERE conversation_id = ? ORDER BY id", [conversation]).map(message)
    }

    public func searchMessages(_ text: String, limit: Int = 20) throws -> [StoredMessage] {
        try search(table: "messages", text: text, limit: limit).map(message)
    }

    private func message(_ r: [String: Any]) -> StoredMessage {
        StoredMessage(id: r["id"] as! Int, conversationID: r["conversation_id"] as? Int ?? 0,
                      role: r["role"] as? String ?? "", content: r["content"] as? String ?? "",
                      provider: r["provider"] as? String ?? "", model: r["model"] as? String ?? "")
    }

    // MARK: memories

    @discardableResult
    public func addMemory(_ content: String, kind: String = "note", source: String,
                          status: Memory.Status) throws -> Int {
        let t = now()
        return Int(try db.run("INSERT INTO memories(content, kind, source, status, created_at, updated_at) VALUES(?,?,?,?,?,?)",
                              [content, kind, source, status.rawValue, t, t]))
    }

    public func updateMemory(_ id: Int, content: String? = nil, status: Memory.Status? = nil) throws {
        try db.run("UPDATE memories SET content = COALESCE(?, content), status = COALESCE(?, status), updated_at = ? WHERE id = ?",
                   [content, status?.rawValue, now(), id])
    }

    public func deleteMemory(_ id: Int) throws { try db.run("DELETE FROM memories WHERE id = ?", [id]) }

    public func memories(status: Memory.Status? = nil) throws -> [Memory] {
        let rows = status == nil
            ? try db.query("SELECT * FROM memories ORDER BY updated_at DESC")
            : try db.query("SELECT * FROM memories WHERE status = ? ORDER BY updated_at DESC", [status!.rawValue])
        return rows.map(memory)
    }

    /// Only approved memories are ever offered to the model.
    public func searchMemories(_ text: String, limit: Int = 5) throws -> [Memory] {
        try search(table: "memories", text: text, limit: limit * 3).map(memory)
            .filter { $0.status == .approved }.prefix(limit).map { $0 }
    }

    private func memory(_ r: [String: Any]) -> Memory {
        Memory(id: r["id"] as! Int, content: r["content"] as? String ?? "", kind: r["kind"] as? String ?? "",
               source: r["source"] as? String ?? "", status: Memory.Status(rawValue: r["status"] as? String ?? "") ?? .pending,
               createdAt: Date(timeIntervalSince1970: r["created_at"] as? Double ?? 0),
               updatedAt: Date(timeIntervalSince1970: r["updated_at"] as? Double ?? 0))
    }

    // MARK: search

    /// Trigram FTS needs terms of 3+ characters; shorter terms fall back to LIKE. Results are OR-ed and
    /// ranked by how many terms hit.
    private func search(table: String, text: String, limit: Int) throws -> [[String: Any]] {
        let terms = Self.terms(text)
        guard !terms.isEmpty else { return [] }
        var hits: [Int: (row: [String: Any], score: Int)] = [:]
        for term in terms {
            for row in try rows(table: table, term: term) {
                let id = row["id"] as! Int
                hits[id] = (row, (hits[id]?.score ?? 0) + 1)
            }
        }
        return hits.values.sorted { ($0.score, $0.row["id"] as! Int) > ($1.score, $1.row["id"] as! Int) }
            .prefix(limit).map(\.row)
    }

    private func rows(table: String, term: String) throws -> [[String: Any]] {
        if term.count >= 3 {
            let quoted = "\"" + term.replacingOccurrences(of: "\"", with: "\"\"") + "\""
            return try db.query("SELECT t.* FROM \(table) t JOIN \(table)_fts f ON f.rowid = t.id WHERE \(table)_fts MATCH ? LIMIT 50", [quoted])
        }
        let escaped = term.replacingOccurrences(of: "%", with: "\\%").replacingOccurrences(of: "_", with: "\\_")
        return try db.query("SELECT * FROM \(table) WHERE content LIKE ? ESCAPE '\\' LIMIT 50", ["%\(escaped)%"])
    }

    static let stopWords: Set<String> = ["the", "a", "an", "is", "of", "to", "이", "그", "저", "좀", "해줘", "알려줘", "찾아줘"]

    static func terms(_ text: String) -> [String] {
        let parts = text.lowercased().components(separatedBy: CharacterSet.alphanumerics.inverted)
        let stems = parts.map(stripParticle)
        return Array(Set(stems.filter { $0.count >= 2 && !stopWords.contains($0) })).sorted()
    }

    static let particles = ["에서", "으로", "에게", "까지", "부터", "을", "를", "이", "가", "은", "는", "의", "에", "와", "과", "로", "도", "만"]

    /// "계약서를" -> "계약서" so a query matches stored text regardless of the Korean particle.
    static func stripParticle(_ word: String) -> String {
        for p in particles where word.hasSuffix(p) && word.count - p.count >= 2 {
            return String(word.dropLast(p.count))
        }
        return word
    }

    // MARK: audit

    public func audit(_ kind: String, _ detail: String) {
        _ = try? db.run("INSERT INTO audit_log(at, kind, detail) VALUES(?,?,?)", [now(), kind, detail])
    }

    public func auditLog(limit: Int = 200) throws -> [AuditEntry] {
        try db.query("SELECT * FROM audit_log ORDER BY id DESC LIMIT ?", [limit]).map {
            AuditEntry(id: $0["id"] as! Int, at: Date(timeIntervalSince1970: $0["at"] as? Double ?? 0),
                       kind: $0["kind"] as? String ?? "", detail: $0["detail"] as? String ?? "")
        }
    }

    /// Sum of "cost" audit entries (USD) since the start of the current month.
    public func monthCost(now date: Date = Date()) throws -> Double {
        let start = Calendar.current.dateInterval(of: .month, for: date)!.start.timeIntervalSince1970
        let row = try db.query("SELECT COALESCE(SUM(CAST(detail AS REAL)), 0) AS total FROM audit_log WHERE kind = 'cost' AND at >= ?", [start])
        return row.first?["total"] as? Double ?? 0
    }

    private func now() -> Double { Date().timeIntervalSince1970 }
}
