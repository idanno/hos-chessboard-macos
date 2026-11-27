import Foundation
import SQLite3

@main struct CloudLibraryTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func rejected(_ message: String, _ operation: () throws -> Void) {
        do { try operation(); fatalError(message) }
        catch { checks += 1 }
    }
    static func canonical(_ pgn: String, source: String = "Test", importID: String? = nil) throws -> CloudGame {
        let text = try PGNGame.parse(pgn)[0].pgn
        return CloudGame(fingerprint: GameLibrary.fingerprint(text), pgn: text, source: source, importID: importID)
    }
    static func sql(_ database: URL, _ statement: String) throws {
        var db: OpaquePointer?
        guard sqlite3_open(database.path, &db) == SQLITE_OK else { fatalError("Open test database") }
        defer { sqlite3_close(db) }
        guard sqlite3_exec(db, statement, nil, nil, nil) == SQLITE_OK else { fatalError("Run test SQL: \(statement)") }
    }
    static func main() throws {
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent("hos-cloud-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: temp, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: temp) }
        let first = GameLibrary(url: temp.appendingPathComponent("first.sqlite"))
        let second = GameLibrary(url: temp.appendingPathComponent("second.sqlite"))
        let blank = CloudLibrarySnapshot()
        check(try blank.encoded() == CloudLibrarySnapshot.decode(blank.encoded()).encoded(), "Empty cloud document round trips stably")
        check(try first.mergeCloudSnapshot(blank) == 0 && first.entries.isEmpty, "Empty cloud does not change a fresh library")

        let original = "[White \"Alice\"]\n[Black \"Bob\"]\n\n1. e4 {original annotation} e5 (1... c5) *"
        let alternateOriginal = "[White \"Alice\"]\n[Black \"Bob\"]\n\n1. e4 {other annotation} e5 (1... e6) *"
        try first.save(pgn: original, source: "A annotated file")
        try first.save(pgn: "[White \"First Mac\"]\n1. d4 d5 *", source: "First Mac")
        try second.save(pgn: alternateOriginal, source: "Z annotated file")
        try second.save(pgn: "[White \"Second Mac\"]\n1. c4 c5 *", source: "Second Mac")
        let firstIDs = Dictionary(uniqueKeysWithValues: first.entries.map { ($0.white, $0.id) })
        let secondIDs = Dictionary(uniqueKeysWithValues: second.entries.map { ($0.white, $0.id) })
        let left = try first.cloudSnapshot(), right = try second.cloudSnapshot()
        let union = try left.merged(with: right)
        check(union.games.count == 3, "Canonical games deduplicate across Macs")
        check(union.imports.count == 4, "Distinct annotations survive deduplication")
        check(try union.encoded() == right.merged(with: left).encoded(), "Merge output is independent of order")
        check(try union.encoded() == union.merged(with: union).encoded(), "Union is idempotent")
        check(union.games.map(\.fingerprint) == union.games.map(\.fingerprint).sorted(), "Games are exported in stable content order")
        check(union.imports.map(\.id) == union.imports.map(\.id).sorted(), "Imports are exported in stable content order")
        check(union.games.first { $0.pgn.contains("[White \"Alice\"]") }?.source == "A annotated file", "Duplicate sources use a deterministic cloud winner")
        check(try first.mergeCloudSnapshot(union) == 1, "First Mac receives only the missing game")
        check(try second.mergeCloudSnapshot(union) == 1, "Second Mac receives only the missing game")
        check(try first.mergeCloudSnapshot(union) == 0, "Repeated local merge adds nothing")
        check(first.entries.count == 3 && second.entries.count == 3, "Both Macs contain the full union")
        for (name, id) in firstIDs { check(first.entries.first { $0.white == name }?.id == id, "First Mac keeps \(name)'s local ID") }
        for (name, id) in secondIDs { check(second.entries.first { $0.white == name }?.id == id, "Second Mac keeps \(name)'s local ID") }
        check(try first.pgn(id: firstIDs["Alice"]!, originalImport: true) == original, "First Mac keeps its original annotations")
        check(try second.pgn(id: secondIDs["Alice"]!, originalImport: true) == alternateOriginal, "Second Mac keeps its original annotations")
        check(second.entries.first { $0.white == "Alice" }?.source == "Z annotated file", "Merge does not overwrite an existing local source")
        check(try first.cloudSnapshot().imports.count == 4 && second.cloudSnapshot().imports.count == 4, "Both original annotation versions are archived locally")
        let afterConvergence = try first.cloudSnapshot().merged(with: second.cloudSnapshot())
        check(try afterConvergence.encoded() == union.encoded(), "Different retained local references converge to the same cloud document")

        let alice = firstIDs["Alice"]!
        let old = try PGNGame.parse(first.pgn(id: alice))[0]
        var editedTags = old.tags
        editedTags["Title"] = "Corrected title"
        _ = try first.updateMetadata(id: alice, tags: editedTags)
        let editedUnion = try first.cloudSnapshot().merged(with: union)
        check(editedUnion.games.count == 4, "Independent metadata edits retain both game versions")
        check(try first.mergeCloudSnapshot(editedUnion) == 1, "Original cloud version is added alongside a local edit")
        check(first.entries.first { $0.id == alice }?.tags["Title"] == "Corrected title", "Local metadata edit and ID remain intact")
        check(try first.pgn(id: alice, originalImport: true) == original, "Edited game still exports its original annotation source")
        check(try first.mergeCloudSnapshot(editedUnion) == 0, "Metadata versions also deduplicate on repeat")

        let escaped = "[White \"Null\0Byte\"]\n[Title \"雪 and \\\"quotes\\\"\"]\n\n1. Nf3 {note\0retained} *"
        let unicode = GameLibrary(url: temp.appendingPathComponent("unicode.sqlite"))
        try unicode.save(pgn: escaped)
        let unicodeDestination = GameLibrary(url: temp.appendingPathComponent("unicode-destination.sqlite"))
        let unicodeDocument = try CloudLibrarySnapshot.decode(unicode.cloudSnapshot().encoded())
        check(try unicodeDestination.mergeCloudSnapshot(unicodeDocument) == 1, "Unicode and embedded NUL import through cloud")
        check(try unicodeDestination.pgn(id: unicodeDestination.entries[0].id, originalImport: true) == escaped, "Original Unicode and NUL bytes survive")

        var recorder = GameRecorder()
        recorder.setObservationOnly(true)
        _ = recorder.play(ChessMove(from: 12, to: 36))
        let observed = GameLibrary(url: temp.appendingPathComponent("observed.sqlite"))
        try observed.save(pgn: recorder.pgn)
        let observedDocument = try CloudLibrarySnapshot.decode(observed.cloudSnapshot().encoded())
        check(try PGNGame.parse(observedDocument.games[0].pgn)[0].states.last == recorder.state, "Display-mode observations survive cloud serialization")

        var opening = GameRecorder()
        opening.setObservationOnly(true)
        _ = opening.play(opening.state.move(uci: "g1f3")!)
        let shortPGN = try PGNGame.parse(opening.pgn)[0].pgn
        let oldPGN = shortPGN.replacingOccurrences(of: "1. Nf3 *", with: "1. Ng1f3 *")
        let oldID = GameLibrary.fingerprint(oldPGN)
        let oldSnapshot = CloudLibrarySnapshot(games: [CloudGame(fingerprint: oldID, pgn: oldPGN, source: "Older Mac", importID: oldID)],
                                               imports: [CloudImport(id: oldID, name: "Recording", originalPGN: oldPGN)])
        let legacy = GameLibrary(url: temp.appendingPathComponent("legacy.sqlite"))
        check(try legacy.mergeCloudSnapshot(CloudLibrarySnapshot.decode(oldSnapshot.encoded())) == 1, "Sync accepts older Display spelling")
        let localID = legacy.entries[0].id
        check(try legacy.pgn(id: localID) == shortPGN, "Library exports short SAN for an older recording")
        check(try legacy.pgn(id: localID, originalImport: true) == oldPGN, "Archived original keeps its recorded spelling")
        check(try legacy.cloudSnapshot().encoded() == oldSnapshot.encoded(), "Sync preserves the older recording's content identity")

        let sameImport = union.imports[0]
        let renamedImport = CloudImport(id: sameImport.id, name: "AAA", originalPGN: sameImport.originalPGN)
        let importNames = try CloudLibrarySnapshot(imports: [sameImport]).merged(with: CloudLibrarySnapshot(imports: [renamedImport]))
        check(importNames.imports[0].name == min("AAA", sameImport.name), "Original import names merge deterministically")
        let noReference = try canonical("1. e4 *")
        let noReferenceLibrary = GameLibrary(url: temp.appendingPathComponent("no-reference.sqlite"))
        check(try noReferenceLibrary.mergeCloudSnapshot(CloudLibrarySnapshot(games: [noReference])) == 1, "Games without an original import are supported")
        check(try noReferenceLibrary.cloudSnapshot().games[0].importID == nil, "Null import references survive SQLite round trip")

        let intact = try first.cloudSnapshot().encoded()
        let extra = try canonical("[White \"Extra\"]\n1. b3 *")
        let invalidHash = CloudGame(fingerprint: String(repeating: "0", count: 64), pgn: extra.pgn, source: "Bad")
        rejected("Bad fingerprint accepted") {
            _ = try first.mergeCloudSnapshot(CloudLibrarySnapshot(games: [extra, invalidHash]))
        }
        check(try first.cloudSnapshot().encoded() == intact, "A malformed later game cannot cause a partial merge")
        rejected("Newer cloud format accepted") { _ = try first.mergeCloudSnapshot(CloudLibrarySnapshot(version: 2)) }
        rejected("Missing import accepted") {
            _ = try first.mergeCloudSnapshot(CloudLibrarySnapshot(games: [
                CloudGame(fingerprint: extra.fingerprint, pgn: extra.pgn, source: extra.source, importID: "missing")
            ]))
        }
        rejected("Repeated game identity accepted") { _ = try CloudLibrarySnapshot(games: [extra, extra]).encoded() }
        rejected("Repeated import identity accepted") { _ = try CloudLibrarySnapshot(imports: [sameImport, sameImport]).encoded() }
        rejected("Tampered original import accepted") {
            _ = try CloudLibrarySnapshot(imports: [CloudImport(id: sameImport.id, name: sameImport.name, originalPGN: "1. a3 *")]).encoded()
        }
        let invalidPGN = "1. e5 *"
        rejected("Illegal original import accepted") {
            _ = try CloudLibrarySnapshot(imports: [CloudImport(id: GameLibrary.fingerprint(invalidPGN), name: "bad", originalPGN: invalidPGN)]).encoded()
        }
        rejected("Illegal canonical game accepted") {
            _ = try CloudLibrarySnapshot(games: [CloudGame(fingerprint: GameLibrary.fingerprint(invalidPGN), pgn: invalidPGN, source: "bad")]).encoded()
        }
        let noncanonical = "1. e4 *"
        rejected("Noncanonical game accepted") {
            _ = try CloudLibrarySnapshot(games: [CloudGame(fingerprint: GameLibrary.fingerprint(noncanonical), pgn: noncanonical, source: "bad")]).encoded()
        }
        rejected("Multiple games in one identity accepted") {
            let batch = extra.pgn + noReference.pgn
            _ = try CloudLibrarySnapshot(games: [CloudGame(fingerprint: GameLibrary.fingerprint(batch), pgn: batch, source: "bad")]).encoded()
        }
        rejected("Malformed JSON accepted") { _ = try CloudLibrarySnapshot.decode(Data("{bad".utf8)) }
        rejected("Oversize data accepted") { _ = try CloudLibrarySnapshot.decode(Data(repeating: 32, count: CloudLibrarySnapshot.maximumBytes + 1)) }
        rejected("Oversize in-memory snapshot accepted") {
            _ = try CloudLibrarySnapshot(games: [CloudGame(fingerprint: extra.fingerprint, pgn: extra.pgn, source: String(repeating: "x", count: CloudLibrarySnapshot.maximumBytes))]).encoded()
        }
        check(try first.cloudSnapshot().encoded() == intact, "All rejected inputs preserve the existing library")

        let failingURL = temp.appendingPathComponent("transaction.sqlite")
        let transactional = GameLibrary(url: failingURL)
        try transactional.save(pgn: "[White \"Existing\"]\n1. Nf3 *")
        let transactionBefore = try transactional.cloudSnapshot().encoded()
        let sortedGames = union.games
        // Fail after at least one valid new row and all imports have been inserted.
        try sql(failingURL, "CREATE TRIGGER fail_cloud BEFORE INSERT ON games WHEN NEW.fingerprint='\(sortedGames[1].fingerprint)' BEGIN SELECT RAISE(ABORT,'test failure'); END")
        rejected("SQL transaction failure ignored") { _ = try transactional.mergeCloudSnapshot(union) }
        check(try transactional.cloudSnapshot().encoded() == transactionBefore, "SQL failure rolls back games and original imports")
        check(transactional.entries.count == 1, "Failed merge does not publish partial rows")

        let racing = GameLibrary(url: temp.appendingPathComponent("concurrent.sqlite"))
        let raceLock = NSLock()
        var inserted = 0
        var failures = 0
        DispatchQueue.concurrentPerform(iterations: 8) { _ in
            do {
                let count = try racing.mergeCloudSnapshot(union)
                raceLock.lock(); inserted += count; raceLock.unlock()
            } catch {
                raceLock.lock(); failures += 1; raceLock.unlock()
            }
        }
        try racing.reload()
        check(failures == 0 && inserted == 3, "Concurrent merges serialize without duplicate insertion")
        check(racing.entries.count == 3, "Concurrent merge publishes a complete library")
        RunLoop.current.run(until: Date().addingTimeInterval(0.05))
        check(racing.entries.count == 3, "Queued merge snapshots cannot replace a newer main-thread snapshot")
        check(try racing.cloudSnapshot().encoded() == union.encoded(), "Concurrent merges retain deterministic content")
        let reopened = GameLibrary(url: temp.appendingPathComponent("concurrent.sqlite"))
        check(try reopened.cloudSnapshot().encoded() == union.encoded(), "Merged data survives closing and reopening")

        let writer = GameLibrary(url: temp.appendingPathComponent("separate-connections.sqlite"))
        let reader = GameLibrary(url: writer.url)
        let finished = DispatchSemaphore(value: 0)
        let writeErrorsLock = NSLock()
        var writeErrors = 0
        DispatchQueue.global().async {
            defer { finished.signal() }
            do {
                for number in 0..<40 {
                    try writer.save(pgn: "[White \"Concurrent \(number)\"]\n1. a3 *")
                }
            } catch {
                writeErrorsLock.lock(); writeErrors += 1; writeErrorsLock.unlock()
            }
        }
        var snapshotsConsistent = true
        while finished.wait(timeout: .now()) != .success {
            let snapshot = try reader.cloudSnapshot()
            let available = Set(snapshot.imports.map(\.id))
            if snapshot.games.contains(where: { $0.importID.map { !available.contains($0) } ?? false }) {
                snapshotsConsistent = false
            }
        }
        writeErrorsLock.lock()
        let successfulWrites = writeErrors == 0
        writeErrorsLock.unlock()
        check(successfulWrites, "A separate SQLite connection can write while snapshots are read")
        check(snapshotsConsistent, "Every snapshot keeps games and imports in one committed SQLite view")
        check(try reader.cloudSnapshot().games.count == 40, "Snapshot sees all commits from the second connection")
        print("Cloud library tests passed: \(checks) checks")
    }
}
