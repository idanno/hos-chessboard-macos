import Foundation

/// Only guide a candidate when the real board matches the analyzed position.
/// Include rook movement and removed pawns for castling and en passant.
enum AnalysisGuidance {
    static func squares(state: ChessState?, physicalCodes: [UInt8]?, lines: [EngineLine], rank: Int) -> [Int] {
        guard (1...2).contains(rank), let state, physicalCodes == state.codes,
              let move = lines.first(where: { $0.rank == rank })?.moves.first,
              state.legalMoves.contains(move) else { return [] }
        let next = state.applying(move)
        return (0..<64).filter { state.codes[$0] != next.codes[$0] }
    }
}
