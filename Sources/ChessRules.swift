import Foundation

extension PieceKind: Codable {
    init(from decoder: Decoder) throws {
        let container = try decoder.singleValueContainer()
        let value = try container.decode(String.self)
        guard let kind = PieceKind(rawValue: value) else {
            throw DecodingError.dataCorruptedError(in: container, debugDescription: "Unknown chess piece")
        }
        self = kind
    }

    func encode(to encoder: Encoder) throws {
        var container = encoder.singleValueContainer()
        try container.encode(rawValue)
    }
}

struct ChessMove: Equatable, Codable {
    let from: Int
    let to: Int
    let promotion: PieceKind?

    init(from: Int, to: Int, promotion: PieceKind? = nil) {
        self.from = from
        self.to = to
        self.promotion = promotion
    }

    var uci: String {
        BoardPosition.squareName(from) + BoardPosition.squareName(to) + (promotion.map { kind in
            switch kind {
            case .queen: return "q"
            case .rook: return "r"
            case .bishop: return "b"
            case .knight: return "n"
            default: return ""
            }
        } ?? "")
    }
}

/// A complete chess position. Unlike the sensor position, this preserves the
/// side to move, castling rights, en-passant target, and move counters.
struct ChessState: Equatable {
    let codes: [UInt8]
    let whiteToMove: Bool
    let castlingRights: UInt8
    let enPassantTarget: Int?
    let halfmoveClock: Int
    let fullmoveNumber: Int

    private static let knightSteps = [(1, 2), (2, 1), (2, -1), (1, -2), (-1, -2), (-2, -1), (-2, 1), (-1, 2)]
    private static let diagonalSteps = [(1, 1), (1, -1), (-1, 1), (-1, -1)]
    private static let straightSteps = [(1, 0), (-1, 0), (0, 1), (0, -1)]
    private static let promotions: [PieceKind] = [.queen, .rook, .bishop, .knight]
    private static let fenCodes: [Character: UInt8] = [
        "K": 1, "Q": 2, "R": 3, "N": 4, "B": 5, "P": 6,
        "k": 7, "q": 8, "r": 9, "n": 10, "b": 11, "p": 12
    ]
    private static let codeFEN: [String] = ["", "K", "Q", "R", "N", "B", "P", "k", "q", "r", "n", "b", "p"]

    static var initial: ChessState {
        ChessState(fen: "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR w KQkq - 0 1")!
    }

    init(codes: [UInt8], whiteToMove: Bool, castlingRights: UInt8, enPassantTarget: Int?, halfmoveClock: Int, fullmoveNumber: Int) {
        self.codes = codes
        self.whiteToMove = whiteToMove
        self.castlingRights = castlingRights
        self.enPassantTarget = enPassantTarget
        self.halfmoveClock = halfmoveClock
        self.fullmoveNumber = fullmoveNumber
    }

    /// Parses all six FEN fields. It rejects malformed boards and impossible
    /// en-passant metadata; it does not try to prove the position is reachable.
    init?(fen: String) { self.init(fen: fen, observed: false) }

    init?(fen: String, observed: Bool) {
        let fields = fen.split(whereSeparator: { $0.isWhitespace })
        guard fields.count == 6, fields[1] == "w" || fields[1] == "b",
              // Leave ample headroom for move generation and replay to
              // increment counters from untrusted saved/imported positions.
              let halfmove = Int(fields[4]), halfmove >= 0, halfmove < Int.max / 2,
              let fullmove = Int(fields[5]), fullmove >= 1, fullmove < Int.max / 2 else { return nil }
        let rows = fields[0].split(separator: "/", omittingEmptySubsequences: false)
        guard rows.count == 8 else { return nil }
        var board = [UInt8](repeating: 0, count: 64)
        for (offset, row) in rows.enumerated() {
            var file = 0
            for character in row {
                if let digit = character.wholeNumberValue, (1...8).contains(digit), character.isASCII {
                    file += digit
                } else if let code = Self.fenCodes[character], file < 8 {
                    board[(7 - offset) * 8 + file] = code
                    file += 1
                } else {
                    return nil
                }
                guard file <= 8 else { return nil }
            }
            guard file == 8 else { return nil }
        }
        guard observed || (board.filter({ $0 == 1 }).count == 1 &&
              board.filter({ $0 == 7 }).count == 1 &&
              !(0..<8).contains(where: { board[$0] == 6 || board[$0] == 12 || board[56 + $0] == 6 || board[56 + $0] == 12 })) else { return nil }
        var rights: UInt8 = 0
        if fields[2] != "-" {
            for character in fields[2] {
                let flag: UInt8
                switch character {
                case "K": flag = 1
                case "Q": flag = 2
                case "k": flag = 4
                case "q": flag = 8
                default: return nil
                }
                guard rights & flag == 0 else { return nil }
                // A castling right needs its king and rook on their home squares.
                let (king, rook): (Int, Int) = [1: (4, 7), 2: (4, 0), 4: (60, 63), 8: (60, 56)][flag]!
                guard board[king] == (flag < 4 ? 1 : 7), board[rook] == (flag < 4 ? 3 : 9) else { return nil }
                rights |= flag
            }
        }
        let white = fields[1] == "w"
        var ep: Int?
        if fields[3] != "-" {
            guard let target = Self.squareIndex(String(fields[3])),
                  target / 8 == (white ? 5 : 2), board[target] == 0,
                  board[target + (white ? -8 : 8)] == (white ? 12 : 6) else { return nil }
            ep = target
        }
        self.init(codes: board, whiteToMove: white, castlingRights: rights,
                  enPassantTarget: ep, halfmoveClock: halfmove, fullmoveNumber: fullmove)
    }

    /// A playable position cannot leave the side that just moved in check;
    /// this test also rejects adjacent kings before legal-move generation.
    var isConsistentStart: Bool {
        let other = ChessState(codes: codes, whiteToMove: !whiteToMove, castlingRights: castlingRights,
                               enPassantTarget: nil, halfmoveClock: halfmoveClock, fullmoveNumber: fullmoveNumber)
        return !other.isInCheck
    }

    var placement: String {
        (0..<8).reversed().map { rank in
            var text = ""
            var empty = 0
            for file in 0..<8 {
                let code = codes[rank * 8 + file]
                if code == 0 { empty += 1; continue }
                if empty > 0 { text += String(empty); empty = 0 }
                text += Self.codeFEN[Int(code)]
            }
            if empty > 0 { text += String(empty) }
            return text
        }.joined(separator: "/")
    }

    private var castlingFEN: String {
        var result = ""
        for (flag, letter): (UInt8, String) in [(1, "K"), (2, "Q"), (4, "k"), (8, "q")] {
            if castlingRights & flag != 0 { result += letter }
        }
        return result.isEmpty ? "-" : result
    }

    var fen: String {
        "\(placement) \(whiteToMove ? "w" : "b") \(castlingFEN) \(enPassantTarget.map(BoardPosition.squareName) ?? "-") \(halfmoveClock) \(fullmoveNumber)"
    }

    /// FIDE repetition distinguishes an en-passant right only when a legal
    /// en-passant capture exists, including the king-safety test for pinned pawns.
    var repetitionKey: String {
        var ep = "-"
        if let target = enPassantTarget, legalMoves.contains(where: {
            $0.to == target && Self.kind(of: codes[$0.from]) == .pawn && $0.from % 8 != target % 8
        }) {
            ep = BoardPosition.squareName(target)
        }
        return "\(placement) \(whiteToMove ? "w" : "b") \(castlingFEN) \(ep)"
    }

    var legalMoves: [ChessMove] {
        pseudoLegalMoves.filter { move in
            let next = applyingUnchecked(move)
            return !next.isKingAttacked(white: whiteToMove)
        }
    }

    /// Legal moves paired with the position each produces. Enumerating them
    /// together avoids applying every legal move a second time, which
    /// legalMoves followed by applying would do.
    var legalMovesWithSuccessors: [(move: ChessMove, successor: ChessState)] {
        var pairs: [(move: ChessMove, successor: ChessState)] = []
        for move in pseudoLegalMoves {
            let next = applyingUnchecked(move)
            if !next.isKingAttacked(white: whiteToMove) { pairs.append((move, successor: next)) }
        }
        return pairs
    }

    var isInCheck: Bool { isKingAttacked(white: whiteToMove) }
    var isCheckmate: Bool { isInCheck && legalMoves.isEmpty }
    var isStalemate: Bool { !isInCheck && legalMoves.isEmpty }

    /// Proven material-only dead positions. It deliberately does not treat two
    /// knights, opposite-colored bishops, or other non-forced mates as draws.
    var hasInsufficientMaterial: Bool {
        let remaining = codes.indices.filter { codes[$0] != 0 && Self.kind(of: codes[$0]) != .king }
        if remaining.isEmpty { return true }
        if remaining.count == 1 {
            let kind = Self.kind(of: codes[remaining[0]])
            return kind == .bishop || kind == .knight
        }
        guard remaining.allSatisfy({ Self.kind(of: codes[$0]) == .bishop }) else { return false }
        let color = (remaining[0] / 8 + remaining[0] % 8) % 2
        return remaining.allSatisfy { ($0 / 8 + $0 % 8) % 2 == color }
    }

    /// The caller must supply a move from this state's legalMoves (or move(uci:)).
    /// Avoiding repeat generation here keeps legal-move enumeration inexpensive.
    func applying(_ move: ChessMove) -> ChessState { applyingUnchecked(move) }

    func move(uci: String) -> ChessMove? {
        legalMoves.first { $0.uci == uci.lowercased() }
    }

    /// Standard Algebraic Notation, including only legally required
    /// disambiguation, promotion, castling, check and checkmate suffixes.
    /// The caller must supply a legal move for this position.
    func san(for move: ChessMove) -> String { san(for: move, legalMoves: legalMoves) }

    /// - Parameter legalMoves: this position's legal moves, when the caller
    ///   already holds them; sharing them avoids regenerating the list per call.
    func san(for move: ChessMove, legalMoves: [ChessMove]) -> String {
        let kind = Self.kind(of: codes[move.from])!
        var result: String
        if kind == .king && abs(move.to - move.from) == 2 {
            result = move.to > move.from ? "O-O" : "O-O-O"
        } else {
            let capture = codes[move.to] != 0 || (kind == .pawn && move.from % 8 != move.to % 8)
            if kind == .pawn {
                result = capture ? Self.fileName(move.from) : ""
            } else {
                result = Self.sanLetter(kind)
                // A king is unique and pawns took the branch above, so only
                // queens, rooks, knights, and bishops ever need disambiguation.
                var alternatives: [ChessMove] = []
                if kind != .king {
                    alternatives = legalMoves.filter {
                        $0.from != move.from && $0.to == move.to && Self.kind(of: codes[$0.from]) == kind
                    }
                }
                if !alternatives.isEmpty {
                    if !alternatives.contains(where: { $0.from % 8 == move.from % 8 }) {
                        result += Self.fileName(move.from)
                    } else if !alternatives.contains(where: { $0.from / 8 == move.from / 8 }) {
                        result += String(move.from / 8 + 1)
                    } else {
                        result += BoardPosition.squareName(move.from)
                    }
                }
            }
            if capture { result += "x" }
            result += BoardPosition.squareName(move.to)
            if let promotion = move.promotion { result += "=" + Self.sanLetter(promotion) }
        }
        let next = applyingUnchecked(move)
        if next.isInCheck { result += next.legalMoves.isEmpty ? "#" : "+" }
        return result
    }

    private static func kind(of code: UInt8) -> PieceKind? {
        guard (1...12).contains(code) else { return nil }
        switch (code - 1) % 6 {
        case 0: return .king
        case 1: return .queen
        case 2: return .rook
        case 3: return .knight
        case 4: return .bishop
        default: return .pawn
        }
    }

    private static func code(for kind: PieceKind, white: Bool) -> UInt8 {
        let offset: UInt8
        switch kind {
        case .king: offset = 1
        case .queen: offset = 2
        case .rook: offset = 3
        case .knight: offset = 4
        case .bishop: offset = 5
        case .pawn: offset = 6
        }
        return offset + (white ? 0 : 6)
    }

    private static func sanLetter(_ kind: PieceKind) -> String {
        switch kind {
        case .king: return "K"
        case .queen: return "Q"
        case .rook: return "R"
        case .bishop: return "B"
        case .knight: return "N"
        case .pawn: return ""
        }
    }

    private static func fileName(_ square: Int) -> String { String(UnicodeScalar(97 + square % 8)!) }

    private static func squareIndex(_ text: String) -> Int? {
        let bytes = Array(text.utf8)
        guard bytes.count == 2, (97...104).contains(bytes[0]), (49...56).contains(bytes[1]) else { return nil }
        return Int(bytes[0] - 97) + 8 * Int(bytes[1] - 49)
    }

    private func isKingAttacked(white: Bool) -> Bool {
        guard let square = codes.firstIndex(of: white ? 1 : 7) else { return true }
        return isAttacked(square, byWhite: !white)
    }

    private func isAttacked(_ square: Int, byWhite white: Bool) -> Bool {
        let file = square % 8
        let rank = square / 8
        let pawnRank = rank + (white ? -1 : 1)
        if (0..<8).contains(pawnRank) {
            for pawnFile in [file - 1, file + 1] where (0..<8).contains(pawnFile) {
                if codes[pawnRank * 8 + pawnFile] == (white ? 6 : 12) { return true }
            }
        }
        for (dx, dy) in Self.knightSteps {
            let x = file + dx, y = rank + dy
            if (0..<8).contains(x), (0..<8).contains(y), codes[y * 8 + x] == (white ? 4 : 10) { return true }
        }
        for (dx, dy) in Self.diagonalSteps + Self.straightSteps {
            var x = file + dx, y = rank + dy
            var distance = 1
            while (0..<8).contains(x) && (0..<8).contains(y) {
                let code = codes[y * 8 + x]
                if code != 0 {
                    if (code <= 6) == white {
                        let kind = Self.kind(of: code)
                        if distance == 1 && kind == .king { return true }
                        if kind == .queen { return true }
                        if dx == 0 || dy == 0 {
                            if kind == .rook { return true }
                        } else if kind == .bishop { return true }
                    }
                    break
                }
                x += dx; y += dy; distance += 1
            }
        }
        return false
    }

    private var pseudoLegalMoves: [ChessMove] {
        var moves: [ChessMove] = []
        moves.reserveCapacity(48)
        func addPawn(_ from: Int, _ to: Int) {
            if to / 8 == 0 || to / 8 == 7 {
                for promotion in Self.promotions { moves.append(ChessMove(from: from, to: to, promotion: promotion)) }
            } else {
                moves.append(ChessMove(from: from, to: to))
            }
        }
        func canCapture(_ code: UInt8) -> Bool {
            code != 0 && (code <= 6) != whiteToMove && Self.kind(of: code) != .king
        }
        for from in codes.indices {
            let code = codes[from]
            guard code != 0, (code <= 6) == whiteToMove, let kind = Self.kind(of: code) else { continue }
            let file = from % 8, rank = from / 8
            switch kind {
            case .pawn:
                let delta = whiteToMove ? 8 : -8
                let next = from + delta
                guard (0..<64).contains(next) else { continue }
                if codes[next] == 0 {
                    addPawn(from, next)
                    if rank == (whiteToMove ? 1 : 6), codes[from + 2 * delta] == 0 {
                        moves.append(ChessMove(from: from, to: from + 2 * delta))
                    }
                }
                for targetFile in [file - 1, file + 1] where (0..<8).contains(targetFile) {
                    let to = next - file + targetFile
                    if canCapture(codes[to]) {
                        addPawn(from, to)
                    } else if to == enPassantTarget, codes[to] == 0, codes[to - delta] == (whiteToMove ? 12 : 6) {
                        moves.append(ChessMove(from: from, to: to))
                    }
                }
            case .knight:
                for (dx, dy) in Self.knightSteps {
                    let x = file + dx, y = rank + dy
                    guard (0..<8).contains(x), (0..<8).contains(y) else { continue }
                    let to = y * 8 + x
                    if codes[to] == 0 || canCapture(codes[to]) { moves.append(ChessMove(from: from, to: to)) }
                }
            case .bishop, .rook, .queen:
                let directions = kind == .bishop ? Self.diagonalSteps : (kind == .rook ? Self.straightSteps : Self.diagonalSteps + Self.straightSteps)
                for (dx, dy) in directions {
                    var x = file + dx, y = rank + dy
                    while (0..<8).contains(x) && (0..<8).contains(y) {
                        let to = y * 8 + x
                        if codes[to] == 0 { moves.append(ChessMove(from: from, to: to)) }
                        else {
                            if canCapture(codes[to]) { moves.append(ChessMove(from: from, to: to)) }
                            break
                        }
                        x += dx; y += dy
                    }
                }
            case .king:
                for (dx, dy) in Self.diagonalSteps + Self.straightSteps {
                    let x = file + dx, y = rank + dy
                    guard (0..<8).contains(x), (0..<8).contains(y) else { continue }
                    let to = y * 8 + x
                    if codes[to] == 0 || canCapture(codes[to]) { moves.append(ChessMove(from: from, to: to)) }
                }
                let home = whiteToMove ? 4 : 60
                guard from == home, !isAttacked(from, byWhite: !whiteToMove) else { continue }
                let rook: UInt8 = whiteToMove ? 3 : 9
                if castlingRights & (whiteToMove ? 1 : 4) != 0,
                   codes[home + 3] == rook, codes[home + 1] == 0, codes[home + 2] == 0,
                   !applyingUnchecked(ChessMove(from: home, to: home + 1)).isKingAttacked(white: whiteToMove) {
                    moves.append(ChessMove(from: home, to: home + 2))
                }
                if castlingRights & (whiteToMove ? 2 : 8) != 0,
                   codes[home - 4] == rook, codes[home - 1] == 0, codes[home - 2] == 0, codes[home - 3] == 0,
                   !applyingUnchecked(ChessMove(from: home, to: home - 1)).isKingAttacked(white: whiteToMove) {
                    moves.append(ChessMove(from: home, to: home - 2))
                }
            }
        }
        return moves
    }

    private func applyingUnchecked(_ move: ChessMove) -> ChessState {
        var next = codes
        let piece = next[move.from]
        let kind = Self.kind(of: piece)
        let captured = next[move.to]
        next[move.from] = 0
        next[move.to] = move.promotion.map { Self.code(for: $0, white: whiteToMove) } ?? piece
        if kind == .pawn, move.to == enPassantTarget, captured == 0, move.from % 8 != move.to % 8 {
            next[move.to + (whiteToMove ? -8 : 8)] = 0
        }
        if kind == .king, abs(move.to - move.from) == 2 {
            let rookFrom = move.to > move.from ? move.from + 3 : move.from - 4
            let rookTo = move.to > move.from ? move.from + 1 : move.from - 1
            next[rookTo] = next[rookFrom]
            next[rookFrom] = 0
        }
        var rights = castlingRights
        if kind == .king { rights &= whiteToMove ? 0b1100 : 0b0011 }
        for (square, rook, flag): (Int, UInt8, UInt8) in [(0, 3, 2), (7, 3, 1), (56, 9, 8), (63, 9, 4)] {
            if (move.from == square && piece == rook) || (move.to == square && captured == rook) { rights &= ~flag }
        }
        let ep = kind == .pawn && abs(move.to - move.from) == 16 ? (move.from + move.to) / 2 : nil
        return ChessState(codes: next, whiteToMove: !whiteToMove, castlingRights: rights, enPassantTarget: ep,
                          halfmoveClock: kind == .pawn || captured != 0 ? 0 : halfmoveClock + 1,
                          fullmoveNumber: fullmoveNumber + (whiteToMove ? 0 : 1))
    }
}
