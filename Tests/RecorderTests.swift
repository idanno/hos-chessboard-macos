import Foundation

@main
struct RecorderTests {
    static var checks = 0

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func game(_ fen: String? = nil) -> GameRecorder {
        let initial = fen.flatMap(ChessState.init(fen:)) ?? .initial
        var recorder = GameRecorder(initialState: initial)
        recorder.observe(codes: initial.codes)
        return recorder
    }

    @discardableResult
    static func play(_ uci: String, in recorder: inout GameRecorder) -> RecordedMove {
        guard let move = recorder.state.move(uci: uci) else {
            fatalError("Illegal test fixture move \(uci) in \(recorder.state.fen)")
        }
        let next = recorder.state.applying(move)
        let oldCount = recorder.history.count
        recorder.observe(codes: next.codes)
        require(recorder.history.count == oldCount + 1, "Recorded legal move \(uci)")
        return recorder.history.last!
    }

    static func testMissedMoves() throws {
        func position(after moves: [String], from start: ChessState = .initial) -> ChessState {
            moves.reduce(start) { state, uci in
                guard let move = state.move(uci: uci) else {
                    fatalError("Illegal recovery fixture move \(uci) in \(state.fen)")
                }
                return state.applying(move)
            }
        }
        let e4 = position(after: ["e2e4"])
        let e4e5 = position(after: ["e2e4", "e7e5"])
        var missed = game()
        require(missed.observe(codes: e4e5.codes) == .mismatch, "Two missing plies cannot be recorded as one move")
        require(missed.recoverMissedMoves(codes: e4e5.codes), "Unique two-ply gap is recovered")
        require(missed.history.map(\.uci) == ["e2e4", "e7e5"] && missed.movetext == "1. e4 e5 *",
                "Recovery records both moves with normal SAN and numbering")
        require(missed.state == e4e5 && missed.result == .ongoing, "Recovery preserves FEN counters and result")
        require(missed.observe(codes: e4e5.codes) == .ready && missed.history.count == 2,
                "Repeated recovered snapshot does not duplicate moves")
        let restoredRecovery = try GameRecorder.restore(missed.savedGame)
        require(restoredRecovery.history == missed.history && restoredRecovery.pgn == missed.pgn,
                "Recovered history survives save and restore")
        require(missed.undo() && missed.history.count == 1 && missed.redo() && missed.history.count == 2,
                "Each recovered move participates in normal Undo and Redo")

        var captures = game("7k/8/8/8/8/1q6/2q5/N6K w - - 0 1")
        let capturedTwice = position(after: ["a1b3", "c2b3"], from: captures.state)
        require(captures.observe(codes: capturedTwice.codes) == .incomplete,
                "Two captures can resemble an unfinished single capture")
        require(captures.recoverMissedMoves(codes: capturedTwice.codes) &&
                captures.history.map(\.uci) == ["a1b3", "c2b3"] && captures.state == capturedTwice,
                "A unique pair of completed captures can recover an incomplete observation")

        var lifted = game()
        var liftedCodes = lifted.state.codes
        liftedCodes[12] = 0
        require(lifted.observe(codes: liftedCodes) == .incomplete, "A lifted pawn is an incomplete move")
        let beforeLiftRepair = lifted.savedGame
        require(!lifted.recoverMissedMoves(codes: liftedCodes) &&
                lifted.savedGame == beforeLiftRepair && lifted.observation == .incomplete,
                "An ordinary incomplete move is unchanged when no complete two-ply sequence matches")

        var invalid = game()
        var invalidCodes = invalid.state.codes
        invalidCodes[4] = 0
        invalid.observe(codes: invalidCodes)
        let invalidSaved = invalid.savedGame
        let invalidObservation = invalid.observation
        require(!invalid.recoverMissedMoves(codes: invalidCodes), "Impossible gap is rejected")
        require(!invalid.recoverMissedMoves(codes: [0], explicitlyRequested: true), "Malformed repair snapshot is rejected")
        require(invalid.savedGame == invalidSaved && invalid.observation == invalidObservation,
                "Failed recovery preserves recording and observation")
        require(!invalid.recoverMissedMoves(codes: e4.codes), "Automatic repair does not replace ordinary one-ply recording")

        var unsynchronized = try GameRecorder.restore(game().savedGame)
        unsynchronized.observe(codes: e4e5.codes)
        let beforeRestoreRepair = unsynchronized.savedGame
        require(!unsynchronized.recoverMissedMoves(codes: e4e5.codes),
                "Restored recording cannot automatically bypass synchronization")
        require(unsynchronized.savedGame == beforeRestoreRepair, "Blocked restored recovery changes no moves")
        require(unsynchronized.recoverMissedMoves(codes: e4e5.codes, explicitlyRequested: true),
                "Explicit unique repair can resume a restored recording")
        require(unsynchronized.state == e4e5 && unsynchronized.statusText == "White to move.",
                "Successful explicit repair releases the synchronization barrier")
        var restoredOnePly = try GameRecorder.restore(game().savedGame)
        require(restoredOnePly.recoverMissedMoves(codes: e4.codes, explicitlyRequested: true),
                "Explicit repair accepts one unique missing move after restoration")
        require(restoredOnePly.history.map(\.uci) == ["e2e4"], "One-ply repair preserves its exact move")

        var undone = game()
        play("e2e4", in: &undone)
        play("e7e5", in: &undone)
        require(undone.undo() && undone.undo(), "Undo recovery fixture returns to initial position")
        undone.observe(codes: e4e5.codes)
        let beforeUndoRepair = undone.savedGame
        require(!undone.recoverMissedMoves(codes: e4e5.codes), "Automatic recovery cannot redo undone moves")
        require(undone.savedGame == beforeUndoRepair && undone.canRedo,
                "Blocked undo recovery preserves recording and redo history")
        require(undone.recoverMissedMoves(codes: e4e5.codes, explicitlyRequested: true),
                "Explicit repair can accept a unique position after Undo")
        require(!undone.canRedo && undone.state == e4e5, "Explicit repaired branch clears obsolete redo history")

        var ambiguous = game("1r6/P6k/8/8/8/8/8/7K w - - 0 1")
        let hiddenPromotion = position(after: ["a7a8q", "b8a8"], from: ambiguous.state)
        ambiguous.observe(codes: hiddenPromotion.codes)
        let beforeAmbiguous = ambiguous.savedGame
        let ambiguousObservation = ambiguous.observation
        require(!ambiguous.recoverMissedMoves(codes: hiddenPromotion.codes),
                "Promotion immediately captured is not guessed from its final placement")
        require(!ambiguous.recoverMissedMoves(codes: hiddenPromotion.codes, explicitlyRequested: true),
                "Explicit repair still rejects multiple possible move sequences")
        require(ambiguous.savedGame == beforeAmbiguous && ambiguous.observation == ambiguousObservation,
                "Ambiguous recovery is transactional")

        var automaticEnd = game("7k/8/8/8/8/8/8/KR6 w - - 149 76")
        let ended = position(after: ["b1b2"], from: automaticEnd.state)
        let pastEnd = position(after: ["h8g8"], from: ended)
        automaticEnd.observe(codes: pastEnd.codes)
        let beforeEnd = automaticEnd.savedGame
        require(!automaticEnd.recoverMissedMoves(codes: pastEnd.codes),
                "Recovery cannot continue after its first move reaches an automatic draw")
        require(!automaticEnd.recoverMissedMoves(codes: pastEnd.codes, explicitlyRequested: true),
                "Explicit repair respects an intermediate automatic game end")
        require(automaticEnd.savedGame == beforeEnd, "Rejected move after game end does not partially commit")
        require(automaticEnd.recoverMissedMoves(codes: ended.codes, explicitlyRequested: true) &&
                automaticEnd.result == .draw && automaticEnd.history.count == 1,
                "Explicit one-ply recovery applies normal automatic-result rules")

        var passive = game()
        passive.setObservationOnly(true)
        passive.observe(codes: e4e5.codes)
        require(!passive.recoverMissedMoves(codes: e4e5.codes, explicitlyRequested: true),
                "Legal-move recovery does not change passive Display recording rules")
        var unarmed = GameRecorder()
        require(!unarmed.recoverMissedMoves(codes: e4e5.codes, explicitlyRequested: true),
                "Repair cannot infer a new game's starting synchronization")
        var finished = game()
        require(finished.finish(result: .draw, reason: "Agreed"), "Manual-result recovery fixture ends")
        let beforeFinished = finished.savedGame
        require(!finished.recoverMissedMoves(codes: e4e5.codes, explicitlyRequested: true) &&
                finished.savedGame == beforeFinished,
                "Repair preserves a manually entered result")

        var inconsistent = game("kr6/8/8/8/8/8/8/R6K w - - 0 1")
        let inconsistentNext = position(after: ["h1g1"], from: inconsistent.state)
        let beforeInconsistent = inconsistent.savedGame
        require(!inconsistent.recoverMissedMoves(codes: inconsistentNext.codes, explicitlyRequested: true) &&
                inconsistent.savedGame == beforeInconsistent,
                "Repair rejects a starting position that already checks the side that just moved")
        let observedStart = ChessState(fen: "P6k/8/8/8/8/8/8/KR6 w - - 0 1", observed: true)!
        var invalidStart = GameRecorder(initialState: observedStart)
        invalidStart.setObservationOnly(true)
        invalidStart.observe(codes: observedStart.codes)
        invalidStart.setObservationOnly(false)
        let observedNext = position(after: ["b1b2"], from: observedStart)
        let beforeInvalidStart = invalidStart.savedGame
        require(!invalidStart.recoverMissedMoves(codes: observedNext.codes, explicitlyRequested: true) &&
                invalidStart.savedGame == beforeInvalidStart,
                "Repair rejects an observed back-rank pawn instead of inventing legal history")
    }

    static func testSuppliedRecovery() throws {
        func position(after moves: [String], from start: ChessState = .initial) -> ChessState {
            moves.reduce(start) { state, uci in state.applying(state.move(uci: uci)!) }
        }
        let prefix = ["d2d4", "c7c6", "c1f4", "d7d5", "e2e3", "c8f5"]
        var seed = game()
        for uci in prefix { play(uci, in: &seed) }
        let missing = ["c2c3", "e7e6", "g1f3", "g8f6"]
        let target = position(after: missing, from: seed.state)
        var supplied = try GameRecorder.restore(seed.savedGame)
        require(supplied.recoverMissingMoves("4.c3 e6 5. Nf3 Nf6", codes: target.codes),
                "Supplied SAN and move numbers recover four moves after restoration")
        require(supplied.history.map(\.uci) == prefix + missing && supplied.state == target,
                "Supplied recovery preserves the player's order and full chess state")
        require(supplied.statusText == "White to move." && supplied.pendingConfirmationSAN == nil,
                "Supplied recovery synchronizes the completed recording")
        let savedSupplied = try GameRecorder.restore(supplied.savedGame)
        require(savedSupplied.history == supplied.history && savedSupplied.pgn == supplied.pgn,
                "Supplied recovery survives save and restore")
        require(supplied.undo() && supplied.canRedo, "Supplied recovery supports ordinary Undo")
        let beforeBadUndoRepair = supplied.savedGame
        let beforeBadObservation = supplied.observation
        require(!supplied.recoverMissingMoves("bad", codes: target.codes) &&
                supplied.savedGame == beforeBadUndoRepair && supplied.canRedo &&
                supplied.observation == beforeBadObservation,
                "Rejected supplied moves preserve Undo state and the existing observation")
        require(supplied.recoverMissingMoves("5...g8f6", codes: target.codes) &&
                supplied.state == target && !supplied.canRedo,
                "Supplied UCI can explicitly reconcile an undone move and clear redo history")

        var coordinates = seed
        require(coordinates.recoverMissingMoves(missing.joined(separator: " "), codes: target.codes) &&
                coordinates.history.map(\.uci) == prefix + missing,
                "Space-separated UCI recovery records all supplied moves")
        var alternate = seed
        let alternateMoves = ["g1f3", "g8f6", "c2c3", "e7e6"]
        require(alternate.recoverMissingMoves("Nf3 Nf6 c3 e6", codes: target.codes) &&
                alternate.history.map(\.uci) == prefix + alternateMoves,
                "Explicit recovery retains a supplied order when several orders reach the same placement")

        for text in ["", "4. 5...", "c3 e6", "c3 bad Nf3 Nf6", "c4 e6 Nf3 Nf6",
                     "c3 e6 Nf3 Nf6 e4", Array(repeating: "c3", count: 17).joined(separator: " "),
                     String(repeating: " ", count: 4097) + "c3 e6 Nf3 Nf6"] {
            var rejected = seed
            let before = rejected.savedGame
            let beforeObservation = rejected.observation
            require(!rejected.recoverMissingMoves(text, codes: target.codes) &&
                    rejected.savedGame == before && rejected.observation == beforeObservation,
                    "Invalid, incomplete, excessive or nonmatching supplied moves are transactional: \(text.prefix(40))")
        }

        let opening = ["e2e4", "e7e5", "g1f3", "b8c6", "f1b5", "a7a6", "b5a4", "g8f6",
                       "e1g1", "f8e7", "f1e1", "b7b5", "a4b3", "d7d6", "c2c3", "e8g8"]
        var fullLimit = game()
        let openingEnd = position(after: opening)
        require(fullLimit.recoverMissingMoves("1.e4 e5 2.Nf3 Nc6 3.Bb5 a6 4.Ba4 Nf6 5.0-0 Be7 6.Re1 b5 7.Bb3 d6 8.c3 O-O",
                                             codes: openingEnd.codes) &&
                fullLimit.history.count == 16 && fullLimit.state == openingEnd,
                "The sixteen-ply limit accepts a complete legal sequence including castling")

        var promotion = game("1r6/P6k/8/8/8/8/8/7K w - - 0 1")
        let promotedCapture = position(after: ["a7a8n", "b8a8"], from: promotion.state)
        require(promotion.recoverMissingMoves("a8=N Rxa8", codes: promotedCapture.codes) &&
                promotion.history.first?.uci == "a7a8n",
                "Player-supplied promotion identifies information hidden by the next capture")

        var automaticEnd = game("7k/8/8/8/8/8/8/KR6 w - - 149 76")
        let ended = position(after: ["b1b2"], from: automaticEnd.state)
        let pastEnd = position(after: ["h8g8"], from: ended)
        let beforeEnd = automaticEnd.savedGame
        require(!automaticEnd.recoverMissingMoves("Rb2 Kg8", codes: pastEnd.codes) &&
                automaticEnd.savedGame == beforeEnd,
                "Supplied recovery cannot continue beyond an intermediate automatic game end")
        require(automaticEnd.recoverMissingMoves("Rb2", codes: ended.codes) && automaticEnd.result == .draw,
                "Supplied recovery applies normal result rules on its final move")
        var passive = seed
        passive.setObservationOnly(true)
        require(!passive.recoverMissingMoves("c3 e6 Nf3 Nf6", codes: target.codes),
                "Supplied legal recovery cannot change Display recording rules")
    }

    static func main() throws {
        try testMissedMoves()
        try testSuppliedRecovery()
        var recorder = GameRecorder()
        let initial = ChessState.initial.codes
        var partial = initial
        partial[12] = 0
        require(recorder.observe(codes: partial) == .waitingForStart, "Requires complete start position")
        require(!recorder.isArmed, "Partial setup not armed")
        require(recorder.observe(codes: initial) == .ready, "Arms from standard setup")
        require(recorder.observe(codes: partial) == .incomplete, "Pawn lift is incomplete")
        require(recorder.history.isEmpty, "Lifting never creates a move")
        var illegal = partial
        illegal[36] = 6
        require(recorder.observe(codes: illegal) == .mismatch, "Three-square pawn move rejected")
        require(recorder.history.isEmpty, "Illegal move not recorded")
        let e4 = play("e2e4", in: &recorder)
        require(e4.san == "e4" && e4.moveNumber == 1 && e4.isWhite, "SAN and White numbering")
        require(recorder.observe(codes: recorder.state.codes) == .ready, "Duplicate ignored")
        require(recorder.history.count == 1, "No duplicate move")
        let nf6 = play("g8f6", in: &recorder)
        require(nf6.san == "Nf6" && !nf6.isWhite, "Black SAN")
        require(recorder.movetext == "1. e4 Nf6 *", "PGN numbering")
        require(recorder.pgn.contains("[Result \"*\"]\n\n1. e4 Nf6 *\n"), "PGN tags and result")
        let beforeUndo = recorder.state.codes
        require(recorder.undo(), "Explicit Undo succeeds")
        require(recorder.history.count == 1, "Undo removes exactly one ply")
        recorder.observe(codes: beforeUndo)
        require(recorder.history.count == 1, "Undone physical position does not auto-redo")
        recorder.observe(codes: recorder.state.codes)
        _ = play("g8f6", in: &recorder)
        require(recorder.history.count == 2, "Continue after restoring physical position")

        // Capture removal and placement may occur in either order.
        var capture = game("7k/8/8/8/8/4p3/3P4/7K w - - 0 1")
        var capturePartial = capture.state.codes
        capturePartial[20] = 0
        require(capture.observe(codes: capturePartial) == .incomplete, "Victim removal waits for capture")
        require(play("d2e3", in: &capture).san == "dxe3", "Capture SAN")

        let castleFEN = "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"
        var castle = game(castleFEN)
        let rookMove = castle.state.move(uci: "h1f1")!
        let rookPosition = castle.state.applying(rookMove).codes
        require(castle.observe(codes: rookPosition) == .needsConfirmation("Rf1"), "Rook-first castle is ambiguous")
        require(castle.history.isEmpty && castle.pendingConfirmationSAN == "Rf1", "No premature rook record")
        require(play("e1g1", in: &castle).san == "O-O", "Completing castle records single O-O")
        require(castle.history.count == 1, "Castle recorded as one move")
        var onlyRook = game(castleFEN)
        onlyRook.observe(codes: rookPosition)
        require(onlyRook.confirmPendingMove(), "Explicit rook confirmation")
        require(onlyRook.history.last?.san == "Rf1", "Confirmed rook SAN")
        require(!onlyRook.confirmPendingMove(), "Cannot confirm twice")
        var kingFirst = game(castleFEN)
        var kingPartial = kingFirst.state.codes
        kingPartial[4] = 0
        kingPartial[6] = 1
        require(kingFirst.observe(codes: kingPartial) == .incomplete, "King-first castle waits for rook")
        require(play("e1g1", in: &kingFirst).san == "O-O", "King-first complete castle")
        // A king resting on its transit square looks exactly like Kf1/Kd1.
        for (step, castleMove, stepSAN, castleSAN, landing) in [("e1f1", "e1g1", "Kf1", "O-O", 6), ("e1d1", "e1c1", "Kd1", "O-O-O", 2)] {
            var paused = game(castleFEN)
            let transit = paused.state.applying(paused.state.move(uci: step)!).codes
            require(paused.observe(codes: transit) == .needsConfirmation(stepSAN), "King paused on transit square is ambiguous (\(stepSAN))")
            require(paused.history.isEmpty, "No premature \(stepSAN) record")
            var onLanding = paused.state.codes
            onLanding[4] = 0
            onLanding[landing] = 1
            require(paused.observe(codes: onLanding) == .incomplete, "King reaching castling square waits for rook (\(castleSAN))")
            require(play(castleMove, in: &paused).san == castleSAN, "Paused king completes \(castleSAN)")
            var onlyKing = game(castleFEN)
            onlyKing.observe(codes: transit)
            require(onlyKing.confirmPendingMove() && onlyKing.history.last?.san == stepSAN, "Explicit \(stepSAN) confirmation")
        }
        var noRights = game("r3k2r/8/8/8/8/8/8/R3K2R w - - 0 1")
        let plainKf1 = noRights.state.applying(noRights.state.move(uci: "e1f1")!).codes
        noRights.observe(codes: plainKf1)
        require(noRights.history.last?.san == "Kf1", "Kf1 without castling rights records at once")

        var ep = game("7k/8/8/3pP3/8/8/8/K7 w - d6 0 2")
        var epPartial = ep.state.codes
        epPartial[36] = 0
        epPartial[43] = 6
        require(ep.observe(codes: epPartial) == .incomplete, "En passant waits for captured pawn removal")
        require(play("e5d6", in: &ep).san == "exd6", "En passant SAN")

        var promotion = game("7k/P7/8/8/8/8/8/7K w - - 0 1")
        var promotionPartial = promotion.state.codes
        promotionPartial[48] = 0
        promotionPartial[56] = 6
        require(promotion.observe(codes: promotionPartial) == .incomplete, "Pawn on back rank waits for promotion piece")
        require(promotion.history.isEmpty, "Unfinished promotion not recorded")
        require(play("a7a8q", in: &promotion).san == "a8=Q+", "Promotion and check SAN")
        require(promotion.pgn.contains("[SetUp \"1\"]"), "Custom position exports setup tag")
        require(promotion.pgn.contains("[FEN \"7k/P7/8/8/8/8/8/7K w - - 0 1\"]"), "Custom position exports full FEN")

        var mate = game()
        for move in ["f2f3", "e7e5", "g2g4", "d8h4"] { play(move, in: &mate) }
        require(mate.history.last?.san == "Qh4#", "Checkmate SAN")
        require(mate.result == .blackWins, "Checkmate ends game")
        require(mate.movetext == "1. f3 e5 2. g4 Qh4# 0-1", "Checkmate PGN")
        require(!mate.finish(result: .whiteWins, reason: "Wrong"), "Cannot override finished result")
        var stale = game("7k/5K2/6Q1/8/8/8/8/8 b - - 0 1")
        require(stale.result == .draw, "Stalemate draw")
        require(stale.observe(codes: stale.state.codes) == .gameOver, "Finished position remains finished")
        require(game("7k/8/8/8/8/8/8/K7 w - - 0 1").result == .draw, "Bare kings draw")
        require(game("7k/8/8/8/8/8/8/KR6 w - - 150 76").result == .draw, "Seventy-five moves automatic draw")
        require(game("7k/6Q1/5K2/8/8/8/8/8 b - - 150 76").result == .whiteWins, "Checkmate takes precedence over seventy-five moves")
        var fifty = game("7k/8/8/8/8/8/8/KR6 w - - 100 51")
        require(fifty.result == .ongoing && fifty.canClaimDraw, "Fifty-move rule offers claim")
        require(fifty.claimDraw() && fifty.result == .draw, "Explicit fifty-move claim")

        var repetition = game()
        let cycle = ["g1f3", "g8f6", "f3g1", "f6g8"]
        for _ in 0..<2 { for move in cycle { play(move, in: &repetition) } }
        require(repetition.result == .ongoing && repetition.canClaimDraw, "Threefold requires claim")
        var claimed = repetition
        require(claimed.claimDraw() && claimed.result == .draw, "Threefold draw claim")
        for _ in 0..<2 { for move in cycle { play(move, in: &repetition) } }
        require(repetition.result == .draw && repetition.resultReason?.contains("fivefold") == true, "Fivefold ends game automatically")
        let exportedMoves = repetition.pgn.components(separatedBy: "\n\n").last!
        require(exportedMoves.split(separator: "\n").allSatisfy { $0.count <= 80 }, "Export wraps long movetext lines")
        require(exportedMoves.split(whereSeparator: { $0.isWhitespace }).joined(separator: " ") == repetition.movetext,
                "Export line wrapping preserves all move tokens")

        var blackStart = game("7k/8/8/8/8/8/8/KR6 b - - 0 23")
        play("h8g8", in: &blackStart)
        require(blackStart.movetext == "23... Kg8 *", "Black-start PGN numbering")
        blackStart.metadata.event = "An \"event\" \\ test\nwith newline"
        require(blackStart.pgn.contains("[Event \"An \\\"event\\\" \\\\ test with newline\"]"), "PGN tag escaping")
        require(blackStart.finish(result: .whiteWins, reason: "Black resigned."), "Manual resignation result")
        require(blackStart.movetext.hasSuffix("1-0"), "Manual result exported")
        var resigned = blackStart
        require(resigned.canUndo && resigned.resultIsManual, "Entered result can be undone")
        require(resigned.undo(), "Undo reverts entered result")
        require(resigned.result == .ongoing && resigned.history.count == 1, "Undoing a resignation keeps every move")
        require(resigned.observation == .ready, "Board still matching after result undo is ready")
        require(resigned.undo() && resigned.history.isEmpty, "Second Undo removes the move")
        var earlyResign = game()
        require(!earlyResign.canUndo, "Nothing to undo before play")
        require(earlyResign.finish(result: .blackWins, reason: "White resigned."), "Resign before any move")
        require(earlyResign.canUndo && earlyResign.undo() && earlyResign.result == .ongoing, "Resignation before any move can be undone")
        var claimUndo = fifty
        require(claimUndo.undo() && claimUndo.result == .ongoing && claimUndo.canClaimDraw, "Undo reverts a draw claim")
        require(!mate.resultIsManual, "Checkmate is not an entered result")
        var mateUndo = mate
        require(mateUndo.undo() && mateUndo.history.count == 3, "Undo after checkmate removes the mating move")

        let encoded = try JSONEncoder().encode(recorder.savedGame)
        let decoded = try JSONDecoder().decode(SavedGame.self, from: encoded)
        var restored = try GameRecorder.restore(decoded)
        require(restored.state == recorder.state && restored.history == recorder.history, "Saved moves replay exactly")
        require(restored.pgn == recorder.pgn, "Persistence preserves PGN")
        let e5 = restored.state.move(uci: "e4e5")!
        restored.observe(codes: restored.state.applying(e5).codes)
        require(restored.history.count == 2, "Restore requires current physical position before new moves")
        restored.observe(codes: restored.state.codes)
        play("e4e5", in: &restored)
        var corrupt = decoded
        corrupt.moves = ["e2e5"]
        do {
            _ = try GameRecorder.restore(corrupt)
            require(false, "Illegal saved move rejected")
        } catch { require(true, "Illegal saved move rejected") }
        corrupt = mate.savedGame
        corrupt.result = .ongoing
        do {
            _ = try GameRecorder.restore(corrupt)
            require(false, "Inconsistent saved terminal result rejected")
        } catch { require(true, "Inconsistent saved terminal result rejected") }
        let finishedRestore = try GameRecorder.restore(blackStart.savedGame)
        require(finishedRestore.result == .whiteWins && finishedRestore.pgn == blackStart.pgn, "Manual result survives restore")
        var restoredResign = finishedRestore
        require(restoredResign.resultIsManual && restoredResign.undo() && restoredResign.history.count == 1, "Restored entered result undoes without losing a move")
        let restoredMate = try GameRecorder.restore(mate.savedGame)
        require(!restoredMate.resultIsManual, "Restored checkmate is not an entered result")
        restored.metadata.date = "1990.01.01"
        restored.newGame()
        require(!restored.isArmed && restored.history.isEmpty && restored.result == .ongoing, "New game resets and waits for setup")
        require(restored.metadata.date == GameMetadata().date, "New game refreshes date")
        require(!restored.undo(), "Cannot undo empty game")
        var redoGame = game()
        play("e2e4", in: &redoGame)
        play("e7e5", in: &redoGame)
        let fullPGN = redoGame.pgn
        require(redoGame.undo() && redoGame.undo(), "Undo multiple moves")
        require(redoGame.redo() && redoGame.redo(), "Redo multiple moves in order")
        require(redoGame.pgn == fullPGN && !redoGame.canRedo, "Redo restores exact PGN and exhausts stack")
        require(redoGame.undo(), "Undo before branching")
        redoGame.observe(codes: redoGame.state.codes)
        play("c7c5", in: &redoGame)
        require(!redoGame.canRedo && !redoGame.redo(), "New move discards redo branch")
        require(redoGame.finish(result: .draw, reason: "Agreed"), "Enter result for redo")
        let finishedPGN = redoGame.pgn
        require(redoGame.undo() && redoGame.undo(), "Undo result then move")
        require(redoGame.redo() && redoGame.redo(), "Redo move then result")
        require(redoGame.pgn == finishedPGN && redoGame.resultIsManual, "Redo restores entered result")
        require(mateUndo.redo() && mateUndo.pgn == mate.pgn && !mateUndo.resultIsManual, "Redo restores checkmate")
        require(redoGame.undo(), "Undo before reset")
        redoGame.newGame()
        require(!redoGame.canRedo, "New game clears redo")
        var screenCastle = game("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
        require(screenCastle.play(screenCastle.state.move(uci: "h1f1")!), "Explicit screen rook move needs no sensor confirmation")
        require(screenCastle.history.last?.san == "Rf1", "Screen move records notation")
        var screenPromotion = game("7k/P7/8/8/8/8/8/7K w - - 0 1")
        require(screenPromotion.play(screenPromotion.state.move(uci: "a7a8r")!), "Screen underpromotion is accepted")
        require(screenPromotion.history.last?.san.contains("=R") == true, "Underpromotion is saved in SAN")

        var mixed = game()
        require(mixed.play(mixed.state.move(uci: "g1f3")!), "Strict move starts mixed recording")
        mixed.setObservationOnly(true)
        require(mixed.play(mixed.state.move(uci: "g8f6")!), "Display move continues mixed recording")
        mixed.setObservationOnly(false)
        require(mixed.play(mixed.state.move(uci: "b1c3")!), "Analysis resumes mixed recording")
        let mixedSaved = try JSONDecoder().decode(SavedGame.self, from: JSONEncoder().encode(mixed.savedGame))
        let mixedRestored = try GameRecorder.restore(mixedSaved)
        require(mixedRestored.history == mixed.history && mixedRestored.pgn == mixed.pgn,
                "Mixed-mode autosave preserves strict and observed notation exactly")
        require(!mixedRestored.observationOnly, "Mixed-mode autosave preserves Analysis policy")
        var invalidNotation = mixedSaved
        invalidNotation.notations?[0] = "Nf6"
        do {
            _ = try GameRecorder.restore(invalidNotation)
            require(false, "Saved notation inconsistent with its transfer is rejected")
        } catch { require(true, "Saved notation inconsistent with its transfer is rejected") }
        require(mixed.finish(result: .draw, reason: "Agreed"), "Mixed recording accepts entered result")
        var restoredAgreement = try GameRecorder.restore(mixed.savedGame)
        restoredAgreement.setObservationOnly(true)
        require(restoredAgreement.result == .draw && restoredAgreement.resultIsManual,
                "Restored entered result remains in Display")
        require(restoredAgreement.undo() && restoredAgreement.history.count == mixed.history.count,
                "Undoing a restored mixed-mode entered result preserves the moves")

        var mixedMate = game()
        mixedMate.setObservationOnly(true)
        require(mixedMate.play(mixedMate.state.move(uci: "f2f3")!), "Observed move starts mixed checkmate fixture")
        mixedMate.setObservationOnly(false)
        for uci in ["e7e5", "g2g4", "d8h4"] {
            require(mixedMate.play(mixedMate.state.move(uci: uci)!), "Mixed checkmate move \(uci)")
        }
        var mixedMateRestored = try GameRecorder.restore(mixedMate.savedGame)
        require(mixedMateRestored.result == .blackWins && !mixedMateRestored.resultIsManual,
                "Mixed-mode automatic checkmate restores as automatic")
        mixedMateRestored.setObservationOnly(true)
        require(mixedMateRestored.result == .ongoing, "Opening restored mixed checkmate in Display permits passive recording")

        var legacyJSON = try JSONSerialization.jsonObject(with: JSONEncoder().encode(mixed.savedGame)) as! [String: Any]
        for key in ["notations", "observationOnly", "resultIsManual"] { legacyJSON.removeValue(forKey: key) }
        let legacy = try JSONDecoder().decode(SavedGame.self, from: JSONSerialization.data(withJSONObject: legacyJSON))
        let legacyRestored = try GameRecorder.restore(legacy)
        require(legacyRestored.state == mixed.state && legacyRestored.observationOnly,
                "Legacy version-two autosaves still restore observed positions")

        var observedCapture = game("7k/8/8/8/8/8/8/R6K w - - 0 1")
        observedCapture.setObservationOnly(true)
        require(observedCapture.play(ChessMove(from: 0, to: 63)), "Display records a king capture")
        observedCapture.setObservationOnly(false)
        let captureRestored = try GameRecorder.restore(observedCapture.savedGame)
        require(captureRestored.state == observedCapture.state && captureRestored.result == .ongoing,
                "Restoring observed positions in Analysis does not invent a game result")
        var overflowingSaved = GameRecorder().savedGame
        overflowingSaved.initialFEN = "7k/8/8/8/8/8/8/KR6 b - - 0 \(Int.max)"
        overflowingSaved.isArmed = true
        do {
            _ = try GameRecorder.restore(overflowingSaved)
            require(false, "Overflowing saved counters are rejected without generating moves")
        } catch { require(true, "Overflowing saved counters are rejected without generating moves") }
        print("Recorder tests passed (\(checks) checks).")
    }
}
