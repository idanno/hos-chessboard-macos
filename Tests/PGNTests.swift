import Foundation

@main
struct PGNTests {
    static var checks = 0

    static func require(_ condition: @autoclosure () -> Bool, _ message: String) {
        checks += 1
        if !condition() {
            fputs("FAIL: \(message)\n", stderr)
            exit(1)
        }
    }

    static func rejects(_ text: String, containing expected: String) {
        do {
            _ = try PGNGame.parse(text)
            require(false, "Rejects \(expected)")
        } catch {
            require(error.localizedDescription.contains(expected), "Helpful error for \(expected): \(error.localizedDescription)")
        }
    }

    static func main() throws {
        let pasted = try PGNGame.parse("[Event\u{a0}\"Café\u{a0}Open ©\"]\r\n1.\u{a0}e4\u{a0}e5 *")[0]
        require(pasted.records.map(\.san) == ["e4", "e5"], "Nonbreaking spaces separate pasted PGN moves")
        require(pasted.tags["Event"] == "Café Open ©", "Nonbreaking spaces normalize without corrupting Unicode tags")
        let redundant = try PGNGame.parse("1. Ng1f3 Nb8c6 *")
        require(redundant[0].records.map(\.san) == ["Nf3", "Nc6"], "Accepts explicit legal origins")
        rejects("1. Nbf3 *", containing: "Illegal or ambiguous")
        rejects("1. Ng1xf3 *", containing: "Illegal or ambiguous")
        let collection = #"""
        % Non-PGN transport line
        [Event "City \"Open\" \\ A"] [White "Alice"] [Black "Bob"]
        [Result "*"]

        1.e4 {A comment containing (variations) and "quotes"} e5$1
        2.Nf3 (2. Bc4 Nc6 (2... Nf6) 3. d3) Nc6 3.Bb5 a6
        4.Ba4 Nf6 5.0-0!? Be7 ; the next move is White's
        6.Re1 b5 7.Bb3 d6 8.c3 0-0 9.h3 *

        [White "Carol"] [Black "Dan"] [Result "0-1"]
        1 . f3 1 ... e5 2.g4 Qh4++!? 0-1
        """#
        let games = try PGNGame.parse("\u{feff}" + collection.replacingOccurrences(of: "\n", with: "\r\n"))
        require(games.count == 2, "Loads every game from one PGN")
        require(games[0].id != games[1].id, "Games have distinct identifiers")
        let opening = games[0]
        require(opening.title == "Alice — Bob · City \"Open\" \\ A", "Escaped headers and useful library title")
        require(opening.tags["Event"] == "City \"Open\" \\ A", "Unescapes header quotes and backslashes")
        require(opening.moves.count == 17, "Comments and nested variations add no mainline moves")
        require(opening.records.map(\.san) == ["e4", "e5", "Nf3", "Nc6", "Bb5", "a6", "Ba4", "Nf6", "O-O", "Be7", "Re1", "b5", "Bb3", "d6", "c3", "O-O", "h3"], "Reconstructs canonical SAN")
        require(opening.states.count == opening.moves.count + 1, "Keeps starting and every subsequent position")
        require(opening.initialState == .initial && opening.states.first == .initial, "Standard starting board")
        for index in opening.moves.indices {
            require(opening.states[index].applying(opening.moves[index]) == opening.states[index + 1], "Position \(index + 1) matches legal replay")
            require(opening.records[index].fenAfter == opening.states[index + 1].fen, "Record \(index + 1) matches position")
            require(opening.records[index].ply == index + 1 && opening.records[index].uci == opening.moves[index].uci, "Stable move records")
        }
        require(opening.records[8].uci == "e1g1" && opening.records[15].uci == "e8g8", "Both castling moves resolved")
        require(games[1].result == .blackWins && games[1].states.last!.isCheckmate, "Checkmate game result and final state")
        require(games[1].records.last?.san == "Qh4#", "Noncanonical check annotations normalized")
        require(opening.pgn.contains(#"[Event "City \"Open\" \\ A"]"#), "Export re-escapes headers")
        require(!opening.pgn.contains("variations") && !opening.pgn.contains("$1"), "Exports playable mainline without annotations")
        for original in games {
            let reimport = try PGNGame.parse(original.pgn)[0]
            require(reimport.states == original.states, "Normalized PGN reimports to identical positions")
            require(reimport.records == original.records && reimport.result == original.result, "Normalized PGN preserves records and result")
            require(reimport.pgn == original.pgn, "Export stabilizes after round trip")
            let movetext = original.pgn.components(separatedBy: "\n\n").last!
            require(movetext.split(separator: "\n").allSatisfy { $0.count < 80 }, "Export wraps movetext below 80 characters")
        }

        let castles = try PGNGame.parse("""
        [SetUp "1"] [FEN "r3k2r/8/8/8/8/8/8/R3K2R w KQkq - 0 1"]
        [Variant "Standard"]
        1. 0-0 0-0-0 *
        """)[0]
        require(castles.records.map(\.san) == ["O-O", "O-O-O"], "Custom-start castles on both sides")
        require(castles.states[1].codes[5] == 3 && castles.states[1].codes[6] == 1, "White rook and king castle")
        require(castles.states[2].codes[59] == 9 && castles.states[2].codes[58] == 7, "Black rook and king castle")
        require(castles.pgn.contains("[SetUp \"1\"]") && castles.pgn.contains(castles.initialState.fen), "Preserves custom initial position on export")

        let ep = try PGNGame.parse("""
        [FEN "7k/3p4/8/4P3/8/8/8/K7 b - - 0 23"]
        23...d5 24.exd6 e.p. *
        """)[0]
        require(!ep.initialState.whiteToMove && ep.initialState.fullmoveNumber == 23, "Black-to-move FEN retains turn and numbering")
        require(ep.records[0].moveNumber == 23 && !ep.records[0].isWhite && ep.records[1].moveNumber == 24, "Records follow custom move numbering")
        require(ep.moves.map(\.uci) == ["d7d5", "e5d6"], "Resolves en passant mainline")
        require(ep.states.last!.codes[35] == 0 && ep.states.last!.codes[43] == 6, "En passant removes captured pawn")
        require(ep.pgn.contains("23... d5 24. exd6 *"), "Black-start canonical movetext")
        require(ep.pgn.contains("[SetUp \"1\"]"), "FEN-only import adds SetUp on export")
        let epRoundTrip = try PGNGame.parse(ep.pgn)[0]
        require(epRoundTrip.states == ep.states, "Black-start custom PGN round trip")

        let promotion = try PGNGame.parse("""
        [SetUp "1"] [FEN "7k/P7/8/8/8/8/8/7K w - - 0 1"]
        1.a8Q+ *
        """)[0]
        require(promotion.moves[0].promotion == .queen && promotion.records[0].san == "a8=Q+", "Promotion imports common spelling and exports canonical SAN")
        require(promotion.states.last!.codes[56] == 2, "Promotion replaces pawn with queen")
        let underpromotion = try PGNGame.parse("""
        [FEN "7k/P7/8/8/8/8/8/7K w - - 0 1"]
        1.a8=N *
        """)[0]
        require(underpromotion.moves[0].promotion == .knight, "Preserves underpromotion choice")

        let ambiguousStart = "[FEN \"7k/8/8/8/8/8/8/1N3N1K w - - 0 1\"]\n"
        let disambiguated = try PGNGame.parse(ambiguousStart + "1.Nbd2 *")[0]
        require(disambiguated.moves[0].uci == "b1d2", "Resolves SAN disambiguation")
        rejects(ambiguousStart + "1.Nd2 *", containing: "ambiguous move \"Nd2\"")
        let minimal = try PGNGame.parse("1 e4 e5 2 Nf3 Nc6 *")[0]
        require(minimal.records.count == 4, "Import accepts move numbers without periods")
        let withoutNumbers = try PGNGame.parse("d4 d5 c4 e6 *")[0]
        require(withoutNumbers.moves.count == 4, "Import accepts omitted move numbers")
        let emptyGame = try PGNGame.parse("*")[0]
        require(emptyGame.moves.isEmpty && emptyGame.states == [.initial], "A result-only game is a valid starting position")
        require(emptyGame.title == "White — Black", "Missing player names have readable defaults")
        require(tryResultOnlyGames() == 4, "Supports every game termination marker")

        rejects("", containing: "No games")
        rejects("{only a comment}", containing: "No games")
        rejects("1.e4", containing: "missing its final result marker")
        rejects("[White \"Alice\"]", containing: "missing its final result marker")
        rejects("1.e4 e5 2.Bh6 *", containing: "game 1, move 2.")
        rejects("1.e=4 *", containing: "Illegal or ambiguous")
        rejects("1.N=f3 *", containing: "Illegal or ambiguous")
        rejects("1.e4 e5 *\n1.d4 d5 2.Qh5 *", containing: "game 2, move 2.")
        rejects("1.e4 2.e5 *", containing: "expected 1")
        rejects("1.e4 e5\n[Event \"Next\"]\n*", containing: "missing its result marker")
        rejects("[Result \"1-0\"]\n1.e4 *", containing: "disagrees")
        rejects("[Result \"win\"]\n*", containing: "Invalid Result")
        rejects("[Event \"A\"] [Event \"B\"] *", containing: "Duplicate Event")
        rejects("[Variant \"Chess960\"] *", containing: "Unsupported Variant")
        rejects("[Variant \"Atomic\"] *", containing: "Unsupported Variant")
        rejects("[SetUp \"1\"] *", containing: "requires a FEN")
        rejects("[SetUp \"2\"] *", containing: "SetUp must be")
        rejects("[FEN \"bad\"] *", containing: "Invalid starting FEN")
        rejects("[FEN \"8/8/8/8/8/8/8/K7 w - - 0 1\"] *", containing: "Invalid starting FEN")
        rejects("[FEN \"8/8/8/8/8/8/8/Kk6 w - - 0 1\"] *", containing: "just moved is in check")
        rejects("[FEN \"7k/8/8/8/8/8/8/K7 b - - \(Int.max) 1\"] *", containing: "Invalid starting FEN")
        rejects("[SetUp \"0\"] [FEN \"\(ChessState.initial.fen)\"] *", containing: "conflicts")
        rejects("1.e4 {unfinished", containing: "Unclosed comment")
        rejects("1.e4 (1.d4 *", containing: "Unclosed variation")
        rejects("1.e4 ) *", containing: "Unexpected closing variation")
        rejects("(1.e4) *", containing: "variation must follow")
        rejects("1.e4 $ *", containing: "must be followed by a number")
        rejects("$1 *", containing: "annotation must follow")
        rejects("1.e4 ep *", containing: "does not follow an en passant")
        rejects("[Event unquoted] *", containing: "Expected a quoted value")
        rejects("[Event \"unfinished", containing: "Unclosed quoted value")
        rejects(#"[Event "bad\n"] *"#, containing: "Invalid escape")
        rejects("[Event \"A\" *", containing: "Expected ]")
        rejects("1.e4 } *", containing: "Unexpected character")
        rejects("1.f3 e5 2.g4 Qh4# 3.a3 *", containing: "Illegal or ambiguous")
        print("PGN tests passed (\(checks) checks).")
    }

    static func tryResultOnlyGames() -> Int {
        (try? PGNGame.parse("* 1-0 0-1 1/2-1/2").count) ?? 0
    }
}
