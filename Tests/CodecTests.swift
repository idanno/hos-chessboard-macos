import Foundation

@main
struct CodecTests {
    static func main() throws {
        // Exact payloads from captures/live-calibration-2026-10-14.jsonl.
        // Keep the regression fixtures self-contained so tests need no hardware.
        let initial = try decode("432551346666666600000000000000000000000000000000cccccccca98bb79a")
        let pawnLifted = try decode("432551346666606600000000000000000000000000000000cccccccca98bb79a")
        let e2e4 = try decode("432551346666606600000000000006000000000000000000cccccccca98bb79a")
        let knightLifted = try decode("432551346666606600000000000006000000000000000000cccccccca98bb790")
        let g8f6 = try decode("43255134666660660000000000000600000000000000a000cccccccca98bb790")

        try check(initial.codes == [3,4,5,2,1,5,4,3,6,6,6,6,6,6,6,6]
                  + Array(repeating: 0, count: 32)
                  + [12,12,12,12,12,12,12,12,9,10,11,8,7,11,10,9],
                  "Initial capture decodes every nibble in native square order")
        try check(initial.placement == "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR",
                  "Initial capture produces correctly oriented placement")
        try check(initial.whiteCount == 16 && initial.blackCount == 16, "Initial piece counts")
        try check(initial[4] == BoardPiece(kind: .king, isWhite: true), "e1 is the white king")
        try check(initial[60] == BoardPiece(kind: .king, isWhite: false), "e8 is the black king")
        try check(initial[16] == nil, "Empty square has no piece")
        try check(initial[-1] == nil && initial[64] == nil, "Out of range lookup is safe")

        try check(pawnLifted.changedIndices(from: initial) == [12], "Pawn lift changes e2 only")
        try check(pawnLifted.whiteCount == 15, "A lifted piece is absent from the live position")
        try check(e2e4.changedIndices(from: pawnLifted) == [28], "Pawn placement changes e4 only")
        // The calibrated square LED command is 100 + the native square index.
        try check(e2e4.changedIndices(from: pawnLifted).map { 100 + $0 } == [128],
                  "Recorded e4 placement selects the calibrated LED byte 128")
        try check(e2e4.changedIndices(from: initial) == [12, 28], "e2-e4 uses native indices")
        try check(e2e4[12] == nil && e2e4[28] == BoardPiece(kind: .pawn, isWhite: true),
                  "Moved pawn retains its identity")
        try check(e2e4.placement == "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR",
                  "e2-e4 placement compresses empty runs")
        try check(knightLifted.changedIndices(from: e2e4) == [62], "Knight lift changes g8 only")
        try check(knightLifted.blackCount == 15, "Black piece count handles lift")
        try check(g8f6.changedIndices(from: knightLifted) == [45], "Knight placement changes f6 only")
        try check(g8f6.changedIndices(from: e2e4) == [45, 62], "g8-f6 changes both native squares")
        try check(g8f6[45] == BoardPiece(kind: .knight, isWhite: false) && g8f6[62] == nil,
                  "Moved black knight retains its identity")
        try check(g8f6.placement == "rnbqkb1r/pppppppp/5n2/8/4P3/8/PPPP1PPP/RNBQKBNR",
                  "Final recorded position matches independently verified placement")
        try check(g8f6.changedIndices(from: g8f6).isEmpty, "Duplicate reports have no changes")
        try check(initial == initial && initial != e2e4, "Position equality includes square contents")

        let origin = CGPoint(x: BoardInput.rankLabelWidth, y: BoardInput.boardTopPadding)
        try check(BoardInput.square(at: CGPoint(x: 47, y: 32), origin: origin, cell: 50, flipped: false) == 56, "Drag top-left is a8")
        try check(BoardInput.square(at: CGPoint(x: 397, y: 382), origin: origin, cell: 50, flipped: false) == 7, "Drag bottom-right is h1")
        try check(BoardInput.square(at: CGPoint(x: 247, y: 182), origin: origin, cell: 50, flipped: false) == 36, "Drag target e5")
        try check(BoardInput.square(at: CGPoint(x: 47, y: 32), origin: origin, cell: 50, flipped: true) == 7, "Flipped drag top-left is h1")
        try check(BoardInput.square(at: CGPoint(x: 397, y: 382), origin: origin, cell: 50, flipped: true) == 56, "Flipped drag bottom-right is a8")
        for point in [CGPoint(x: 21, y: 20), CGPoint(x: 30, y: 6), CGPoint(x: 422, y: 20), CGPoint(x: 30, y: 407)] {
            try check(BoardInput.square(at: point, origin: origin, cell: 50, flipped: false) == nil, "Drops outside playing squares rejected")
        }
        try testAllPieces()
        try testMalformedReports()
        try testSquareNamesAndCompression()
        print("PASS: BoardPosition codec, recorded moves, malformed reports, FEN, and native square indices")
    }

    static func testAllPieces() throws {
        let kinds: [PieceKind] = [.king, .queen, .rook, .knight, .bishop, .pawn]
        let symbols = ["♚", "♛", "♜", "♞", "♝", "♟"]
        let letters = ["K", "Q", "R", "N", "B", "P", "k", "q", "r", "n", "b", "p"]
        let position = try position(codes: Array(UInt8(1)...UInt8(12)) + Array(repeating: 0, count: 52))
        for index in 0..<12 {
            let piece = position[index]
            try check(piece?.kind == kinds[index % 6], "Piece code \(index + 1) kind")
            try check(piece?.isWhite == (index < 6), "Piece code \(index + 1) color")
            try check(piece?.fen == letters[index], "Piece code \(index + 1) FEN letter")
            try check(piece?.symbol == symbols[index % 6], "Filled glyph for code \(index + 1)")
            try check(piece?.name == "\(index < 6 ? "White" : "Black") \(kinds[index % 6].rawValue)",
                      "Accessible name includes color and kind")
        }
        try check(position.whiteCount == 6 && position.blackCount == 6, "All recognized codes are counted")
    }

    static func testMalformedReports() throws {
        for count in [0, 1, 16, 31, 33, 64] {
            try check(BoardPosition(report: Array(repeating: 0, count: count)) == nil,
                      "Reject report length \(count)")
        }
        var clock = Array(repeating: UInt8(0), count: 32)
        clock[0] = 0xff
        try check(BoardPosition(report: clock) == nil, "Reject 32-byte clock/status report")
        for unknown: UInt8 in 13...15 {
            for byteIndex in [0, 15, 31] {
                for highNibble in [false, true] {
                    var report = Array(repeating: UInt8(0), count: 32)
                    report[byteIndex] = highNibble ? unknown << 4 : unknown
                    try check(BoardPosition(report: report) == nil,
                              "Reject unknown code \(unknown), byte \(byteIndex), high \(highNibble)")
                }
            }
        }
    }

    static func testSquareNamesAndCompression() throws {
        let expectedSquares = [(0, "a1"), (7, "h1"), (8, "a2"), (12, "e2"),
                               (28, "e4"), (45, "f6"), (56, "a8"), (62, "g8"), (63, "h8")]
        for (index, name) in expectedSquares {
            try check(BoardPosition.squareName(index) == name, "Square \(index) is \(name)")
        }
        let empty = try position(codes: Array(repeating: 0, count: 64))
        try check(empty.placement == "8/8/8/8/8/8/8/8", "Entire empty ranks compress to eight")
        try check(empty.whiteCount == 0 && empty.blackCount == 0, "Empty board counts")
        var sparseCodes = Array(repeating: UInt8(0), count: 64)
        sparseCodes[0] = 1
        sparseCodes[7] = 3
        sparseCodes[27] = 6
        sparseCodes[56] = 9
        sparseCodes[63] = 7
        let sparse = try position(codes: sparseCodes)
        try check(sparse.placement == "r6k/8/8/8/3P4/8/8/K6R", "FEN corners and middle empty runs")
        try check(!sparse.placement.contains(" "), "Placement never invents game metadata")
        try check(sparse.changedIndices(from: empty) == [0, 7, 27, 56, 63], "Diff covers index boundaries")
    }

    static func decode(_ hex: String) throws -> BoardPosition {
        let characters = Array(hex)
        guard characters.count.isMultiple(of: 2) else { throw Failure("Odd fixture hex length") }
        let bytes = try stride(from: 0, to: characters.count, by: 2).map { index -> UInt8 in
            guard let byte = UInt8(String(characters[index...index + 1]), radix: 16) else {
                throw Failure("Invalid fixture hex")
            }
            return byte
        }
        guard let position = BoardPosition(report: bytes) else { throw Failure("Fixture failed to decode") }
        return position
    }

    static func position(codes: [UInt8]) throws -> BoardPosition {
        guard codes.count == 64 else { throw Failure("Fixture requires 64 squares") }
        let bytes = stride(from: 0, to: 64, by: 2).map { codes[$0] | (codes[$0 + 1] << 4) }
        guard let position = BoardPosition(report: bytes) else { throw Failure("Synthetic fixture failed to decode") }
        return position
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        guard condition() else { throw Failure(message) }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
