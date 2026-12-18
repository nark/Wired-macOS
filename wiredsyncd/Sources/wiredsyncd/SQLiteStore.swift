import Foundation
import SQLite3
final class SQLiteStore {
    private var db: OpaquePointer?
    private let queue = DispatchQueue(label: "fr.read-write.wiredsyncd.sqlite")

    init(path: String) throws {
        if sqlite3_open(path, &db) != SQLITE_OK {
            throw NSError(domain: "wiredsyncd", code: 1, userInfo: [NSLocalizedDescriptionKey: "Unable to open sqlite db"])
        }
        try configureDatabase()
        try execute("""
        CREATE TABLE IF NOT EXISTS sync_pairs (
          id TEXT PRIMARY KEY,
          remote_path TEXT NOT NULL,
          local_path TEXT NOT NULL,
          mode TEXT NOT NULL,
          delete_remote_enabled INTEGER NOT NULL DEFAULT 0,
          exclude_patterns TEXT NOT NULL DEFAULT '',
          endpoint_json TEXT NOT NULL,
          paused INTEGER NOT NULL,
          created_at REAL NOT NULL,
          updated_at REAL NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS op_queue (
          id INTEGER PRIMARY KEY AUTOINCREMENT,
          pair_id TEXT NOT NULL,
          op_kind TEXT NOT NULL,
          payload TEXT NOT NULL,
          created_at REAL NOT NULL
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS uploaded_items (
          pair_id TEXT NOT NULL,
          relative_path TEXT NOT NULL,
          size INTEGER NOT NULL,
          modification_time REAL NOT NULL,
          updated_at REAL NOT NULL,
          PRIMARY KEY(pair_id, relative_path)
        );
        """)
        try execute("""
        CREATE TABLE IF NOT EXISTS synced_items (
          pair_id TEXT NOT NULL,
          relative_path TEXT NOT NULL,
          is_directory INTEGER NOT NULL,
          size INTEGER NOT NULL,
          local_modification_time REAL NOT NULL,
          remote_modification_time REAL,
          PRIMARY KEY(pair_id, relative_path)
        );
        """)
        // Uploads in progress, to resume a partial file only if it has the same content.
        try execute("""
        CREATE TABLE IF NOT EXISTS pending_uploads (
          pair_id TEXT NOT NULL,
          relative_path TEXT NOT NULL,
          size INTEGER NOT NULL,
          modification_time REAL NOT NULL,
          PRIMARY KEY(pair_id, relative_path)
        );
        """)
        try execute("ALTER TABLE sync_pairs ADD COLUMN delete_remote_enabled INTEGER NOT NULL DEFAULT 0;")
        try execute("ALTER TABLE sync_pairs ADD COLUMN exclude_patterns TEXT NOT NULL DEFAULT '';")
        try execute("ALTER TABLE sync_pairs ADD COLUMN endpoint_json TEXT;")
    }

    deinit {
        let handle = queue.sync { db }
        if let handle { sqlite3_close(handle) }
    }

    func execute(_ sql: String) throws {
        try queue.sync {
            guard let db else { return }
            var err: UnsafeMutablePointer<Int8>?
            if sqlite3_exec(db, sql, nil, nil, &err) != SQLITE_OK {
                let msg = err.map { String(cString: $0) } ?? sqliteMessage(db)
                sqlite3_free(err)
                // Ignore duplicate-column migration attempt
                if msg.localizedCaseInsensitiveContains("duplicate column") {
                    return
                }
                throw NSError(domain: "wiredsyncd", code: 2, userInfo: [NSLocalizedDescriptionKey: msg])
            }
        }
    }

    func upsert(pair: SyncPair) throws {
        let endpointData = try JSONEncoder().encode(pair.endpoint)
        let endpointJSON = String(decoding: endpointData, as: UTF8.self)
        let excludePatternsJSON = pair.excludePatterns.joined(separator: "\n")

        try queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO sync_pairs(id, remote_path, local_path, mode, delete_remote_enabled, exclude_patterns, endpoint_json, paused, created_at, updated_at)
            VALUES(?, ?, ?, ?, ?, ?, ?, ?, ?, ?)
            ON CONFLICT(id) DO UPDATE SET
              remote_path=excluded.remote_path,
              local_path=excluded.local_path,
              mode=excluded.mode,
              delete_remote_enabled=excluded.delete_remote_enabled,
              exclude_patterns=excluded.exclude_patterns,
              endpoint_json=excluded.endpoint_json,
              paused=excluded.paused,
              updated_at=excluded.updated_at;
            """
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }

            sqlite3_bind_text(stmt, 1, pair.id, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 2, pair.remotePath, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 3, pair.localPath, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 4, pair.mode.rawValue, -1, SQLiteBindings.transient)
            sqlite3_bind_int(stmt, 5, pair.deleteRemoteEnabled ? 1 : 0)
            sqlite3_bind_text(stmt, 6, excludePatternsJSON, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 7, endpointJSON, -1, SQLiteBindings.transient)
            sqlite3_bind_int(stmt, 8, pair.paused ? 1 : 0)
            sqlite3_bind_double(stmt, 9, pair.createdAt.timeIntervalSince1970)
            sqlite3_bind_double(stmt, 10, pair.updatedAt.timeIntervalSince1970)

            try stepDone(db, stmt: stmt)
        }
    }

    func remove(id: String) throws {
        try execute("DELETE FROM sync_pairs WHERE id = '\(id.replacingOccurrences(of: "'", with: "''"))';")
        for table in ["uploaded_items", "synced_items", "pending_uploads"] {
            try execute("DELETE FROM \(table) WHERE pair_id = '\(id.replacingOccurrences(of: "'", with: "''"))';")
        }
    }

    func enqueue(pairID: String, opKind: String, payload: String) throws {
        try queue.sync {
            guard let db else { return }
            let sql = "INSERT INTO op_queue(pair_id, op_kind, payload, created_at) VALUES(?, ?, ?, ?);"
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 2, opKind, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 3, payload, -1, SQLiteBindings.transient)
            sqlite3_bind_double(stmt, 4, Date().timeIntervalSince1970)
            try stepDone(db, stmt: stmt)
        }
    }

    func queueDepth() -> Int {
        queue.sync {
            guard let db else { return 0 }
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, "SELECT COUNT(*) FROM op_queue;", -1, &stmt, nil) == SQLITE_OK else { return 0 }
            defer { sqlite3_finalize(stmt) }
            guard sqlite3_step(stmt) == SQLITE_ROW else { return 0 }
            return Int(sqlite3_column_int(stmt, 0))
        }
    }

    func uploadedSnapshot(pairID: String, relativePath: String) -> UploadedItemSnapshot? {
        queue.sync {
            guard let db else { return nil }
            let sql = """
            SELECT relative_path, size, modification_time
            FROM uploaded_items
            WHERE pair_id = ? AND relative_path = ?;
            """
            var stmt: OpaquePointer?
            guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else { return nil }
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 2, relativePath, -1, SQLiteBindings.transient)
            guard sqlite3_step(stmt) == SQLITE_ROW else { return nil }
            let path = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? relativePath
            let size = UInt64(max(0, sqlite3_column_int64(stmt, 1)))
            let modificationTime = sqlite3_column_double(stmt, 2)
            return UploadedItemSnapshot(relativePath: path, size: size, modificationTime: modificationTime)
        }
    }

    func markUploaded(pairID: String, relativePath: String, size: UInt64, modificationTime: TimeInterval) throws {
        try queue.sync {
            guard let db else { return }
            let sql = """
            INSERT INTO uploaded_items(pair_id, relative_path, size, modification_time, updated_at)
            VALUES(?, ?, ?, ?, ?)
            ON CONFLICT(pair_id, relative_path) DO UPDATE SET
              size=excluded.size,
              modification_time=excluded.modification_time,
              updated_at=excluded.updated_at;
            """
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 2, relativePath, -1, SQLiteBindings.transient)
            sqlite3_bind_int64(stmt, 3, sqlite3_int64(size))
            sqlite3_bind_double(stmt, 4, modificationTime)
            sqlite3_bind_double(stmt, 5, Date().timeIntervalSince1970)
            try stepDone(db, stmt: stmt)
        }
    }

    func pruneUploadedSnapshots(pairID: String, keeping relativePaths: Set<String>) throws {
        try queue.sync {
            guard let db else { return }
            let sql = "SELECT relative_path FROM uploaded_items WHERE pair_id = ?;"
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)

            var stalePaths: [String] = []
            while sqlite3_step(stmt) == SQLITE_ROW {
                let path = sqlite3_column_text(stmt, 0).map { String(cString: $0) } ?? ""
                if !relativePaths.contains(path) {
                    stalePaths.append(path)
                }
            }

            let deleteSQL = "DELETE FROM uploaded_items WHERE pair_id = ? AND relative_path = ?;"
            for stalePath in stalePaths {
                var deleteStmt: OpaquePointer?
                try prepare(db, sql: deleteSQL, into: &deleteStmt)
                sqlite3_bind_text(deleteStmt, 1, pairID, -1, SQLiteBindings.transient)
                sqlite3_bind_text(deleteStmt, 2, stalePath, -1, SQLiteBindings.transient)
                try stepDone(db, stmt: deleteStmt)
                sqlite3_finalize(deleteStmt)
            }
        }
    }

    func clearUploadedSnapshots(pairID: String) throws {
        try queue.sync {
            guard let db else { return }
            let sql = "DELETE FROM uploaded_items WHERE pair_id = ?;"
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
            try stepDone(db, stmt: stmt)
        }
    }

    func removeUploadedSnapshot(pairID: String, relativePath: String) throws {
        try queue.sync {
            guard let db else { return }
            let sql = "DELETE FROM uploaded_items WHERE pair_id = ? AND relative_path = ?;"
            var stmt: OpaquePointer?
            try prepare(db, sql: sql, into: &stmt)
            defer { sqlite3_finalize(stmt) }
            sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
            sqlite3_bind_text(stmt, 2, relativePath, -1, SQLiteBindings.transient)
            try stepDone(db, stmt: stmt)
        }
    }

    // MARK: - Last common state

    /// Every known path of a pair, including the uploads recorded by older versions.
    func syncedItems(pairID: String) throws -> [String: SyncedItem] {
        try queue.sync {
            guard let db else { return [:] }
            var items: [String: SyncedItem] = [:]
            try read(db, "SELECT relative_path, size, modification_time FROM uploaded_items WHERE pair_id = ?;", pairID) { row in
                items[row.text(0)] = SyncedItem(isDirectory: false, size: row.unsigned(1), localModificationTime: row.double(2) ?? 0,
                                                remoteModificationTime: nil, isLegacy: true)
            }
            let sql = """
            SELECT relative_path, is_directory, size, local_modification_time, remote_modification_time
            FROM synced_items WHERE pair_id = ?;
            """
            try read(db, sql, pairID) { row in
                items[row.text(0)] = SyncedItem(isDirectory: row.unsigned(1) != 0, size: row.unsigned(2),
                                                localModificationTime: row.double(3) ?? 0, remoteModificationTime: row.double(4))
            }
            return items
        }
    }

    func setSynced(_ item: SyncedItem?, pairID: String, relativePath: String) throws {
        try queue.sync {
            guard let db else { return }
            try run(db, "DELETE FROM uploaded_items WHERE pair_id = ? AND relative_path = ?;", [pairID, relativePath])
            guard let item else {
                try run(db, "DELETE FROM synced_items WHERE pair_id = ? AND relative_path = ?;", [pairID, relativePath])
                return
            }
            try run(db, "INSERT OR REPLACE INTO synced_items VALUES(?, ?, ?, ?, ?, ?);", [
                pairID, relativePath, item.isDirectory ? 1.0 : 0.0, Double(item.size), item.localModificationTime, item.remoteModificationTime
            ])
        }
    }

    func clearSyncedItems(pairID: String) throws {
        try queue.sync {
            guard let db else { return }
            try run(db, "DELETE FROM synced_items WHERE pair_id = ?;", [pairID])
            try run(db, "DELETE FROM uploaded_items WHERE pair_id = ?;", [pairID])
        }
    }

    // MARK: - Uploads in progress

    func isPendingUpload(pairID: String, relativePath: String, size: UInt64, modificationTime: TimeInterval) throws -> Bool {
        try queue.sync {
            guard let db else { return false }
            var found = false
            try read(db, "SELECT relative_path, size, modification_time FROM pending_uploads WHERE pair_id = ?;", pairID) { row in
                if row.text(0) == relativePath, row.unsigned(1) == size, row.double(2) == modificationTime { found = true }
            }
            return found
        }
    }

    func setPendingUpload(pairID: String, relativePath: String, size: UInt64, modificationTime: TimeInterval) throws {
        try queue.sync {
            guard let db else { return }
            try run(db, "INSERT OR REPLACE INTO pending_uploads VALUES(?, ?, ?, ?);", [pairID, relativePath, Double(size), modificationTime])
        }
    }

    func removePendingUpload(pairID: String, relativePath: String) throws {
        try queue.sync {
            guard let db else { return }
            try run(db, "DELETE FROM pending_uploads WHERE pair_id = ? AND relative_path = ?;", [pairID, relativePath])
        }
    }

    private struct Row {
        let statement: OpaquePointer?
        func text(_ column: Int32) -> String { sqlite3_column_text(statement, column).map { String(cString: $0) } ?? "" }
        func unsigned(_ column: Int32) -> UInt64 { UInt64(max(0, sqlite3_column_int64(statement, column))) }
        func double(_ column: Int32) -> Double? {
            sqlite3_column_type(statement, column) == SQLITE_NULL ? nil : sqlite3_column_double(statement, column)
        }
    }

    private func read(_ db: OpaquePointer, _ sql: String, _ pairID: String, row: (Row) -> Void) throws {
        var stmt: OpaquePointer?
        try prepare(db, sql: sql, into: &stmt)
        defer { sqlite3_finalize(stmt) }
        sqlite3_bind_text(stmt, 1, pairID, -1, SQLiteBindings.transient)
        var result = sqlite3_step(stmt)
        while result == SQLITE_ROW {
            row(Row(statement: stmt))
            result = sqlite3_step(stmt)
        }
        // An incomplete list would look like files that were never synchronised.
        guard result == SQLITE_DONE else {
            throw NSError(domain: "wiredsyncd", code: 4, userInfo: [NSLocalizedDescriptionKey: sqliteMessage(db)])
        }
    }

    private func run(_ db: OpaquePointer, _ sql: String, _ values: [Any?]) throws {
        var stmt: OpaquePointer?
        try prepare(db, sql: sql, into: &stmt)
        defer { sqlite3_finalize(stmt) }
        for (index, value) in values.enumerated() {
            let position = Int32(index + 1)
            switch value {
            case let text as String: sqlite3_bind_text(stmt, position, text, -1, SQLiteBindings.transient)
            case let number as Double: sqlite3_bind_double(stmt, position, number)
            default: sqlite3_bind_null(stmt, position)
            }
        }
        try stepDone(db, stmt: stmt)
    }

    private func configureDatabase() throws {
        guard let db else { return }
        sqlite3_busy_timeout(db, 5_000)
        try execute("PRAGMA journal_mode=WAL;")
        try execute("PRAGMA synchronous=NORMAL;")
        try execute("PRAGMA foreign_keys=ON;")
    }

    private func prepare(_ db: OpaquePointer, sql: String, into stmt: inout OpaquePointer?) throws {
        guard sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK else {
            throw NSError(domain: "wiredsyncd", code: 3, userInfo: [NSLocalizedDescriptionKey: sqliteMessage(db)])
        }
    }

    private func stepDone(_ db: OpaquePointer, stmt: OpaquePointer?) throws {
        guard sqlite3_step(stmt) == SQLITE_DONE else {
            throw NSError(domain: "wiredsyncd", code: 4, userInfo: [NSLocalizedDescriptionKey: sqliteMessage(db)])
        }
    }

    private func sqliteMessage(_ db: OpaquePointer) -> String {
        sqlite3_errmsg(db).map { String(cString: $0) } ?? "sqlite error"
    }
}
