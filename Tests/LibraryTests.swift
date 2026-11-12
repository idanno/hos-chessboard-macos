import Foundation
import SQLite3

@main struct LibraryTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        try testTagCacheMigration(at: temp.appendingPathComponent("legacy.sqlite"))
        let concurrent = GameLibrary(url: temp.appendingPathComponent("concurrent.sqlite"))
        let imported = DispatchSemaphore(value: 0)
        DispatchQueue.global().async {
            try! concurrent.save(pgn: "[White \"Background\"]\n1. e4 *")
            imported.signal()
        }
        check(imported.wait(timeout: .now() + 5) == .success, "Background import finishes while main queue is occupied")
        try concurrent.save(pgn: "[White \"Main\"]\n1. d4 *")
        check(concurrent.entries.count == 2, "Main-thread save publishes both committed games")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        check(concurrent.entries.count == 2, "Delayed import publication cannot overwrite a newer library snapshot")
        let nulText = "[White \"Null\0Byte\"]\n1. e4 {annotation\0preserved} *"
        let nulDatabase = temp.appendingPathComponent("nul.sqlite")
        var nulLibrary: GameLibrary? = GameLibrary(url: nulDatabase)
        try nulLibrary!.save(pgn: nulText)
        let nulID = nulLibrary!.entries[0].id
        check(try nulLibrary!.pgn(id: nulID, originalImport: true) == nulText, "Original import preserves embedded NUL bytes")
        nulLibrary = nil
        nulLibrary = GameLibrary(url: nulDatabase)
        check(nulLibrary!.error == nil && nulLibrary!.entries.first?.white == "Null\0Byte", "Imported NUL cannot truncate a stored game or break reopening")
        let database = temp.appendingPathComponent("library.sqlite")
        let pgn = "[White \"Alice\"]\n[Black \"Bob\"]\n[Result \"*\"]\n\n1. e4 {keep this comment} e5 (1... c5) *"
        var library: GameLibrary? = GameLibrary(url: database)
        check(library!.error == nil, "Database opens")
        check(try library!.save(pgn: pgn) == 1, "Saves a game")
        check(try library!.save(pgn: pgn) == 0, "Duplicate skipped")
        let id = library!.entries[0].id
        check(try library!.pgn(id: id, originalImport: true) == pgn, "Preserves annotations and original text")
        library = nil
        library = GameLibrary(url: database)
        check(library!.entries.count == 1 && library!.entries[0].id == id, "Stable games survive reopening")
        check(try PGNGame.parse(library!.pgn(id: id))[0].moves.count == 2, "Stored game playable")
        do { try library!.save(pgn: pgn + "\n[White \"Bad\"]\n1. e5 *"); fatalError("Accepted illegal game") } catch {}
        check(library!.entries.count == 1, "Malformed batch leaves library intact")
        // Force a failure on the second insert to prove transactional rollback.
        var db: OpaquePointer?
        sqlite3_open(database.path, &db)
        sqlite3_exec(db, "CREATE TRIGGER fail_insert BEFORE INSERT ON games WHEN NEW.white='Fail' BEGIN SELECT RAISE(ABORT,'test failure'); END", nil, nil, nil)
        let batch = "[White \"New\"]\n1. d4 *\n\n[White \"Fail\"]\n1. c4 *"
        do { try library!.save(pgn: batch); fatalError("Expected transaction failure") } catch {}
        try library!.reload()
        check(library!.entries.count == 1, "Failed SQL transaction rolls back earlier game")
        sqlite3_close(db)
        let archives = temp.appendingPathComponent("Games")
        try FileManager.default.createDirectory(at: archives, withIntermediateDirectories: true)
        try "[White \"Archive\"]\n1. d4 *".write(to: archives.appendingPathComponent("old.pgn"), atomically: true, encoding: .utf8)
        library!.migrateArchives(at: archives)
        library!.migrateArchives(at: archives)
        check(library!.entries.count == 2, "Archive migration idempotent")
        let file = temp.appendingPathComponent("sample.pgn")
        try pgn.write(to: file, atomically: true, encoding: .utf8)
        check(try GameImport.read(file).games.count == 1, "PGN importer")
        for ext in ["cbv", "2cbh", "2cbv", "cbf"] {
            do { _ = try GameImport.read(temp.appendingPathComponent("sample." + ext)); fatalError("Unsupported format accepted") }
            catch { check(error.localizedDescription.contains("not supported directly"), "Conversion instruction") }
        }
        let helper = URL(fileURLWithPath: "build/cbh-reader")
        let fixtures = URL(fileURLWithPath: "Tests/Fixtures/CBH")
        for folder in ["NormalGames", "WithVariations", "ManyPromotions", "NonStandard", "NormalNoPop"] {
            let files = try FileManager.default.contentsOfDirectory(at: fixtures.appendingPathComponent(folder), includingPropertiesForKeys: nil)
            let cbh = files.first { $0.pathExtension == "cbh" }!
            var reference = try String(contentsOf: files.first { $0.pathExtension == "pgn" }!, encoding: .utf8)
            // The large upstream PGN has non-PGN results such as 1/2-0 later
            // in the collection. Compare its first 56 standard-result games.
            if folder == "NormalGames" {
                let starts = try NSRegularExpression(pattern: "(?m)^\\[Event ").matches(in: reference, range: NSRange(reference.startIndex..., in: reference))
                reference = (reference as NSString).substring(to: starts[56].range.location)
            }
            // Correct a documented move-number typo in the upstream reference only.
            if folder == "WithVariations" { reference = reference.replacingOccurrences(of: "} 4. Qd2", with: "} 14. Qd2") }
            let expected = try PGNGame.parse(reference)
            let actual = try GameImport.read(cbh, helperURL: helper).games
            check(folder == "NormalGames" ? actual.count >= expected.count : actual.count == expected.count, "\(folder) game count")
            for (i, pair) in zip(actual, expected).enumerated() {
                check(pair.0.records.map(\.uci) == pair.1.records.map(\.uci), "\(folder) game \(i) main line matches PGN")
                check(pair.0.initialState.fen == pair.1.initialState.fen, "\(folder) initial FEN")
                check(pair.0.result == pair.1.result, "\(folder) result")
            }
        }
        try Data("not sqlite".utf8).write(to: temp.appendingPathComponent("bad.sqlite"))
        let broken = GameLibrary(url: temp.appendingPathComponent("bad.sqlite"))
        check(broken.error != nil, "Corruption reported")
        check(try Data(contentsOf: broken.url) == Data("not sqlite".utf8), "Corrupt source preserved")
        print("Library/import tests passed: \(checks) checks")
    }

    static func testTagCacheMigration(at url: URL) throws {
        var db: OpaquePointer?
        check(sqlite3_open(url.path, &db) == SQLITE_OK, "Legacy fixture opens")
        defer { sqlite3_close(db) }
        func execute(_ sql: String) {
            check(sqlite3_exec(db, sql, nil, nil, nil) == SQLITE_OK,
                  "Legacy fixture SQL succeeds: \(String(cString: sqlite3_errmsg(db)))")
        }
        func scalar(_ sql: String) -> String {
            var statement: OpaquePointer?
            check(sqlite3_prepare_v2(db, sql, -1, &statement, nil) == SQLITE_OK, "Migration verification query prepares")
            defer { sqlite3_finalize(statement) }
            check(sqlite3_step(statement) == SQLITE_ROW, "Migration verification query returns a row")
            return String(cString: sqlite3_column_text(statement, 0))
        }
        let pgn = try PGNGame.parse("[White \"Legacy\"]\n[Title \"Preserved title\"]\n1. e4 *")[0].pgn
        execute("CREATE TABLE games (id TEXT PRIMARY KEY, fingerprint TEXT UNIQUE NOT NULL, pgn TEXT NOT NULL, white TEXT NOT NULL, black TEXT NOT NULL, event TEXT NOT NULL, game_date TEXT NOT NULL, result TEXT NOT NULL, plies INTEGER NOT NULL, source TEXT NOT NULL, import_id TEXT, added REAL NOT NULL)")
        execute("INSERT INTO games VALUES ('legacy-id','\(GameLibrary.fingerprint(pgn))','\(pgn.replacingOccurrences(of: "'", with: "''"))','Legacy','Black','?','????.??.??','*',1,'Test',NULL,0)")
        execute("PRAGMA user_version=1")
        execute("CREATE TRIGGER fail_backfill BEFORE UPDATE ON games BEGIN SELECT RAISE(ABORT,'migration test failure'); END")

        let failed = GameLibrary(url: url)
        check(failed.error?.contains("migration test failure") == true, "Backfill failure is surfaced")
        check(scalar("PRAGMA user_version") == "1", "Failed migration retains its old version")
        check(scalar("SELECT COUNT(*) FROM pragma_table_info('games') WHERE name='tags_json'") == "0",
              "Failed migration rolls back its new column")
        check(scalar("SELECT pgn FROM games") == pgn, "Failed migration preserves the original game")

        execute("DROP TRIGGER fail_backfill")
        var upgraded: GameLibrary? = GameLibrary(url: url)
        check(upgraded!.error == nil && upgraded!.entries.count == 1, "Reopening retries a failed migration successfully")
        check(upgraded!.entries[0].tags["Title"] == "Preserved title", "Successful migration preserves custom tags")
        check(scalar("PRAGMA user_version") == String(GameLibrary.schemaVersion), "Successful migration updates its version")
        check(scalar("SELECT tags_json FROM games") != "", "Successful migration fills its tag cache")
        upgraded = nil

        // Earlier local builds could commit the column before the backfill and
        // version. Verify that an already affected library can also reopen.
        execute("PRAGMA user_version=1")
        execute("UPDATE games SET tags_json=''")
        let partial = GameLibrary(url: url)
        check(partial.error == nil && partial.entries.count == 1, "Partially applied earlier migration recovers on open")
        check(partial.entries[0].tags["Title"] == "Preserved title", "Partial migration recovery backfills custom tags")
        check(try partial.pgn(id: "legacy-id") == pgn, "Partial migration recovery preserves PGN and row identity")
        check(scalar("PRAGMA user_version") == String(GameLibrary.schemaVersion), "Partial migration recovery completes the version update")
    }
}
