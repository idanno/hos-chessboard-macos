import Foundation
import Combine
import SQLite3
import CryptoKit

struct LibraryEntry: Identifiable {
    let id: String
    let white: String
    let black: String
    let event: String
    let date: String
    let result: String
    let plies: Int
    let source: String
    var tags: [String: String] = [:]
    var title: String { tags["Title"].flatMap { $0.isEmpty ? nil : $0 } ?? "\(white) — \(black)" }
    var searchable: String { ([white, black, event, date, result, source] + tags.filter { !PGNMetadata.protectedTags.contains($0.key) }.map(\.value)).joined(separator: " ") }
}

struct LibraryError: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

/// SQLite stores canonical games separately from original PGN imports. All
/// writes are transactional; a failed import never leaves a partial game list.
final class GameLibrary: ObservableObject {
    static let schemaVersion = 2
    @Published private(set) var entries: [LibraryEntry] = []
    @Published var error: String?
    @Published var message: String?
    @Published var importing = false
    private var db: OpaquePointer?
    let url: URL
    private let transient = unsafeBitCast(-1, to: sqlite3_destructor_type.self)
    /// Serializes transactions and snapshots; imports may commit on a background queue.
    private let writeLock = NSRecursiveLock()
    private var snapshotRevision = 0 // Accessed under writeLock.
    private var publishedRevision = 0 // Accessed only on the main thread.

    init(url: URL? = nil) {
        let args = CommandLine.arguments
        if let url { self.url = url }
        else if let i = args.firstIndex(of: "--session-file"), i + 1 < args.count {
            self.url = URL(fileURLWithPath: args[i + 1]).deletingLastPathComponent().appendingPathComponent("games.sqlite")
        } else {
            self.url = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask).first!
                .appendingPathComponent("HOS Board/games.sqlite")
        }
        do {
            try FileManager.default.createDirectory(at: self.url.deletingLastPathComponent(), withIntermediateDirectories: true)
            guard sqlite3_open_v2(self.url.path, &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, nil) == SQLITE_OK else { throw failure() }
            sqlite3_busy_timeout(db, 3000)
            try execute("PRAGMA foreign_keys=ON")
            try execute("PRAGMA journal_mode=WAL")
            try migrateSchema()
            try reload()
        } catch {
            self.error = "Game library unavailable: \(error.localizedDescription)"
            if let db { sqlite3_close(db) }; db = nil
        }
    }
    deinit { if let db { sqlite3_close(db) } }
    private func failure() -> LibraryError {
        LibraryError(message: db.map { String(cString: sqlite3_errmsg($0)) } ?? "The game database is not available.")
    }
    private func execute(_ sql: String) throws {
        guard db != nil, sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK else { throw failure() }
    }
    private func prepare(_ sql: String) throws -> OpaquePointer {
        var stmt: OpaquePointer?
        guard db != nil, sqlite3_prepare_v2(db, sql, -1, &stmt, nil) == SQLITE_OK, let stmt else { throw failure() }
        return stmt
    }
    private func bind(_ values: [String], to stmt: OpaquePointer) {
        // PGN source can contain embedded NULs. Passing -1 silently truncates
        // it, potentially leaving a committed game with an unfinished header.
        for (i, value) in values.enumerated() {
            sqlite3_bind_text(stmt, Int32(i + 1), value, Int32(value.utf8.count), transient)
        }
    }
    private func text(_ stmt: OpaquePointer, _ index: Int32) -> String {
        guard let bytes = sqlite3_column_text(stmt, index) else { return "" }
        return String(decoding: UnsafeBufferPointer(start: bytes, count: Int(sqlite3_column_bytes(stmt, index))), as: UTF8.self)
    }
    private func migrateSchema() throws {
        // The column, its cached contents, and the version must commit together;
        // otherwise a failed backfill prevents the next launch from retrying.
        try execute("BEGIN IMMEDIATE")
        do {
            let storedVersion: Int = try {
                let version = try prepare("PRAGMA user_version")
                defer { sqlite3_finalize(version) }
                guard sqlite3_step(version) == SQLITE_ROW else { throw failure() }
                return Int(sqlite3_column_int(version, 0))
            }()
            guard storedVersion <= Self.schemaVersion else {
                throw LibraryError(message: "This library was created by a newer version of HOS Board.")
            }
            try execute("CREATE TABLE IF NOT EXISTS imports (id TEXT PRIMARY KEY, name TEXT NOT NULL, original_pgn TEXT NOT NULL)")
            try execute("CREATE TABLE IF NOT EXISTS games (id TEXT PRIMARY KEY, fingerprint TEXT UNIQUE NOT NULL, pgn TEXT NOT NULL, white TEXT NOT NULL, black TEXT NOT NULL, event TEXT NOT NULL, game_date TEXT NOT NULL, result TEXT NOT NULL, plies INTEGER NOT NULL, source TEXT NOT NULL, import_id TEXT REFERENCES imports(id), added REAL NOT NULL)")
            if storedVersion < 2 {
                // Also recover a partially applied migration from an earlier
                // build that added the column before committing its version.
                let hasTagCache: Bool = try {
                    let columns = try prepare("PRAGMA table_info(games)")
                    defer { sqlite3_finalize(columns) }
                    var status = sqlite3_step(columns)
                    while status == SQLITE_ROW {
                        if text(columns, 1) == "tags_json" { return true }
                        status = sqlite3_step(columns)
                    }
                    guard status == SQLITE_DONE else { throw failure() }
                    return false
                }()
                if !hasTagCache { try execute("ALTER TABLE games ADD COLUMN tags_json TEXT NOT NULL DEFAULT ''") }
                try backfillTagCache()
            }
            try execute("CREATE TABLE IF NOT EXISTS migrations (path TEXT PRIMARY KEY, digest TEXT NOT NULL)")
            try execute("PRAGMA user_version=\(Self.schemaVersion)")
            try execute("COMMIT")
        } catch {
            try? execute("ROLLBACK")
            throw error
        }
    }
    static func fingerprint(_ text: String) -> String {
        SHA256.hash(data: Data(text.utf8)).map { String(format: "%02x", $0) }.joined()
    }
    func reload() throws {
        writeLock.lock()
        defer { writeLock.unlock() }
        let rows = try fetchRows()
        publish { self.entries = rows }
    }

    /// Published state must change on the main thread; the database work that
    /// produces it may run elsewhere. Call while holding writeLock so queued
    /// snapshots cannot overwrite a newer update published directly on main.
    private func publish(_ update: @escaping () -> Void) {
        snapshotRevision += 1
        let revision = snapshotRevision
        let apply = {
            guard revision > self.publishedRevision else { return }
            self.publishedRevision = revision
            update()
        }
        if Thread.isMainThread { apply() } else { DispatchQueue.main.async(execute: apply) }
    }

    private func fetchRows() throws -> [LibraryEntry] {
        let stmt = try prepare("SELECT id,white,black,event,game_date,result,plies,source,tags_json,pgn FROM games ORDER BY added DESC, rowid DESC")
        defer { sqlite3_finalize(stmt) }
        var rows: [LibraryEntry] = []
        var status = sqlite3_step(stmt)
        while status == SQLITE_ROW {
            rows.append(LibraryEntry(id: text(stmt, 0), white: text(stmt, 1), black: text(stmt, 2), event: text(stmt, 3), date: text(stmt, 4), result: text(stmt, 5), plies: Int(sqlite3_column_int(stmt, 6)), source: text(stmt, 7), tags: try Self.decodeTags(text(stmt, 8), pgn: text(stmt, 9))))
            status = sqlite3_step(stmt)
        }
        guard status == SQLITE_DONE else { throw failure() }
        return rows
    }

    /// One-time header lex per legacy row while migrating to the tag cache.
    private func backfillTagCache() throws {
        let select = try prepare("SELECT id,pgn FROM games WHERE tags_json=''")
        defer { sqlite3_finalize(select) }
        let update = try prepare("UPDATE games SET tags_json=? WHERE id=?")
        defer { sqlite3_finalize(update) }
        var status = sqlite3_step(select)
        while status == SQLITE_ROW {
            let id = text(select, 0)
            let json = try Self.tagCacheData(try PGNGame.metadata(in: text(select, 1)))
            sqlite3_reset(update); sqlite3_clear_bindings(update)
            bind([json, id], to: update)
            guard sqlite3_step(update) == SQLITE_DONE else { throw failure() }
            status = sqlite3_step(select)
        }
        guard status == SQLITE_DONE else { throw failure() }
    }

    private static func tagCacheData(_ tags: [String: String]) throws -> String {
        String(decoding: try JSONEncoder().encode(tags), as: UTF8.self)
    }

    /// The cache covers normal loads; re-lex the PGN only when the cache is
    /// missing or unreadable, preserving the earlier behavior of surfacing a
    /// malformed row as a library error.
    private static func decodeTags(_ json: String, pgn: String) throws -> [String: String] {
        if let data = json.data(using: .utf8),
           let tags = try? JSONDecoder().decode([String: String].self, from: data), !tags.isEmpty {
            return tags
        }
        return try PGNGame.metadata(in: pgn)
    }
    @discardableResult
    func add(_ games: [PGNGame], source: String, originalPGN: String) throws -> Int {
        guard !games.isEmpty else { throw LibraryError(message: "No games were found.") }
        writeLock.lock()
        defer { writeLock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let importID = Self.fingerprint(originalPGN)
            let input = try prepare("INSERT OR IGNORE INTO imports(id,name,original_pgn) VALUES(?,?,?)")
            defer { sqlite3_finalize(input) }
            bind([importID, source, originalPGN], to: input)
            guard sqlite3_step(input) == SQLITE_DONE else { throw failure() }
            let stmt = try prepare("INSERT OR IGNORE INTO games(id,fingerprint,pgn,white,black,event,game_date,result,plies,source,import_id,added,tags_json) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)")
            defer { sqlite3_finalize(stmt) }
            var added = 0
            for game in games {
                sqlite3_reset(stmt); sqlite3_clear_bindings(stmt)
                let pgn = game.pgn
                bind([UUID().uuidString, Self.fingerprint(pgn), pgn, game.tags["White"] ?? "White", game.tags["Black"] ?? "Black", game.tags["Event"] ?? "?", game.tags["Date"] ?? "????.??.??", game.result.rawValue, String(game.moves.count), source, importID, String(Date().timeIntervalSince1970), try Self.tagCacheData(game.tags)], to: stmt)
                guard sqlite3_step(stmt) == SQLITE_DONE else { throw failure() }
                added += Int(sqlite3_changes(db))
            }
            try execute("COMMIT")
            let outcome = (added: added, rows: try fetchRows(),
                           text: "Added \(added) game(s); skipped \(games.count - added) duplicate(s).")
            publish { self.entries = outcome.rows; self.message = outcome.text }
            return added
        } catch { try? execute("ROLLBACK"); throw error }
    }
    @discardableResult
    func save(pgn: String, source: String = "Saved recording") throws -> Int {
        try add(PGNGame.parse(pgn), source: source, originalPGN: pgn)
    }
    func pgn(id: String, originalImport: Bool = false) throws -> String {
        writeLock.lock()
        defer { writeLock.unlock() }
        let sql = originalImport
            ? "SELECT imports.original_pgn FROM games JOIN imports ON games.import_id=imports.id WHERE games.id=?"
            : "SELECT pgn FROM games WHERE id=?"
        let stmt = try prepare(sql)
        defer { sqlite3_finalize(stmt) }
        bind([id], to: stmt)
        guard sqlite3_step(stmt) == SQLITE_ROW else { throw LibraryError(message: "The selected game could not be found.") }
        let stored = text(stmt, 0)
        if !originalImport && stored.contains("[HOSPositions \"") {
            return try PGNGame.parse(stored)[0].pgn
        }
        return stored
    }
    /// Update the same row and all searchable summary fields atomically. Keep
    /// the original imported source unchanged for archival export.
    func updateMetadata(id: String, tags: [String: String]) throws -> PGNGame {
        writeLock.lock()
        defer { writeLock.unlock() }
        let game = try PGNGame.parse(pgn(id: id))[0].updatingMetadata(tags)
        let edited = game.pgn
        try execute("BEGIN IMMEDIATE")
        do {
            let conflict = try prepare("SELECT id FROM games WHERE fingerprint=? AND id<>?")
            defer { sqlite3_finalize(conflict) }
            bind([Self.fingerprint(edited), id], to: conflict)
            if sqlite3_step(conflict) == SQLITE_ROW { throw MetadataError(message: "Another library game already has these moves and details. No changes were saved.") }
            let stmt = try prepare("UPDATE games SET fingerprint=?,pgn=?,white=?,black=?,event=?,game_date=?,result=?,tags_json=? WHERE id=?")
            defer { sqlite3_finalize(stmt) }
            bind([Self.fingerprint(edited), edited, tags["White"] ?? "?", tags["Black"] ?? "?",
                  tags["Event"] ?? "?", tags["Date"] ?? "????.??.??", game.result.rawValue, try Self.tagCacheData(tags), id], to: stmt)
            guard sqlite3_step(stmt) == SQLITE_DONE, sqlite3_changes(db) == 1 else { throw failure() }
            try execute("COMMIT")
            let rows = try fetchRows()
            publish { self.entries = rows; self.error = nil; self.message = "Game details saved" }
            return game
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Exports portable content rather than SQLite/WAL files. The lock keeps
    /// imports and games in the same committed view while another queue imports.
    func cloudSnapshot() throws -> CloudLibrarySnapshot {
        writeLock.lock()
        defer { writeLock.unlock() }
        // The instance lock covers threads using this connection; a read
        // transaction also covers a second process/connection sharing the DB.
        try execute("BEGIN DEFERRED")
        do {
            let input = try prepare("SELECT id,name,original_pgn FROM imports ORDER BY id")
            defer { sqlite3_finalize(input) }
            var imports: [CloudImport] = []
            var status = sqlite3_step(input)
            while status == SQLITE_ROW {
                imports.append(CloudImport(id: text(input, 0), name: text(input, 1), originalPGN: text(input, 2)))
                status = sqlite3_step(input)
            }
            guard status == SQLITE_DONE else { throw failure() }
            let query = try prepare("SELECT fingerprint,pgn,source,import_id FROM games ORDER BY fingerprint")
            defer { sqlite3_finalize(query) }
            var games: [CloudGame] = []
            status = sqlite3_step(query)
            while status == SQLITE_ROW {
                games.append(CloudGame(fingerprint: text(query, 0), pgn: text(query, 1), source: text(query, 2),
                                       importID: sqlite3_column_type(query, 3) == SQLITE_NULL ? nil : text(query, 3)))
                status = sqlite3_step(query)
            }
            guard status == SQLITE_DONE else { throw failure() }
            try execute("COMMIT")
            // The upload/merge boundary validates this immutable snapshot after
            // releasing the database lock, keeping PGN replay off the write path.
            return CloudLibrarySnapshot(games: games, imports: imports)
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Adds a fully validated union in one transaction. Local row IDs, edited
    /// metadata, and original-import associations are never replaced.
    @discardableResult
    func mergeCloudSnapshot(_ snapshot: CloudLibrarySnapshot) throws -> Int {
        let checked = try snapshot.validated()
        writeLock.lock()
        defer { writeLock.unlock() }
        try execute("BEGIN IMMEDIATE")
        do {
            let input = try prepare("INSERT OR IGNORE INTO imports(id,name,original_pgn) VALUES(?,?,?)")
            defer { sqlite3_finalize(input) }
            let inputCheck = try prepare("SELECT original_pgn FROM imports WHERE id=?")
            defer { sqlite3_finalize(inputCheck) }
            for imported in checked.snapshot.imports {
                sqlite3_reset(inputCheck); sqlite3_clear_bindings(inputCheck)
                bind([imported.id], to: inputCheck)
                let status = sqlite3_step(inputCheck)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw failure() }
                if status == SQLITE_ROW {
                    guard text(inputCheck, 0) == imported.originalPGN else {
                        throw CloudLibraryError(message: "A local original import has conflicting contents. No games were changed.")
                    }
                } else {
                    sqlite3_reset(input); sqlite3_clear_bindings(input)
                    bind([imported.id, imported.name, imported.originalPGN], to: input)
                    guard sqlite3_step(input) == SQLITE_DONE else { throw failure() }
                }
            }
            let insert = try prepare("INSERT OR IGNORE INTO games(id,fingerprint,pgn,white,black,event,game_date,result,plies,source,import_id,added,tags_json) VALUES(?,?,?,?,?,?,?,?,?,?,?,?,?)")
            defer { sqlite3_finalize(insert) }
            let existing = try prepare("SELECT pgn FROM games WHERE fingerprint=?")
            defer { sqlite3_finalize(existing) }
            var added = 0
            let timestamp = String(Date().timeIntervalSince1970)
            for game in checked.snapshot.games {
                sqlite3_reset(existing); sqlite3_clear_bindings(existing)
                bind([game.fingerprint], to: existing)
                let status = sqlite3_step(existing)
                guard status == SQLITE_ROW || status == SQLITE_DONE else { throw failure() }
                if status == SQLITE_ROW {
                    guard text(existing, 0) == game.pgn else {
                        throw CloudLibraryError(message: "A local game has conflicting contents. No games were changed.")
                    }
                    continue
                }
                let summary = checked.summaries[game.fingerprint]!
                sqlite3_reset(insert); sqlite3_clear_bindings(insert)
                bind([UUID().uuidString, game.fingerprint, game.pgn, summary.tags["White"] ?? "White",
                      summary.tags["Black"] ?? "Black", summary.tags["Event"] ?? "?",
                      summary.tags["Date"] ?? "????.??.??", summary.result, String(summary.plies),
                      game.source, game.importID ?? "", timestamp, try Self.tagCacheData(summary.tags)], to: insert)
                if game.importID == nil { sqlite3_bind_null(insert, 11) }
                guard sqlite3_step(insert) == SQLITE_DONE else { throw failure() }
                added += Int(sqlite3_changes(db))
            }
            // Prepare the published view before committing, so a malformed
            // legacy row cannot make a successful write look like a failure.
            let rows = try fetchRows()
            try execute("COMMIT")
            let text = "Merged Dropbox games: added \(added) game(s)."
            publish { self.entries = rows; self.error = nil; self.message = text }
            return added
        } catch { try? execute("ROLLBACK"); throw error }
    }

    /// Existing local archives are migrated once per content revision. Invalid
    /// files remain untouched and their names are reported, rather than dropped.
    func migrateArchives(at directory: URL) {
        writeLock.lock()
        defer { writeLock.unlock() }
        guard db != nil, FileManager.default.fileExists(atPath: directory.path) else { return }
        do {
            let files = try FileManager.default.contentsOfDirectory(at: directory, includingPropertiesForKeys: nil).filter { $0.pathExtension.lowercased() == "pgn" }
            var failures: [String] = []
            for file in files {
                do {
                    let contents = try String(contentsOf: file, encoding: .utf8)
                    let digest = Self.fingerprint(contents)
                    let query = try prepare("SELECT digest FROM migrations WHERE path=?")
                    bind([file.path], to: query)
                    let done = sqlite3_step(query) == SQLITE_ROW && text(query, 0) == digest
                    sqlite3_finalize(query)
                    if done { continue }
                    try save(pgn: contents, source: "Archive: " + file.lastPathComponent)
                    let record = try prepare("INSERT OR REPLACE INTO migrations(path,digest) VALUES(?,?)")
                    defer { sqlite3_finalize(record) }
                    bind([file.path, digest], to: record)
                    guard sqlite3_step(record) == SQLITE_DONE else { throw failure() }
                } catch { failures.append(file.lastPathComponent) }
            }
            if !failures.isEmpty { error = "Some archives could not be imported: " + failures.joined(separator: ", ") }
        } catch { self.error = error.localizedDescription }
    }
}
