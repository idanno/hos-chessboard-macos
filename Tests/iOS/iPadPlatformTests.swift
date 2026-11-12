import XCTest
@testable import HOSBoard

@MainActor
final class iPadPlatformTests: XCTestCase {
    private func temporaryDirectory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("hos-ipad-tests-" + UUID().uuidString)
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        return url
    }

    private func model(at directory: URL) -> AppModel {
        AppModel(game: GameSession(sessionURL: directory.appendingPathComponent("session.json")),
                 library: GameLibrary(url: directory.appendingPathComponent("games.sqlite")))
    }

    private func waitForImport(_ model: AppModel) async -> Bool {
        let deadline = Date().addingTimeInterval(10)
        while model.library.importing, Date() < deadline { try? await Task.sleep(nanoseconds: 50_000_000) }
        return !model.library.importing
    }

    func testBluetoothStartsOffAndBackgroundingInvalidatesBoardAndEngine() async throws {
        let original = UserDefaults.standard.object(forKey: "iPadBluetoothEnabled")
        UserDefaults.standard.removeObject(forKey: "iPadBluetoothEnabled")
        defer { UserDefaults.standard.set(original, forKey: "iPadBluetoothEnabled") }
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(at: directory)
        defer { model.suspend() }
        XCTAssertFalse(model.bluetoothEnabled)
        model.start()
        XCTAssertFalse(model.connected)
        XCTAssertFalse(model.supportsSquareLEDs)

        // Supply a deterministic connection snapshot without scanning Bluetooth.
        model.game.setConnection(true)
        model.study.setConnection(true)
        model.receive(BoardPosition(codes: ChessState.initial.codes))
        XCTAssertTrue(model.game.hasValidSnapshot)
        model.setMode(.analysis)
        model.suspend()
        // Session invalidation enqueues Combine updates; they must not restart a
        // search after the scene has already moved into the background.
        try await Task.sleep(nanoseconds: 400_000_000)
        XCTAssertFalse(model.game.hasValidSnapshot)
        XCTAssertFalse(model.study.hasValidSnapshot)
        XCTAssertNil(model.position)
        XCTAssertFalse(model.engine.searching)
        XCTAssertTrue(model.engine.lines.isEmpty)
    }

    func testPGNImportLoadsLibraryAndInvalidBatchMakesNoPartialInsert() async throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let model = model(at: directory)
        defer { model.suspend() }
        let good = directory.appendingPathComponent("opening.pgn")
        try "[Event \"iPad import test\"]\n[Result \"*\"]\n\n1. e4 e5 *\n".write(to: good, atomically: true, encoding: .utf8)
        model.importPGN(from: good)
        let goodFinished = await waitForImport(model)
        XCTAssertTrue(goodFinished)
        XCTAssertNil(model.library.error)
        XCTAssertEqual(model.library.entries.count, 1)
        XCTAssertEqual(model.study.selectedGame?.moves.count, 2)
        XCTAssertEqual(model.mode, .analysis)
        XCTAssertFalse(model.analysisUsesLiveBoard)

        let bad = directory.appendingPathComponent("invalid-batch.pgn")
        try "[Event \"Must roll back\"]\n[Result \"*\"]\n\n1. d4 d5 *\n\n[Event \"Invalid\"]\n[Result \"*\"]\n\n1. e5 *\n".write(to: bad, atomically: true, encoding: .utf8)
        model.importPGN(from: bad)
        let badFinished = await waitForImport(model)
        XCTAssertTrue(badFinished)
        XCTAssertNotNil(model.library.error)
        XCTAssertEqual(model.library.entries.count, 1)
        XCTAssertEqual(model.study.selectedGame?.moves.count, 2)
    }

    func testPGNExportSavesRequestedSnapshotWhileRecordingContinues() throws {
        let directory = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: directory) }
        let session = GameSession(sessionURL: directory.appendingPathComponent("session.json"))
        var exported: String?
        session.onSaveToLibrary = { pgn, _ in exported = pgn }
        session.savePGN()
        let request = try XCTUnwrap(session.exportRequest)
        XCTAssertTrue(session.playOffline(try XCTUnwrap(session.recorder.state.move(uci: "e2e4"))))
        XCTAssertNotEqual(session.recorder.pgn, request.pgn)
        session.completePGNExport(.success(directory.appendingPathComponent("export.pgn")), request: request)
        XCTAssertEqual(exported, request.pgn)
        XCTAssertNil(session.exportRequest)
    }
}
