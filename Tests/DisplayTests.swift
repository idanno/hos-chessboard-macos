import Foundation

@main struct DisplayTests {
    static var checks = 0
    static func check(_ value: Bool, _ message: String) {
        checks += 1
        if !value { fatalError(message) }
    }
    static func recorder(_ fen: String? = nil) -> GameRecorder {
        var r = GameRecorder(initialState: fen.flatMap { ChessState(fen: $0) } ?? .initial)
        r.setObservationOnly(true)
        r.observe(codes: r.state.codes)
        return r
    }
    static func transfer(_ from: String, _ to: String, _ r: inout GameRecorder) {
        func square(_ text: String) -> Int { (0..<64).first { BoardPosition.squareName($0) == text }! }
        let a = square(from), b = square(to)
        var board = r.state.codes
        board[b] = board[a]; board[a] = 0
        let old = r.history.count
        r.observe(codes: board)
        check(r.history.count == old + 1 && r.state.codes == board, "Records \(from)-\(to) exactly")
        check(r.statusText == "Recording board moves.", "Neutral status")
        let displayed = r.history.last!.displaySAN
        check(!displayed.contains("+") && !displayed.contains("#") && !displayed.contains("?"), "No rule annotations on the scoresheet")
    }
    static func main() throws {
        for (fen, from, to, san) in [
            ("6k1/8/8/8/8/8/4K3/R7 w - - 0 1", "a1", "d1", "Rd1"),
            ("6k1/8/8/8/8/8/4K3/R6R w - - 0 1", "a1", "d1", "Rad1"),
            ("7k/8/8/8/8/8/r2RK3/R7 w - - 0 1", "a1", "d1", "Rd1"), // d2 rook pinned to e2
            ("7k/8/8/8/8/R7/8/R6K w - - 0 1", "a1", "a2", "R1a2"),
            ("7k/8/8/8/1N3N2/8/1N6/7K w - - 0 1", "b4", "d3", "Nb4d3"),
            ("3k4/8/8/8/8/8/4K3/R2n3R w - - 0 1", "a1", "d1", "Raxd1+")
        ] {
            var game = recorder(fen)
            transfer(from, to, &game)
            check(game.history[0].san == san, "Physical move records \(san)")
            check(game.pgn.hasSuffix("1. \(san) *\n"), "Export writes \(san)")
            check(try PGNGame.parse(game.pgn)[0].records == game.history, "Re-import preserves \(san)")
        }
        var opening = recorder()
        transfer("g1", "f3", &opening)
        let legacyPGN = opening.pgn.replacingOccurrences(of: "1. Nf3 *", with: "1. Ng1f3 *")
        let importedOpening = try PGNGame.parse(legacyPGN)[0]
        check(importedOpening.records[0].san == "Nf3" && importedOpening.pgn.hasSuffix("1. Nf3 *\n"),
              "Old HOS PGN imports and exports with a short origin")
        var legacySave = opening.savedGame
        legacySave.notations = ["Ng1f3"]
        check(try GameRecorder.restore(legacySave).history == opening.history, "Old autosave restores as Nf3")
        var r = recorder()
        var lift = r.state.codes; lift[12] = 0
        r.observe(codes: lift)
        check(r.history.isEmpty, "Lift is not a move")
        transfer("e2", "e5", &r) // three-square pawn move
        transfer("e7", "e4", &r)
        transfer("g1", "g3", &r) // impossible knight move
        transfer("b1", "c3", &r) // same player moves twice
        check(r.history.suffix(2).map(\.san) == ["Ng1g3", "Nb1c3"], "Illegal and out-of-turn pieces retain explicit origins")
        check(r.history.map(\.uci) == ["e2e5", "e7e4", "g1g3", "b1c3"], "Retains every transfer in order")
        let saved = try JSONDecoder().decode(SavedGame.self, from: JSONEncoder().encode(r.savedGame))
        var restored = try GameRecorder.restore(saved)
        check(restored.history == r.history && restored.state == r.state, "Restart preserves observed moves")
        check(restored.undo() && restored.redo() && restored.state == r.state, "Undo/redo preserves observed positions")
        let parsed = try PGNGame.parse(r.pgn)[0]
        check(parsed.records == r.history && parsed.states.last == r.state, "PGN roundtrip preserves observed positions")
        check(try PGNGame.parse(parsed.pgn)[0].records == r.history, "Canonical library export roundtrip")
        let temp = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: temp) }
        var library: GameLibrary? = GameLibrary(url: temp.appendingPathComponent("games.sqlite"))
        check(try library!.save(pgn: r.pgn) == 1, "Library saves observed game without an illegality notice")
        library = nil
        library = GameLibrary(url: temp.appendingPathComponent("games.sqlite"))
        check(try PGNGame.parse(library!.pgn(id: library!.entries[0].id))[0].states.last == r.state, "Library reopen preserves game")
        var pinned = recorder("4r2k/8/8/8/8/8/4R3/4K3 w - - 0 1")
        transfer("e2", "d2", &pinned)
        check(pinned.result == .ongoing, "Leaving king exposed does not finish game")
        transfer("h8", "h7", &pinned)
        check(try PGNGame.parse(pinned.pgn)[0].moves.count == 2, "Replay retains king exposure")
        var mate = recorder()
        for (a,b) in [("f2","f3"),("e7","e5"),("g2","g4"),("d8","h4")] { transfer(a,b,&mate) }
        check(mate.history.last?.displaySAN == "Qh4" && mate.pgn.hasSuffix("Qh4# *\n"),
              "Live scoresheet hides mate and PGN exports its SAN suffix")
        check(mate.result == .ongoing && mate.resultReason == nil, "No automatic checkmate announcement/result")
        transfer("a2","a3",&mate) // continue after unclaimed checkmate
        check(mate.history.count == 5, "Still records after checkmate")
        var capture = recorder("7k/8/8/8/8/8/4r3/4K3 w - - 0 1")
        transfer("e1","e2",&capture)
        var kingCapture = recorder("7k/8/8/8/8/8/8/R6K w - - 0 1")
        transfer("a1","h8",&kingCapture)
        check(try GameRecorder.restore(kingCapture.savedGame).state == kingCapture.state, "King capture retained in autosave")
        check(try PGNGame.parse(kingCapture.pgn)[0].states.last == kingCapture.state, "King capture retained in PGN")
        var pawn = recorder("7k/P7/8/8/8/8/8/7K w - - 0 1")
        transfer("a7","a8",&pawn)
        check(try PGNGame.parse(pawn.pgn)[0].states.last == pawn.state, "Unpromoted pawn retained")
        var promoted = pawn.state.codes; promoted[56] = 2
        pawn.observe(codes: promoted)
        check(pawn.history.count == 1 && pawn.history[0].displaySAN == "a8=Q" && pawn.history[0].san == "a8=Q+",
              "Delayed promotion updates the visible entry and exported check")
        check(try GameRecorder.restore(pawn.savedGame).state == pawn.state, "Delayed promotion persists")
        var previous = GameRecorder()
        for uci in ["f2f3", "e7e5", "g2g4", "d8h4"] { _ = previous.play(previous.state.move(uci: uci)!) }
        check(previous.result == .blackWins, "Strict checkmate control")
        previous.setObservationOnly(true)
        check(previous.result == .ongoing && previous.history.last?.displaySAN == "Qh4", "Entering Display hides adjudication and check markers")
        check(try GameRecorder.restore(previous.savedGame).result == .ongoing, "Observation policy survives saved former checkmate")
        check(try PGNGame.parse(previous.pgn)[0].moves.count == 4, "Earlier legal notation roundtrips with observation extension")
        var castle = recorder("r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1")
        var kingOnly = castle
        transfer("e1", "g1", &kingOnly)
        check(kingOnly.history[0].san == "Ke1g1", "A king transfer with a stationary rook is recorded explicitly")
        let next = castle.state.applying(castle.state.move(uci: "e1g1")!)
        castle.observe(codes: next.codes)
        check(castle.history.count == 1 && castle.history[0].san == "O-O", "Completed castling snapshot")
        var ep = recorder("7k/8/8/3pP3/8/8/8/7K w - d6 0 1")
        ep.observe(codes: ep.state.applying(ep.state.move(uci: "e5d6")!).codes)
        check(ep.history.count == 1 && ep.history[0].san == "exd6", "Completed en passant snapshot")
        check(try PGNGame.parse(ep.pgn)[0].states.last == ep.state, "En passant roundtrip")
        var strict = GameRecorder(); strict.observe(codes: strict.state.codes)
        check(!strict.play(ChessMove(from: 12, to: 36)), "Analysis recorder still rejects illegal move")
        do { _ = try PGNGame.parse("1. e5 *"); fatalError("Ordinary PGN accepted illegal move") } catch {}
        var screen = recorder()
        check(screen.play(ChessMove(from: 12, to: 36)), "Offline Display accepts illegal destination")
        screen.newGame()
        check(screen.observationOnly, "New Display game retains observation policy")
        let session = GameSession()
        session.setObservationOnly(true)
        session.setConnection(true)
        session.observe(BoardPosition(codes: ChessState.initial.codes))
        var physical = ChessState.initial.codes
        physical[36] = physical[12]; physical[12] = 0
        session.observe(BoardPosition(codes: physical))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        check(session.recorder.history.count == 1, "Debounced USB path records illegal transfer")
        check(session.storageError == nil && !session.canConfirm, "No warning or special confirmation")
        let resumed = GameSession()
        resumed.setObservationOnly(true)
        check(resumed.recorder.state.codes == physical && resumed.storageError == nil, "USB observation persists across session restart")
        session.setObservationOnly(false)
        physical[32] = physical[48]; physical[48] = 0 // legal black a7-a5
        session.observe(BoardPosition(codes: physical))
        RunLoop.current.run(until: Date().addingTimeInterval(0.6))
        check(session.recorder.history.count == 2, "Switch to Analysis resumes strict live recording")
        print("Display recording tests passed: \(checks) checks")
    }
}
