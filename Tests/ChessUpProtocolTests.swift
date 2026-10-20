import Foundation

@main
struct ChessUpProtocolTests {
    static var checks = 0

    static func main() throws {
        try testPositionAndMapping()
        try testFragmentationAndCoalescing()
        try testNotifications()
        try testMalformedDataAndRecovery()
        print("PASS: \(checks) ChessUp protocol checks")
    }

    /// Synthetic protocol fixture, not a capture from the user's hardware.
    /// Piece bytes are independently listed in native a1...h8 order.
    static let startPieces: [UInt8] =
        [1, 2, 3, 4, 5, 3, 2, 1]
        + Array(repeating: UInt8(0), count: 8)
        + Array(repeating: UInt8(0x40), count: 32)
        + Array(repeating: UInt8(8), count: 8)
        + [9, 10, 11, 12, 13, 11, 10, 9]
    static let startPlacement = "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR"

    static func snapshot(_ pieces: [UInt8] = startPieces) -> Data {
        Data([0x67] + pieces + [0, 1, 1, 1, 1, 0xFF, 0, 1])
    }

    static func testPositionAndMapping() throws {
        var decoder = ChessUpDecoder()
        let initial = try position(in: decoder.receive(snapshot()))
        try check(initial.placement == startPlacement, "Starting placement and orientation")
        try check(initial.whiteCount == 16 && initial.blackCount == 16, "Piece counts")
        try check(initial[4] == BoardPiece(kind: .king, isWhite: true), "e1 white king")
        try check(initial[60] == BoardPiece(kind: .king, isWhite: false), "e8 black king")
        try check(ChessUpProtocol.positionRequest == Data([0x67, 0]), "Read-only request bytes")
        try check(ChessUpProtocol.serviceUUID == "6E400001-B5A3-F393-E0A9-E50E24DCCA9E",
                  "Service UUID")
        try check(ChessUpProtocol.writeUUID == "6E400002-B5A3-F393-E0A9-E50E24DCCA9E",
                  "Host write UUID")
        try check(ChessUpProtocol.notifyUUID == "6E400003-B5A3-F393-E0A9-E50E24DCCA9E",
                  "Board notification UUID")

        let wireCodes: [UInt8] = [0x40, 0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 13]
        let expectedCodes: [UInt8] = [0, 6, 3, 4, 5, 2, 1, 12, 9, 10, 11, 8, 7]
        let pieces = wireCodes + Array(repeating: UInt8(0x40), count: 64 - wireCodes.count)
        let allPieces = try position(in: decoder.receive(snapshot(pieces)))
        try check(Array(allPieces.codes.prefix(expectedCodes.count)) == expectedCodes,
                  "Every ChessUp piece maps to the canonical HOS code")

        var moved = startPieces
        moved[12] = 0x40
        moved[28] = 0
        let e4 = try position(in: decoder.receive(snapshot(moved)))
        try check(e4.changedIndices(from: initial) == [12, 28], "e2-e4 snapshot uses native indices")
        try check(e4.placement == "rnbqkbnr/pppppppp/8/8/4P3/8/PPPP1PPP/RNBQKBNR",
                  "e2-e4 snapshot orientation")
        try check(decoder.receive(snapshot(moved)) == [.position(e4)], "Repeated snapshot is harmless")
    }

    static func testFragmentationAndCoalescing() throws {
        let report = snapshot()
        for split in 1..<report.count {
            var decoder = ChessUpDecoder()
            try check(decoder.receive(Data(report.prefix(split))).isEmpty,
                      "Snapshot prefix \(split) waits for the full frame")
            let result = try position(in: decoder.receive(Data(report.dropFirst(split))))
            try check(result.placement == startPlacement, "Snapshot split \(split) reassembles")
        }
        var decoder = ChessUpDecoder()
        for byte in report.dropLast() {
            try check(decoder.receive(Data([byte])).isEmpty, "Bytewise snapshot stays pending")
        }
        let result = try position(in: decoder.receive(Data([report.last!])))
        try check(result.placement == startPlacement, "Bytewise snapshot completes once")
        let events = decoder.receive(Data([0x22, 0x23, 0x24]) + report + report)
        try check(events == [.position(result), .position(result)], "Coalesced acknowledgments and snapshots")

        // Dropping a connection must make a previous board's partial frame inert.
        try check(decoder.receive(Data(report.prefix(40))).isEmpty, "Partial previous connection")
        decoder.reset()
        try check(decoder.receive(report) == [.position(result)], "Reset discards stale partial state")
    }

    static func testNotifications() throws {
        let move = Data([0xA3, 0x35, 4, 1, 4, 3])
        let expected: [ChessUpEvent] = [.ack(Data([0x21])), .requestPosition]
        var decoder = ChessUpDecoder()
        try check(decoder.receive(move) == expected, "Move ack precedes snapshot request")
        try check(decoder.receive(move) == expected, "Repeated move still acknowledged")
        for split in 1..<move.count {
            decoder.reset()
            try check(decoder.receive(Data(move.prefix(split))).isEmpty, "Partial move waits")
            try check(decoder.receive(Data(move.dropFirst(split))) == expected, "Partial move completes")
        }
        for piece: UInt8 in 1...4 {
            try check(decoder.receive(Data([0x97, piece])) == [.ack(Data([0x23])), .requestPosition],
                      "Promotion \(piece) acknowledges and refreshes")
        }
        try check(decoder.receive(Data([0xB0, 0])).isEmpty, "Not at starting position is status only")
        try check(decoder.receive(Data([0xB0, 1])) == [.requestPosition], "Starting position refresh")
        try check(decoder.receive(Data([0xB1])) == [.requestPosition], "FEN-ready refresh")
        try check(decoder.receive(Data([0xBD, 0x67, 0xAA])) == [.requestPosition],
                  "Undo refreshes without interpreting an unspecified payload")

        // Side packets can contain bytes identical to protocol headers. Skip
        // their complete payload instead of treating these as nested messages.
        let info = Data([0xB2] + Array(repeating: UInt8(0x67), count: 16))
        let raw = Data([0xFD, 0xFD] + Array(repeating: UInt8(0x67), count: 8))
        let status = Data([0x33, 1, 0xB8, 0x67, 0xA3, 0xBB])
        let result = try position(in: decoder.receive(info + raw + status + snapshot()))
        try check(result.placement == startPlacement, "Known side packets cannot masquerade as positions")
        try check(decoder.receive(Data()).isEmpty, "Empty notification is harmless")
    }

    static func testMalformedDataAndRecovery() throws {
        var decoder = ChessUpDecoder()
        let allowed: Set<UInt8> = [0x40, 0, 1, 2, 3, 4, 5, 8, 9, 10, 11, 12, 13]
        for code in UInt8.min...UInt8.max where !allowed.contains(code) {
            var malformed = snapshot()
            malformed[32] = code
            try check(isInvalid(decoder.receive(malformed)), "Reject unknown piece code \(code)")
        }
        for index in 65..<70 {
            var malformed = snapshot()
            malformed[index] = 2
            try check(isInvalid(decoder.receive(malformed)), "Reject malformed boolean field \(index)")
        }
        for bytes: [UInt8] in [
            [0xA3, 0x34, 4, 1, 4, 3],
            [0xA3, 0x35, 8, 1, 4, 3],
            [0xA3, 0x35, 4, 1, 4, 255],
            [0x97, 0],
            [0x97, 5],
            [0xB0, 2],
            [0xFD, 0xFC, 0, 0, 0, 0, 0, 0, 0, 0]
        ] {
            try check(isInvalid(decoder.receive(Data(bytes))), "Reject malformed message \(bytes)")
        }
        try check(isInvalid(decoder.receive(Data([0xFE]) + snapshot())),
                  "Unknown message's payload is never searched for a position")
        try check(isInvalid(decoder.receive(Data(repeating: 0x67, count: 4097))),
                  "Oversized notification is rejected without buffering")

        let good = try position(in: decoder.receive(snapshot()))
        try check(good.placement == startPlacement, "Next complete known notification recovers")
        try check(decoder.receive(Data(snapshot().prefix(72))).isEmpty,
                  "73-byte snapshot does not complete at the legacy driver's incorrect 72-byte length")
        decoder.reset()
        try check(decoder.receive(snapshot()) == [.position(good)], "Recovery after incomplete-frame reset")
    }

    static func position(in events: [ChessUpEvent]) throws -> BoardPosition {
        guard events.count == 1, case .position(let position) = events[0] else {
            throw Failure("Expected exactly one position, received \(events)")
        }
        return position
    }

    static func isInvalid(_ events: [ChessUpEvent]) -> Bool {
        guard events.count == 1, case .invalid = events[0] else { return false }
        return true
    }

    static func check(_ condition: @autoclosure () -> Bool, _ message: String) throws {
        checks += 1
        guard condition() else { throw Failure(message) }
    }

    struct Failure: Error, CustomStringConvertible {
        let description: String
        init(_ description: String) { self.description = description }
    }
}
