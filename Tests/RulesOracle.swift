import Foundation
@main struct RulesOracle {
    static func main() throws {
        while let line = readLine() {
            guard let state = ChessState(fen: line) else { print("{}"); continue }
            let moves = state.legalMoves.map { move -> [String:String] in
                ["uci": move.uci, "san": state.san(for: move), "fen": state.applying(move).fen]
            }
            let result: [String:Any] = ["fen": state.fen, "moves": moves,
                "check": state.isInCheck, "mate": state.isCheckmate, "stalemate": state.isStalemate,
                "insufficient": state.hasInsufficientMaterial, "repetition": state.repetitionKey]
            let data = try JSONSerialization.data(withJSONObject: result, options: [.sortedKeys])
            print(String(data: data, encoding: .utf8)!)
        }
    }
}
