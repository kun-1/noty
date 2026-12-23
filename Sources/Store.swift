import Foundation
import SQLite3

private let SQLITE_TRANSIENT = unsafeBitCast(-1, to: sqlite3_destructor_type.self)

/// SQLite-backed note storage. Bodies are AES-GCM sealed; title/colour/dates stay
/// plaintext so lists can render without unsealing every row.
final class Store {
    private var db: OpaquePointer?
    private let crypto: Crypto
    /// Notes this key cannot open. They are left out of `load` and never written
    /// over, so whatever is in them stays recoverable.
    private(set) var unreadable: Set<String> = []
    /// Set when the notes could not be loaded: nothing may be written over them.
    var isReadOnly = false

    init(dbURL: URL = Paths.db, crypto: Crypto = .shared) {
        self.crypto = crypto
        if sqlite3_open_v2(dbURL.path, &db,
                           SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX,
                           nil) != SQLITE_OK {
            NSLog("Noty: cannot open db at \(dbURL.path)")
        }
        exec("PRAGMA journal_mode=WAL;")
        exec("PRAGMA synchronous=NORMAL;")
        exec("""
        CREATE TABLE IF NOT EXISTS notes (
          id TEXT PRIMARY KEY,
          title TEXT NOT NULL DEFAULT '',
          body BLOB NOT NULL,
          color INTEGER NOT NULL DEFAULT 0,
          created REAL NOT NULL,
          modified REAL NOT NULL,
          archived INTEGER NOT NULL DEFAULT 0,
          sort_order REAL NOT NULL DEFAULT 0,
          pinned INTEGER NOT NULL DEFAULT 0,
          text_direction TEXT NOT NULL DEFAULT 'automatic',
          deleted_at REAL
        );
        """)
        exec("CREATE INDEX IF NOT EXISTS idx_notes_archived ON notes(archived, sort_order);")
        migrate()
    }

    /// Adds columns introduced after a database was first created. Checked rather
    /// than attempted-and-ignored, so a real failure still shows up in the log.
    private func migrate() {
        var existing = Set<String>()
        var st: OpaquePointer?
        if sqlite3_prepare_v2(db, "PRAGMA table_info(notes);", -1, &st, nil) == SQLITE_OK {
            while sqlite3_step(st) == SQLITE_ROW {
                if let c = sqlite3_column_text(st, 1) { existing.insert(String(cString: c)) }
            }
        }
        sqlite3_finalize(st)
        if !existing.contains("pinned") {
            exec("ALTER TABLE notes ADD COLUMN pinned INTEGER NOT NULL DEFAULT 0;")
            NSLog("Noty: migrated notes table — added pinned")
        }
        if !existing.contains("text_direction") {
            exec("ALTER TABLE notes ADD COLUMN text_direction TEXT NOT NULL DEFAULT 'automatic';")
            NSLog("Noty: migrated notes table — added text direction")
        }
        if !existing.contains("deleted_at") {
            exec("ALTER TABLE notes ADD COLUMN deleted_at REAL;")
            NSLog("Noty: migrated notes table — added trash")
        }
    }

    deinit { close() }

    func close() {
        if let db { sqlite3_close_v2(db) }
        db = nil
    }

    /// Whether a database has notes in it. Anything but a clear no counts as yes:
    /// this decides if a new key may be made.
    static func holdsNotes(at url: URL) -> Bool {
        guard FileManager.default.fileExists(atPath: url.path) else { return false }
        var db: OpaquePointer?, st: OpaquePointer?
        defer { sqlite3_finalize(st); sqlite3_close_v2(db) }
        guard sqlite3_open_v2(url.path, &db, SQLITE_OPEN_READWRITE, nil) == SQLITE_OK else { return true }
        sqlite3_busy_timeout(db, 1000)
        guard sqlite3_prepare_v2(db, "SELECT EXISTS(SELECT 1 FROM notes);", -1, &st, nil) == SQLITE_OK else {
            return !String(cString: sqlite3_errmsg(db)).contains("no such table")
        }
        return sqlite3_step(st) != SQLITE_ROW || sqlite3_column_int(st, 0) != 0
    }

    private func exec(_ sql: String) {
        var err: UnsafeMutablePointer<CChar>?
        if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK, let err {
            NSLog("Noty sql: \(String(cString: err))")
            sqlite3_free(err)
        }
    }

    // MARK: Reads

    /// Every note, trashed ones included. Throws rather than come back short: an
    /// empty deck that is really a failed read invites the user to start over.
    func load() throws -> [Note] {
        var out: [Note] = []
        var failed: Set<String> = []
        var st: OpaquePointer?
        let sql = "SELECT id,title,body,color,created,modified,archived,sort_order,pinned,text_direction,deleted_at FROM notes ORDER BY sort_order ASC;"
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { throw failure }
        defer { sqlite3_finalize(st) }
        var step = sqlite3_step(st)
        while step == SQLITE_ROW {
            defer { step = sqlite3_step(st) }
            var n = Note()
            n.id = String(cString: sqlite3_column_text(st, 0))
            n.title = sqlite3_column_text(st, 1).map { String(cString: $0) } ?? ""
            if let blob = sqlite3_column_blob(st, 2) {
                let len = Int(sqlite3_column_bytes(st, 2))
                try crypto.key()        // no key at all is not this note's fault
                guard let body = try? crypto.open(Data(bytes: blob, count: len)) else {
                    failed.insert(n.id)
                    continue
                }
                n.body = String(decoding: body, as: UTF8.self)
            }
            n.color = Int(sqlite3_column_int(st, 3))
            n.created = Date(timeIntervalSince1970: sqlite3_column_double(st, 4))
            n.modified = Date(timeIntervalSince1970: sqlite3_column_double(st, 5))
            n.archived = sqlite3_column_int(st, 6) != 0
            n.order = sqlite3_column_double(st, 7)
            n.pinned = sqlite3_column_int(st, 8) != 0
            let rawDirection = sqlite3_column_text(st, 9).map { String(cString: $0) }
            n.textDirection = rawDirection.flatMap(NoteTextDirection.init(rawValue:)) ?? .automatic
            if sqlite3_column_type(st, 10) != SQLITE_NULL {
                n.deletedAt = Date(timeIntervalSince1970: sqlite3_column_double(st, 10))
            }
            out.append(n)
        }
        guard step == SQLITE_DONE else { throw failure }
        // Not one of them opens: that is the wrong key, not that many bad notes.
        if out.isEmpty, !failed.isEmpty { throw StorageError.wrongKey }
        unreadable = failed
        return out
    }

    private var failure: StorageError {
        .database(db.map { String(cString: sqlite3_errmsg($0)) } ?? "SQLite")
    }

    // MARK: Writes

    func backup(to url: URL) throws {
        var destination: OpaquePointer?
        guard sqlite3_open(url.path, &destination) == SQLITE_OK, let destination else {
            if let destination { sqlite3_close(destination) }
            throw NSError(domain: "Noty.DatabaseBackup", code: 1)
        }
        defer { sqlite3_close(destination) }
        try FileManager.default.setAttributes([.posixPermissions: 0o600], ofItemAtPath: url.path)
        guard let backup = sqlite3_backup_init(destination, "main", db, "main") else {
            throw NSError(domain: "Noty.DatabaseBackup", code: 2)
        }
        let result = sqlite3_backup_step(backup, -1)
        let finish = sqlite3_backup_finish(backup)
        guard result == SQLITE_DONE, finish == SQLITE_OK else {
            throw NSError(domain: "Noty.DatabaseBackup", code: Int(result))
        }
    }

    @discardableResult
    func upsert(_ n: Note) -> Bool {
        guard !isReadOnly, !unreadable.contains(n.id) else { return false }
        // Sealed before anything is touched: a body that cannot be encrypted must
        // not replace the one already saved.
        let sealed: Data
        do { sealed = try crypto.seal(Data(n.body.utf8)) } catch {
            NSLog("Noty: note not saved — \(error.localizedDescription)")
            return false
        }
        let sql = """
        INSERT INTO notes (id,title,body,color,created,modified,archived,sort_order,pinned,text_direction,deleted_at)
        VALUES (?,?,?,?,?,?,?,?,?,?,?)
        ON CONFLICT(id) DO UPDATE SET
          title=excluded.title, body=excluded.body, color=excluded.color,
          modified=excluded.modified, archived=excluded.archived,
          sort_order=excluded.sort_order, pinned=excluded.pinned,
          text_direction=excluded.text_direction, deleted_at=excluded.deleted_at;
        """
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, sql, -1, &st, nil) == SQLITE_OK else { return false }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, n.id, -1, SQLITE_TRANSIENT)
        sqlite3_bind_text(st, 2, n.title, -1, SQLITE_TRANSIENT)
        _ = sealed.withUnsafeBytes { raw in
            sqlite3_bind_blob(st, 3, raw.baseAddress, Int32(sealed.count), SQLITE_TRANSIENT)
        }
        sqlite3_bind_int(st, 4, Int32(n.color))
        sqlite3_bind_double(st, 5, n.created.timeIntervalSince1970)
        sqlite3_bind_double(st, 6, n.modified.timeIntervalSince1970)
        sqlite3_bind_int(st, 7, n.archived ? 1 : 0)
        sqlite3_bind_double(st, 8, n.order)
        sqlite3_bind_int(st, 9, n.pinned ? 1 : 0)
        sqlite3_bind_text(st, 10, n.textDirection.rawValue, -1, SQLITE_TRANSIENT)
        if let deleted = n.deletedAt { sqlite3_bind_double(st, 11, deleted.timeIntervalSince1970) }
        if sqlite3_step(st) != SQLITE_DONE {
            NSLog("Noty: upsert failed — \(String(cString: sqlite3_errmsg(db)))")
            return false
        }
        return true
    }

    func upsertAtomically(_ notes: [Note]) -> Bool {
        guard sqlite3_exec(db, "BEGIN IMMEDIATE;", nil, nil, nil) == SQLITE_OK else { return false }
        for note in notes {
            guard upsert(note) else {
                _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
                return false
            }
        }
        guard sqlite3_exec(db, "COMMIT;", nil, nil, nil) == SQLITE_OK else {
            _ = sqlite3_exec(db, "ROLLBACK;", nil, nil, nil)
            return false
        }
        return true
    }

    func delete(id: String) {
        guard !isReadOnly else { return }
        var st: OpaquePointer?
        guard sqlite3_prepare_v2(db, "DELETE FROM notes WHERE id=?;", -1, &st, nil) == SQLITE_OK else { return }
        defer { sqlite3_finalize(st) }
        sqlite3_bind_text(st, 1, id, -1, SQLITE_TRANSIENT)
        sqlite3_step(st)
    }
}
