import Foundation
import AppKit

/// Run without a UI or USB device, using --session-file <temporary path>.
@main
struct SessionTests {
    static var checks = 0
    static var failures = 0
    static let file: URL = {
        let args = CommandLine.arguments
        guard let index = args.firstIndex(of: "--session-file"), index + 1 < args.count,
              args[index + 1].hasPrefix("/tmp/") else {
            fatalError("Session tests require --session-file /tmp/<test directory>/current.json")
        }
        return URL(fileURLWithPath: args[index + 1])
    }()

    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { failures += 1; print("FAIL: \(message)") }
    }
    static func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.60)) }
    static func position(_ codes: [UInt8]) -> BoardPosition {
        BoardPosition(report: stride(from: 0, to: 64, by: 2).map { codes[$0] | codes[$0 + 1] << 4 })!
    }
    static func resetFile() throws {
        if FileManager.default.fileExists(atPath: file.path) { try FileManager.default.removeItem(at: file) }
        try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
    }
    static func readSaved() throws -> SavedGame {
        try JSONDecoder().decode(SavedGame.self, from: Data(contentsOf: file))
    }
    static func main() throws {
        try resetFile()
        let initial = ChessState.initial
        let e4 = initial.applying(initial.move(uci: "e2e4")!)
        let nf6 = e4.applying(e4.move(uci: "g8f6")!)
        let session = GameSession()
        session.receive(position(initial.codes))
        check(!session.recorder.isArmed && !session.hasValidSnapshot, "Disconnected reports cannot arm or validate the board")
        session.setConnection(true)
        session.receive(position(initial.codes))
        check(session.recorder.isArmed, "Initial physical position arms immediately")
        check(try readSaved().isArmed, "Initial arming is autosaved")
        var lifted = initial.codes
        lifted[12] = 0
        session.receive(position(lifted))
        settle()
        check(session.recorder.history.isEmpty, "Settled lifted piece does not record")
        session.receive(position(e4.codes))
        check(session.settling, "Completed move waits for stabilization")
        session.receive(position(initial.codes))
        settle()
        check(session.recorder.history.isEmpty, "Returning to recorded position cancels queued move")
        session.receive(position(e4.codes))
        settle()
        check(session.recorder.history.map(\.uci) == ["e2e4"], "Stable legal move records")
        check(try readSaved().moves == ["e2e4"], "Stable legal move autosaves")
        session.receive(position(nf6.codes))
        session.setConnection(false)
        settle()
        check(session.recorder.history.count == 1 && session.physicalCodes == nil, "Disconnect cancels pending move and retains game")
        session.setConnection(true)
        session.receive(position(nf6.codes))
        settle()
        check(session.recorder.history.count == 2, "Reconnect recovers legal successor")
        session.undo()
        session.receive(position(nf6.codes))
        settle()
        check(session.recorder.history.count == 1 && session.recorder.observation == .mismatch, "Undo cannot immediately redo from unchanged physical board")
        session.receive(position(e4.codes))
        check(session.recorder.observation == .ready, "Restored physical position clears undo synchronization")
        session.receive(position(nf6.codes))
        settle()
        check(session.recorder.history.count == 2, "Recording continues after restoration")
        // A user may first undo on the board and then click Undo in the app.
        session.receive(position(e4.codes))
        settle()
        session.undo()
        check(session.matchesRecordedPosition, "Undo recognizes already-restored physical position")
        check(session.recorder.observation == .ready, "Already-restored Undo becomes ready without another sensor change")
        session.redo()
        check(session.recorder.history.count == 2, "Explicit redo restores move")
        check(try readSaved().moves == ["e2e4", "g8f6"], "Redo autosaves restored move")
        session.receive(position(nf6.codes))
        check(session.recorder.observation == .ready, "Redo synchronizes with restored physical board")
        session.undo()
        session.receive(position(e4.codes))
        session.cancelPending()

        let restored = GameSession()
        restored.setConnection(true)
        restored.receive(position(e4.codes))
        check(restored.matchesRecordedPosition && restored.recorder.observation == .ready, "Saved game synchronizes on matching first report")
        restored.updatePlayer("Player \"One\"", white: true)
        check(try readSaved().metadata.white == "Player \"One\"", "Player metadata autosaves")
        restored.newGame()
        check(restored.recorder.history.isEmpty && !restored.recorder.isArmed, "New game waits for initial setup")
        let archive = file.deletingLastPathComponent().appendingPathComponent("Games")
        let archives = try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
        check(try archives.contains { try String(contentsOf: $0, encoding: .utf8).contains("1. e4 *") }, "New game archives the prior PGN")
        restored.receive(position(initial.codes))
        check(restored.recorder.isArmed, "New game arms when start position arrives")
        restored.finish(.blackWins)
        restored.newGame()
        let resignArchives = try FileManager.default.contentsOfDirectory(at: archive, includingPropertiesForKeys: nil)
        check(try resignArchives.contains { try String(contentsOf: $0, encoding: .utf8).hasSuffix("\n\n0-1\n") }, "Result entered before any move is archived")
        restored.receive(position(initial.codes))
        restored.cancelPending()

        try resetFile()
        try Data("not a valid saved game".utf8).write(to: file)
        let recovered = GameSession()
        check(recovered.storageError != nil, "Unreadable save produces visible warning")
        let backups = try FileManager.default.contentsOfDirectory(at: file.deletingLastPathComponent(), includingPropertiesForKeys: nil)
        check(backups.contains { $0.lastPathComponent.hasPrefix("unreadable-") }, "Unreadable save is preserved")
        recovered.setConnection(true)
        recovered.receive(position(initial.codes))
        check(FileManager.default.fileExists(atPath: file.path), "Autosave continues after successfully preserving unreadable file")
        recovered.cancelPending()

        try resetFile()
        let retry = GameSession()
        try FileManager.default.createDirectory(at: file, withIntermediateDirectories: false)
        retry.setConnection(true)
        retry.receive(position(initial.codes))
        check(retry.storageError != nil, "Write failure is reported")
        try FileManager.default.removeItem(at: file)
        retry.receive(position(initial.codes))
        check(FileManager.default.fileExists(atPath: file.path), "Autosave retries after transient write error")
        check(retry.storageError == nil, "Successful retry clears autosave failure")
        retry.cancelPending()

        try resetFile()
        let reviewing = GameSession()
        reviewing.setConnection(true)
        reviewing.receive(position(initial.codes))
        reviewing.receive(position(e4.codes))
        settle()
        let recordedBeforeReview = reviewing.recorder.savedGame
        let autosaveBeforeReview = try Data(contentsOf: file)
        let modifiedBeforeReview = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        reviewing.receive(position(nf6.codes))
        check(reviewing.settling, "Live move is queued before switching to review")
        reviewing.setRecordingEnabled(false)
        check(!reviewing.settling && !reviewing.recordingEnabled, "Review cancels pending stabilization immediately")
        settle()
        check(reviewing.recorder.savedGame == recordedBeforeReview, "Queued live move cannot record after switching modes")
        reviewing.receive(position(initial.codes))
        reviewing.receive(position(nf6.codes))
        settle()
        check(reviewing.hasValidSnapshot && reviewing.physicalCodes == nf6.codes,
              "Review still tracks the latest physical position")
        check(!reviewing.settling && reviewing.recorder.history.map(\.uci) == ["e2e4"],
              "Physical playback positions cannot add moves while recording is suspended")
        check(reviewing.recorder.savedGame == recordedBeforeReview && reviewing.recorder.state.codes == e4.codes,
              "Review leaves the recorded position and durable game state unchanged")
        check(try Data(contentsOf: file) == autosaveBeforeReview, "Review leaves saved game contents unchanged")
        let modifiedDuringReview = try file.resourceValues(forKeys: [.contentModificationDateKey]).contentModificationDate
        check(modifiedBeforeReview != nil && modifiedDuringReview == modifiedBeforeReview,
              "Suspended sensor activity does not rewrite the autosave")

        reviewing.setRecordingEnabled(true)
        check(reviewing.needsResumeSynchronization && !reviewing.settling,
              "Resuming from a legal successor requires the recorded position first")
        reviewing.setRecordingEnabled(true)
        reviewing.receive(position(nf6.codes))
        settle()
        check(reviewing.needsResumeSynchronization && reviewing.recorder.savedGame == recordedBeforeReview,
              "Repeated enabling and a successor report cannot bypass resume synchronization")
        check(try Data(contentsOf: file) == autosaveBeforeReview,
              "Rejected playback successor cannot change the saved game")
        reviewing.receive(position(e4.codes))
        check(!reviewing.needsResumeSynchronization && reviewing.recorder.observation == .ready,
              "Restoring the exact recorded position resumes recording immediately")
        reviewing.receive(position(nf6.codes))
        settle()
        check(reviewing.recorder.history.map(\.uci) == ["e2e4", "g8f6"],
              "A fresh legal move records after the recorded position was restored")
        check(try readSaved().moves == ["e2e4", "g8f6"], "Resumed live moves are autosaved")
        reviewing.setRecordingEnabled(false)
        reviewing.setRecordingEnabled(true)
        check(!reviewing.needsResumeSynchronization && reviewing.recorder.observation == .ready,
              "Resuming with an already-matching valid physical snapshot needs no extra sensor event")
        reviewing.cancelPending()

        try resetFile()
        let castleState = ChessState(fen: "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")!
        var castleRecord = GameRecorder(initialState: castleState)
        castleRecord.observe(codes: castleState.codes)
        try JSONEncoder().encode(castleRecord.savedGame).write(to: file)
        let castle = GameSession()
        castle.setConnection(true)
        castle.receive(position(castleState.codes))
        let rookPosition = castleState.applying(castleState.move(uci: "h1f1")!).codes
        castle.receive(position(rookPosition))
        settle()
        check(castle.canConfirm, "Settled ambiguous rook move offers confirmation")
        let savedBeforeSuspendingConfirmation = try Data(contentsOf: file)
        castle.setRecordingEnabled(false)
        check(!castle.canConfirm, "Review disables an existing ambiguous-move confirmation")
        castle.confirmMove()
        check(castle.recorder.history.isEmpty, "Suspended recording cannot commit a stale rook confirmation")
        castle.setRecordingEnabled(true)
        check(castle.needsResumeSynchronization && !castle.canConfirm,
              "Resuming on the ambiguous successor keeps stale confirmation disabled")
        castle.confirmMove()
        castle.receive(position(rookPosition))
        settle()
        check(!castle.canConfirm && castle.recorder.history.isEmpty,
              "Repeated ambiguous successor cannot restore confirmation before synchronization")
        check(try Data(contentsOf: file) == savedBeforeSuspendingConfirmation,
              "Stale confirmation attempts leave the autosave unchanged")
        castle.receive(position(castleState.codes))
        check(!castle.needsResumeSynchronization && castle.recorder.pendingConfirmationSAN == nil,
              "Restoring the recorded position discards stale ambiguous confirmation")
        castle.receive(position(rookPosition))
        settle()
        check(castle.canConfirm, "A fresh ambiguous move can be confirmed after synchronization")
        castle.invalidateSnapshot()
        check(!castle.canConfirm && !castle.hasValidSnapshot, "Invalid sensor frame disables stale rook confirmation")
        castle.confirmMove()
        check(castle.recorder.history.isEmpty, "Invalid sensor frame cannot commit stale rook move")
        castle.receive(position(rookPosition))
        settle()
        check(castle.canConfirm, "Next valid snapshot restores confirmation")
        var kingLifted = rookPosition
        kingLifted[4] = 0
        castle.receive(position(kingLifted))
        check(!castle.canConfirm, "New piece activity disables confirmation immediately")
        castle.invalidateSnapshot()
        let castlePosition = castleState.applying(castleState.move(uci: "e1g1")!).codes
        castle.receive(position(castlePosition))
        castle.invalidateSnapshot()
        settle()
        check(castle.recorder.history.isEmpty, "Invalid report cancels pending legal move")
        castle.receive(position(castlePosition))
        settle()
        check(castle.recorder.history.last?.san == "O-O", "Next identical valid snapshot can record canceled castle")
        castle.cancelPending()

        try resetFile()
        let offline = GameSession()
        check(offline.playOffline(initial.move(uci: "e2e4")!), "Offline move arms and records without a USB snapshot")
        check(try readSaved().moves == ["e2e4"], "Offline move autosaves PGN history")
        check(!offline.playOffline(ChessMove(from: 52, to: 28)), "Illegal offline move rejected")
        offline.undo()
        check(offline.recorder.state == initial, "Offline undo restores position")
        offline.redo()
        check(offline.recorder.state == e4, "Offline redo restores position")
        offline.setConnection(true)
        check(!offline.playOffline(e4.move(uci: "g8f6")!), "Connected board disables screen moves")
        offline.receive(position(nf6.codes))
        settle()
        check(offline.recorder.history.count == 1, "Reconnect cannot silently add a successor before synchronization")
        offline.receive(position(e4.codes))
        offline.receive(position(nf6.codes))
        settle()
        check(offline.recorder.history.count == 2, "Physical play resumes after matching offline position")
        offline.setConnection(false)
        offline.setRecordingEnabled(false)
        check(!offline.playOffline(offline.recorder.state.legalMoves[0]), "Review cannot edit the live recording")
        offline.cancelPending()

        try resetFile()
        let resolved = GameSession()
        resolved.receive(position(initial.codes), settled: true)
        check(!resolved.recorder.isArmed && !resolved.hasValidSnapshot,
              "Completed snapshots cannot arm a disconnected recording")
        resolved.setConnection(true)
        resolved.receive(position(initial.codes), settled: true)
        let e5 = e4.applying(e4.move(uci: "e7e5")!)
        resolved.receive(position(e4.codes), settled: true)
        resolved.receive(position(e5.codes), settled: true)
        check(!resolved.settling && resolved.recorder.history.map(\.uci) == ["e2e4", "e7e5"],
              "Two rapid completed snapshots both record without waiting for sensor debounce")
        check(try readSaved().moves == ["e2e4", "e7e5"],
              "Rapid completed moves are durably saved in order")
        resolved.invalidateSnapshot()
        check(resolved.recorder.history.count == 2 && !resolved.hasValidSnapshot,
              "A later invalid reading cannot erase an already completed move")
        resolved.receive(position(e5.codes), settled: true)
        check(resolved.recorder.history.count == 2,
              "Repeated completed snapshots do not duplicate moves")
        let nf3 = e5.applying(e5.move(uci: "g1f3")!)
        resolved.setRecordingEnabled(false)
        resolved.receive(position(nf3.codes), settled: true)
        check(resolved.recorder.history.count == 2 && resolved.physicalCodes == nf3.codes,
              "Completed snapshots update the board without recording during review")
        resolved.setRecordingEnabled(true)
        resolved.receive(position(nf3.codes), settled: true)
        check(resolved.needsResumeSynchronization && resolved.recorder.history.count == 2,
              "Completed snapshots cannot bypass review resume synchronization")
        resolved.receive(position(e5.codes), settled: true)
        resolved.receive(position(nf3.codes), settled: true)
        check(!resolved.needsResumeSynchronization && resolved.recorder.history.last?.uci == "g1f3",
              "Completed live moves resume after matching the recorded position")
        var illegalResolved = nf3.codes
        illegalResolved[52] = illegalResolved[36]
        illegalResolved[36] = 0
        resolved.receive(position(illegalResolved), settled: true)
        check(resolved.recorder.history.count == 3 && resolved.recorder.observation == .mismatch,
              "Completed snapshots still reject illegal moves")
        let resolvedRestore = GameSession()
        resolvedRestore.setConnection(true)
        let nc6 = nf3.applying(nf3.move(uci: "b8c6")!)
        resolvedRestore.receive(position(nc6.codes), settled: true)
        check(resolvedRestore.recorder.history.count == 3,
              "Completed snapshots cannot bypass saved-game synchronization")
        resolvedRestore.receive(position(nf3.codes), settled: true)
        resolvedRestore.receive(position(nc6.codes), settled: true)
        check(resolvedRestore.recorder.history.last?.uci == "b8c6" && !resolvedRestore.settling,
              "A synchronized restored game records completed snapshots immediately")

        try resetFile()
        let gap = GameSession()
        gap.setConnection(true)
        gap.receive(position(initial.codes), settled: true)
        gap.receive(position(e5.codes), settled: true)
        check(gap.recorder.history.map(\.uci) == ["e2e4", "e7e5"] && gap.matchesRecordedPosition,
              "A completed snapshot recovers a uniquely determined missing pair of legal moves")
        check(try readSaved().moves == ["e2e4", "e7e5"],
              "Automatically recovered moves are saved together")
        gap.receive(position(e5.codes), settled: true)
        check(gap.recorder.history.count == 2,
              "Repeating a recovered completed position cannot duplicate its moves")
        gap.receive(position(illegalResolved), settled: true)
        let gapBeforeFailure = gap.recorder.savedGame
        check(!gap.recoverMissedMoves() && gap.recorder.savedGame == gapBeforeFailure &&
              gap.exportMessage?.contains("Could not identify") == true,
              "Failed explicit recovery preserves the game and explains the failure")
        gap.invalidateSnapshot()
        check(!gap.canRecoverMissedMoves && !gap.recoverMissedMoves(),
              "Explicit recovery requires a valid current snapshot")

        try resetFile()
        let rawGap = GameSession()
        rawGap.setConnection(true)
        rawGap.receive(position(initial.codes))
        rawGap.receive(position(e5.codes))
        settle()
        check(rawGap.recorder.history.isEmpty && rawGap.recorder.observation == .mismatch,
              "Raw sensor reports never automatically infer two missing moves")
        rawGap.cancelPending()

        let captureStart = ChessState(fen: "7k/8/8/8/8/1q6/2q5/N6K w - - 0 1")!
        let firstCapture = captureStart.applying(captureStart.move(uci: "a1b3")!)
        let secondCapture = firstCapture.applying(firstCapture.move(uci: "c2b3")!)
        for isSettled in [false, true] {
            try resetFile()
            var captureSeed = GameRecorder(initialState: captureStart)
            captureSeed.observe(codes: captureStart.codes)
            try JSONEncoder().encode(captureSeed.savedGame).write(to: file)
            let captureGap = GameSession()
            captureGap.setConnection(true)
            captureGap.receive(position(captureStart.codes), settled: isSettled)
            captureGap.receive(position(secondCapture.codes), settled: isSettled)
            if isSettled {
                check(captureGap.recorder.history.map(\.uci) == ["a1b3", "c2b3"] &&
                      captureGap.matchesRecordedPosition && !captureGap.settling,
                      "Completed captures recover a unique two-ply gap that resembles an incomplete capture")
                check(try readSaved().moves == ["a1b3", "c2b3"],
                      "Recovered captures are saved in order")
            } else {
                settle()
                check(captureGap.recorder.history.isEmpty && captureGap.recorder.observation == .incomplete,
                      "Raw incomplete capture reports do not infer missing moves")
            }
            captureGap.cancelPending()
        }

        try resetFile()
        let incompleteResolved = GameSession()
        incompleteResolved.setConnection(true)
        incompleteResolved.receive(position(initial.codes), settled: true)
        var incompleteCodes = initial.codes
        incompleteCodes[12] = 0
        incompleteResolved.receive(position(incompleteCodes), settled: true)
        check(incompleteResolved.recorder.history.isEmpty &&
              incompleteResolved.recorder.state == initial &&
              incompleteResolved.recorder.observation == .incomplete,
              "An incomplete snapshot without a matching legal sequence leaves the recording unchanged")
        check(try readSaved().moves.isEmpty,
              "Unrecoverable incomplete snapshots cannot save invented moves")

        try resetFile()
        let recoverySeed = GameSession()
        recoverySeed.setConnection(true)
        recoverySeed.receive(position(initial.codes), settled: true)
        let recoverRestored = GameSession()
        recoverRestored.setConnection(true)
        recoverRestored.receive(position(e5.codes), settled: true)
        check(recoverRestored.recorder.history.isEmpty && recoverRestored.canRecoverMissedMoves,
              "A restored game still requires synchronization before automatic gap recovery")
        check(recoverRestored.recoverMissedMoves() &&
              recoverRestored.recorder.history.map(\.uci) == ["e2e4", "e7e5"] &&
              recoverRestored.matchesRecordedPosition,
              "Explicit recovery can reconcile a unique pair of moves after restoring a game")
        check(try readSaved().moves == ["e2e4", "e7e5"] &&
              recoverRestored.exportMessage == "Recovered 2 missed moves.",
              "Explicit recovery saves both moves and reports what was recovered")
        recoverRestored.receive(position(nf3.codes), settled: true)
        check(recoverRestored.recorder.history.last?.uci == "g1f3",
              "Normal recording continues immediately after explicit recovery")
        recoverRestored.setRecordingEnabled(false)
        recoverRestored.receive(position(nc6.codes), settled: true)
        check(!recoverRestored.canRecoverMissedMoves && !recoverRestored.recoverMissedMoves(),
              "Explicit recovery cannot alter a paused recording")
        recoverRestored.setRecordingEnabled(true)
        check(recoverRestored.needsResumeSynchronization &&
              !recoverRestored.canRecoverMissedMoves && !recoverRestored.recoverMissedMoves(),
              "Explicit recovery cannot bypass review resume synchronization")
        recoverRestored.receive(position(nf3.codes), settled: true)
        recoverRestored.setObservationOnly(true)
        recoverRestored.receive(position(nc6.codes), settled: true)
        check(!recoverRestored.canRecoverMissedMoves && !recoverRestored.recoverMissedMoves(),
              "Display recording cannot invoke legal move recovery")

        try resetFile()
        let suppliedSeed = GameSession()
        suppliedSeed.setConnection(true)
        suppliedSeed.receive(position(initial.codes), settled: true)
        let fourMovePosition = nf3.applying(nf3.move(uci: "b8c6")!)
        let suppliedSession = GameSession()
        suppliedSession.setConnection(true)
        suppliedSession.receive(position(fourMovePosition.codes), settled: true)
        let beforeSuppliedFailure = suppliedSession.recorder.savedGame
        let beforeSuppliedFile = try Data(contentsOf: file)
        check(!suppliedSession.recoverMissingMoves("e4 e5 Nf3 bad") &&
              suppliedSession.recorder.savedGame == beforeSuppliedFailure &&
              suppliedSession.exportMessage?.contains("must match the connected board") == true,
              "Invalid supplied moves preserve the session and explain the required input")
        check(try Data(contentsOf: file) == beforeSuppliedFile,
              "Rejected supplied moves leave the saved recording untouched")
        check(suppliedSession.recoverMissingMoves("1.e4 e5 2.Nf3 Nc6") &&
              suppliedSession.recorder.history.map(\.uci) == ["e2e4", "e7e5", "g1f3", "b8c6"] &&
              suppliedSession.matchesRecordedPosition,
              "Explicit supplied moves reconcile a four-ply gap after restoring the session")
        check(try readSaved().moves == ["e2e4", "e7e5", "g1f3", "b8c6"] &&
              suppliedSession.exportMessage == "Recovered 4 missed moves.",
              "Supplied recovery durably saves all moves and reports the recovered count")
        let bb5 = fourMovePosition.applying(fourMovePosition.move(uci: "f1b5")!)
        suppliedSession.receive(position(bb5.codes), settled: true)
        check(suppliedSession.recorder.history.last?.uci == "f1b5",
              "Completed live moves continue normally after supplied recovery")
        let a6 = bb5.applying(bb5.move(uci: "a7a6")!)
        suppliedSession.setRecordingEnabled(false)
        suppliedSession.receive(position(a6.codes), settled: true)
        check(!suppliedSession.recoverMissingMoves("a6") && suppliedSession.recorder.history.count == 5,
              "Supplied recovery cannot alter a paused recording")
        suppliedSession.setRecordingEnabled(true)
        check(!suppliedSession.recoverMissingMoves("a6") && suppliedSession.needsResumeSynchronization,
              "Supplied recovery cannot bypass review resume synchronization")
        suppliedSession.invalidateSnapshot()
        check(!suppliedSession.recoverMissingMoves("a6"),
              "Supplied recovery requires a current valid board snapshot")

        try resetFile()
        let fresh = GameSession()
        fresh.setObservationOnly(true)
        check(fresh.newGame(), "New offline game starts successfully")
        check(fresh.recorder.state == .initial && fresh.recorder.isArmed && fresh.recorder.history.isEmpty,
              "Offline new game presents armed standard starting position")
        check(fresh.playOffline(ChessMove(from: 12, to: 28)), "New offline game accepts first move immediately")
        let prior = fresh.recorder.pgn
        var archivedPGN: String?
        fresh.onSaveToLibrary = { pgn, _ in archivedPGN = pgn }
        check(fresh.newGame() && archivedPGN == prior, "New game archives current recording to library")
        check(fresh.recorder.observationOnly && !fresh.recorder.canUndo && !fresh.recorder.canRedo,
              "New game clears history and preserves Display policy")
        check(try readSaved().moves.isEmpty && readSaved().initialFEN == ChessState.initial.fen,
              "New starting position persists")
        check(fresh.playOffline(ChessMove(from: 11, to: 27)), "Second game accepts first move")
        let retained = fresh.recorder.savedGame
        fresh.onSaveToLibrary = { _, _ in throw NSError(domain: "test.archive", code: 1) }
        check(!fresh.newGame() && fresh.recorder.savedGame == retained, "Archive failure leaves game intact")
        fresh.onSaveToLibrary = nil
        fresh.setConnection(true)
        fresh.receive(position(initial.codes))
        fresh.cancelPending()
        check(fresh.newGame() && fresh.recorder.isArmed, "Connected board already at start is ready immediately")

        print("Session tests: \(checks - failures)/\(checks) passed.")
        if failures != 0 { exit(1) }
    }
}
