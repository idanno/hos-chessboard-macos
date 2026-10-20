import Foundation

@main
struct StudyTests {
    static var checks = 0
    static var failures = 0

    static func check(_ condition: Bool, _ message: String) {
        checks += 1
        if !condition { failures += 1; print("FAIL: \(message)") }
    }
    static func settle() { RunLoop.current.run(until: Date().addingTimeInterval(0.55)) }
    static func position(_ codes: [UInt8]) -> BoardPosition {
        BoardPosition(report: stride(from: 0, to: 64, by: 2).map { codes[$0] | codes[$0 + 1] << 4 })!
    }
    static func study(_ pgn: String = "1. e4 e5 2. Nf3 Nc6 *") throws -> GameStudy {
        let model = GameStudy()
        try model.importPGN(pgn)
        return model
    }
    static func ready(_ model: GameStudy) {
        model.setMode(.performance)
        model.setConnection(true)
        model.observe(position(model.currentState!.codes))
        model.resume()
    }
    static func custom(_ fen: String, _ movetext: String) throws -> GameStudy {
        try study("[SetUp \"1\"]\n[FEN \"\(fen)\"]\n\n\(movetext)")
    }

    static func main() throws {
        let model = try study()
        let game = model.selectedGame!
        check(model.mode == .display && !model.isRunning, "Display is the default and performance starts paused")
        check(model.games.count == 1 && model.cursor == 0 && model.currentState == game.initialState, "Import selects the game's initial position")
        model.observe(position(game.states[0].codes))
        check(!model.hasValidSnapshot, "Disconnected snapshots are ignored")
        model.setConnection(true)
        model.observe(position(game.states[0].codes))
        model.resume()
        model.observe(position(game.states[1].codes))
        settle()
        check(model.cursor == 0 && !model.isRunning && model.guidanceSquares.isEmpty, "Display never guides or advances a memory game")
        model.setMode(.analysis)
        model.next()
        check(model.cursor == 1 && model.currentState == game.states[1], "Analysis next moves immediately")
        model.end()
        check(model.cursor == 4 && model.isAtEnd, "Analysis can jump to end")
        model.next()
        check(model.cursor == 4, "End navigation is clamped")
        model.start()
        model.previous()
        check(model.cursor == 0 && model.isAtStart, "Start navigation is clamped")
        model.resume()
        model.observe(position(game.states[1].codes))
        settle()
        check(model.cursor == 0 && model.guidanceSquares.isEmpty, "Analysis ignores hardware progression")

        model.setMode(.performance)
        check(!model.isRunning && model.needsSynchronization, "Entering Performance requires explicit resume and synchronization")
        model.resume()
        settle()
        check(model.cursor == 0 && model.needsSynchronization && model.guidanceSquares == [12, 28], "Already-played next move cannot skip starting setup")
        model.observe(position(game.states[0].codes))
        check(!model.needsSynchronization && model.guidanceSquares == [12, 28], "Matching current setup arms next move and lights both squares")
        var lifted = game.states[0].codes
        lifted[12] = 0
        model.observe(position(lifted))
        settle()
        check(model.cursor == 0 && !model.settling && model.guidanceSquares == [12, 28], "A lifted pawn does not advance")
        model.observe(position(game.states[2].codes))
        settle()
        check(model.cursor == 0, "A later PGN position cannot skip moves")
        model.observe(position(game.states[1].codes))
        check(model.settling && model.cursor == 0, "A complete next move must settle")
        model.observe(position(game.states[0].codes))
        settle()
        check(model.cursor == 0 && !model.settling, "Restoring current position cancels pending advancement")
        model.observe(position(game.states[1].codes))
        model.observe(position(game.states[1].codes))
        settle()
        check(model.cursor == 1 && model.nextRecord?.san == "e5", "Stable exact target advances exactly one move")
        check(model.guidanceSquares == [36, 52], "Next recorded move gets new guidance")

        model.observe(position(game.states[2].codes))
        model.pause()
        settle()
        check(model.cursor == 1 && !model.isRunning && model.guidanceSquares.isEmpty, "Pause cancels pending move and clears LEDs")
        model.resume()
        settle()
        check(model.cursor == 1 && model.needsSynchronization, "Resume cannot commit a move completed while pausing")
        model.observe(position(game.states[1].codes))
        model.observe(position(game.states[2].codes))
        model.setConnection(false)
        settle()
        check(model.cursor == 1 && model.physicalCodes == nil && model.guidanceSquares.isEmpty, "Disconnect cancels pending move and clears physical state and LEDs")
        model.setConnection(true)
        model.observe(position(game.states[2].codes))
        model.resume()
        settle()
        check(model.cursor == 1 && model.needsSynchronization, "Reconnect requires current position before progressing")
        model.observe(position(game.states[1].codes))
        model.observe(position(game.states[2].codes))
        model.invalidateSnapshot()
        settle()
        check(model.cursor == 1 && !model.hasValidSnapshot && model.guidanceSquares.isEmpty, "Invalid frame cancels pending move and clears guidance")
        model.observe(position(game.states[2].codes))
        settle()
        check(model.cursor == 1 && model.needsSynchronization, "Next valid frame cannot bypass invalid-frame resynchronization")
        model.observe(position(game.states[1].codes))
        model.observe(position(game.states[2].codes))
        settle()
        check(model.cursor == 2, "Progress resumes after matching current position")

        model.observe(position(game.states[3].codes))
        model.setMode(.display)
        settle()
        check(model.cursor == 2 && model.guidanceSquares.isEmpty, "Mode change cancels queued progression and clears LEDs")
        model.setMode(.performance)
        model.seek(1)
        model.resume()
        settle()
        check(model.cursor == 1 && model.needsSynchronization, "Seeking requires synchronization at the selected position")
        model.observe(position(game.states[1].codes))
        model.observe(position(game.states[2].codes))
        model.seek(0)
        settle()
        check(model.cursor == 0 && !model.isRunning && model.guidanceSquares.isEmpty, "Seek cancels a queued move")
        model.observe(position(game.states[0].codes))
        model.resume()
        check(!model.needsSynchronization && !model.guidanceSquares.isEmpty, "Resume accepts valid cached matching setup without a new HID event")
        model.observe(position(game.states[1].codes))
        try model.importPGN("1. d4 d5 *")
        settle()
        check(model.games.count == 2 && model.cursor == 0 && !model.isRunning, "Import preserves games and cancels old game progression")
        let secondID = model.selectedID
        model.select(game.id)
        check(model.selectedID == game.id && model.cursor == 0 && model.needsSynchronization, "Selecting a memory game resets cursor and synchronization")
        do {
            try model.importPGN("1. e9 *")
            check(false, "Malformed import throws")
        } catch {
            check(model.games.count == 2 && model.selectedID == game.id, "Malformed import leaves library and selection unchanged")
        }
        model.select(secondID!)
        ready(model)
        var stray = model.currentState!.codes
        stray[1] = 0
        stray[18] = 4
        model.observe(position(stray))
        check(model.guidanceSquares == [1, 11, 18, 27], "Guidance includes a misplaced piece outside the intended move")
        model.pause()

        let castle = try custom("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1", "1. O-O *")
        ready(castle)
        check(castle.guidanceSquares == [4, 5, 6, 7], "Castling guides king and rook source and destination")
        let castleStart = castle.currentState!
        let rookOnly = castleStart.applying(castleStart.move(uci: "h1f1")!)
        castle.observe(position(rookOnly.codes))
        settle()
        check(castle.cursor == 0, "Rook-first partial castling cannot advance")
        var kingOnly = castleStart.codes
        kingOnly[4] = 0
        kingOnly[6] = 1
        castle.observe(position(kingOnly))
        settle()
        check(castle.cursor == 0, "King-first partial castling cannot advance")
        castle.observe(position(castle.selectedGame!.states[1].codes))
        settle()
        check(castle.cursor == 1 && !castle.isRunning && castle.guidanceSquares.isEmpty, "Complete castling advances and completion clears guidance")
        castle.resume()
        check(!castle.isRunning && castle.guidanceSquares.isEmpty, "Completed game cannot restart lights without seeking")

        let capture = try custom("7k/8/8/8/8/4p3/3P4/7K w - - 0 1", "1. dxe3 *")
        ready(capture)
        var capturePartial = capture.currentState!.codes
        capturePartial[20] = 0
        capture.observe(position(capturePartial))
        settle()
        check(capture.cursor == 0, "Captured piece removal alone cannot advance")
        capture.observe(position(capture.selectedGame!.states[1].codes))
        settle()
        check(capture.cursor == 1, "Complete capture advances")

        let ep = try custom("7k/8/8/3pP3/8/8/8/K7 w - d6 0 2", "2. exd6 *")
        ready(ep)
        check(ep.guidanceSquares == [35, 36, 43], "En passant also lights the captured pawn square")
        var epPartial = ep.currentState!.codes
        epPartial[36] = 0
        epPartial[43] = 6
        ep.observe(position(epPartial))
        settle()
        check(ep.cursor == 0, "En passant waits for captured pawn removal")
        ep.observe(position(ep.selectedGame!.states[1].codes))
        settle()
        check(ep.cursor == 1, "Complete en passant advances")

        let promotion = try custom("7k/P7/8/8/8/8/8/7K w - - 0 1", "1. a8=Q+ *")
        ready(promotion)
        var pawnOnLastRank = promotion.currentState!.codes
        pawnOnLastRank[48] = 0
        pawnOnLastRank[56] = 6
        promotion.observe(position(pawnOnLastRank))
        settle()
        check(promotion.cursor == 0, "Promotion waits for the promoted piece")
        var wrongPromotion = pawnOnLastRank
        wrongPromotion[56] = 3
        promotion.observe(position(wrongPromotion))
        settle()
        check(promotion.cursor == 0, "A different promotion piece cannot advance")
        promotion.observe(position(promotion.selectedGame!.states[1].codes))
        settle()
        check(promotion.cursor == 1, "The exact recorded promotion advances")

        let empty = try study("*")
        ready(empty)
        check(empty.isAtEnd && !empty.isRunning && empty.guidanceSquares.isEmpty, "An empty game completes without guidance")
        let offline = try study()
        offline.setMode(.analysis)
        let original = offline.selectedGame!
        check(offline.playOffline(original.moves[0]) && offline.cursor == 1, "Screen PGN move advances matching main line")
        let c5 = offline.currentState!.move(uci: "c7c5")!
        check(offline.playOffline(c5), "Different legal move creates an offline variation")
        check(offline.games.count == 2 && offline.selectedID != original.id, "Variation preserves original imported game")
        check(offline.games.first!.moves == original.moves, "Original mainline unchanged")
        check(offline.selectedGame!.moves.map(\.uci) == ["e2e4", "c7c5"], "Variation retains prefix and selected move")
        offline.previous()
        offline.next()
        check(offline.cursor == 2, "Variation supports undo and redo navigation")
        offline.select(original.id)
        offline.setMode(.performance)
        check(!offline.playOffline(original.initialState.move(uci: "d2d4")!), "Offline rehearsal rejects a different move")
        check(offline.playOffline(original.moves[0]) && offline.cursor == 1, "Offline rehearsal accepts expected move")
        offline.setConnection(true)
        check(!offline.playOffline(original.moves[1]), "Connected study rejects mouse moves")
        print("Study tests: \(checks - failures)/\(checks) passed.")
        if failures != 0 { exit(1) }
    }
}
