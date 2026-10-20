import Foundation

enum PieceKind: String, CaseIterable {
    case king, queen, rook, knight, bishop, pawn
}

struct BoardPiece: Equatable {
    let kind: PieceKind
    let isWhite: Bool

    /// Use filled glyphs for both sides; the view supplies the piece color.
    var symbol: String {
        switch kind {
        case .king: return "♚"
        case .queen: return "♛"
        case .rook: return "♜"
        case .knight: return "♞"
        case .bishop: return "♝"
        case .pawn: return "♟"
        }
    }

    var name: String { "\(isWhite ? "White" : "Black") \(kind.rawValue)" }

    var fen: String {
        let letter: String
        switch kind {
        case .king: letter = "k"
        case .queen: letter = "q"
        case .rook: letter = "r"
        case .knight: letter = "n"
        case .bishop: letter = "b"
        case .pawn: letter = "p"
        }
        return isWhite ? letter.uppercased() : letter
    }
}

/// A hardware position, without inferred turn, castling, or move history.
/// Native indices run a1...h1, a2...h2, through a8...h8.
struct BoardPosition: Equatable {
    let codes: [UInt8]

    init(codes: [UInt8]) {
        precondition(codes.count == 64 && codes.allSatisfy { $0 <= 12 })
        self.codes = codes
    }

    init?(report: [UInt8]) {
        // Clock/status reports begin with 0xff. Never decode their payload.
        guard report.count == 32, report.first != 0xff else { return nil }
        var decoded: [UInt8] = []
        decoded.reserveCapacity(64)
        for byte in report {
            let low = byte & 0x0f
            let high = byte >> 4
            // Reject the entire frame instead of displaying unknown codes as empty.
            guard low <= 12, high <= 12 else { return nil }
            decoded.append(low)
            decoded.append(high)
        }
        codes = decoded
    }

    subscript(index: Int) -> BoardPiece? {
        guard codes.indices.contains(index) else { return nil }
        let code = codes[index]
        guard code != 0 else { return nil }
        let kind: PieceKind
        switch (code - 1) % 6 {
        case 0: kind = .king
        case 1: kind = .queen
        case 2: kind = .rook
        case 3: kind = .knight
        case 4: kind = .bishop
        default: kind = .pawn
        }
        return BoardPiece(kind: kind, isWhite: code <= 6)
    }

    /// The placement field of FEN, ordered rank 8 down to rank 1.
    var placement: String {
        (0..<8).reversed().map { rank in
            var row = ""
            var emptyCount = 0
            for file in 0..<8 {
                if let piece = self[rank * 8 + file] {
                    if emptyCount > 0 { row += String(emptyCount) }
                    emptyCount = 0
                    row += piece.fen
                } else {
                    emptyCount += 1
                }
            }
            if emptyCount > 0 { row += String(emptyCount) }
            return row
        }.joined(separator: "/")
    }

    var whiteCount: Int { codes.filter { (1...6).contains($0) }.count }
    var blackCount: Int { codes.filter { (7...12).contains($0) }.count }

    static func squareName(_ index: Int) -> String {
        precondition((0..<64).contains(index), "Square index must be in 0...63")
        let file = String(UnicodeScalar(97 + index % 8)!)
        return "\(file)\(index / 8 + 1)"
    }

    func changedIndices(from previous: BoardPosition) -> [Int] {
        codes.indices.filter { codes[$0] != previous.codes[$0] }
    }
}
