import Foundation

/// ChessUp's Bluetooth UART protocol. This implementation was written for HOS
/// Board from protocol facts in the following independently maintained clients:
///
/// - Khadim Fall's MIT-licensed ChessUp driver (589d43ad):
///   https://github.com/mono424/chessupdriver/tree/589d43ad2b5eb32b1bcdcca9db2b4909efe5d9bb/lib
/// - Bluecheese (0df95887), corroborating state requests, promotion and undo:
///   https://github.com/atomice1/bluecheese/blob/0df95887a59f5222dd021f67b5fab3832640aa31/src/lib/chessupboard.cpp
/// - The manufacturer's BLE utility, corroborating UART UUIDs:
///   https://github.com/Kevin-BryghtLabs/chessup-pc/blob/522bebe25cee588a0126f95fc1aae8d05ddefbd5/ChessupBLE.py
///
/// No third-party implementation code is incorporated. These are Bluetooth
/// commands; their use over a USB serial connection has not been established.
enum ChessUpProtocol {
    static let serviceUUID = "6E400001-B5A3-F393-E0A9-E50E24DCCA9E"
    static let writeUUID = "6E400002-B5A3-F393-E0A9-E50E24DCCA9E"
    static let notifyUUID = "6E400003-B5A3-F393-E0A9-E50E24DCCA9E"

    /// Read the board's current resolved chess position without changing it.
    static let positionRequest = Data([0x67, 0x00])
}

enum ChessUpEvent: Equatable {
    case position(BoardPosition)
    case requestPosition
    case ack(Data)
    case invalid(String)
}

/// Decodes complete position snapshots, never reconstructing a position by
/// replaying move notifications. A missed or repeated move therefore cannot
/// corrupt the app's copy of the physical board.
///
/// The UART notifications can split or combine known frames. Unknown frames
/// have no general length prefix, so we discard their remaining notification
/// rather than search their payload for a byte resembling a position header.
struct ChessUpDecoder {
    private var pending: [UInt8] = []
    private static let maximumNotificationBytes = 4096
    private static let positionFrameBytes = 73

    /// Call on disconnect and before accepting a new connection's notifications.
    mutating func reset() {
        pending.removeAll(keepingCapacity: false)
    }

    mutating func receive(_ notification: Data) -> [ChessUpEvent] {
        guard !notification.isEmpty else { return [] }
        guard notification.count <= Self.maximumNotificationBytes else {
            reset()
            return [.invalid("ChessUp notification is too large.")]
        }
        pending.append(contentsOf: notification)
        var events: [ChessUpEvent] = []
        var offset = 0

        while offset < pending.count {
            let header = pending[offset]
            let length: Int
            switch header {
            case 0x67: length = Self.positionFrameBytes
            case 0xA3: length = 6
            case 0x97, 0x33, 0xB0: length = 2
            case 0xB8: length = 3
            case 0xB2: length = 17
            case 0xFD: length = 10
            case 0x22, 0x23, 0x24, 0xB1, 0xBB: length = 1
            case 0xBD:
                // The reference client identifies an undo by this header but
                // does not establish its payload length. Refresh, then discard
                // the remainder rather than interpreting an unknown payload.
                events.append(.requestPosition)
                reset()
                return events
            default:
                events.append(.invalid(String(format: "Unknown ChessUp message 0x%02X.", header)))
                reset()
                return events
            }

            guard pending.count - offset >= length else { break }
            let frame = pending[offset..<(offset + length)]
            switch header {
            case 0x67:
                guard let position = Self.position(from: frame) else {
                    events.append(.invalid("ChessUp returned an invalid position."))
                    reset()
                    return events
                }
                events.append(.position(position))
            case 0xA3:
                guard frame[frame.startIndex + 1] == 0x35,
                      frame.dropFirst(2).allSatisfy({ $0 < 8 }) else {
                    events.append(.invalid("ChessUp returned an invalid move notification."))
                    reset()
                    return events
                }
                events.append(.ack(Data([0x21])))
                events.append(.requestPosition)
            case 0x97:
                guard (1...4).contains(frame[frame.startIndex + 1]) else {
                    events.append(.invalid("ChessUp returned an invalid promotion notification."))
                    reset()
                    return events
                }
                events.append(.ack(Data([0x23])))
                events.append(.requestPosition)
            case 0xB0:
                guard frame[frame.startIndex + 1] <= 1 else {
                    events.append(.invalid("ChessUp returned an invalid starting-position status."))
                    reset()
                    return events
                }
                if frame[frame.startIndex + 1] == 1 {
                    events.append(.requestPosition)
                }
            case 0xB1:
                events.append(.requestPosition)
            case 0xFD:
                guard frame[frame.startIndex + 1] == 0xFD else {
                    events.append(.invalid("ChessUp returned an invalid raw-state notification."))
                    reset()
                    return events
                }
                // Raw occupancy has no piece identities. Never emit it as a
                // BoardPosition, even if a different client enabled the stream.
                break
            default:
                // Acknowledgments, device information, charge state, and touch
                // events contain no complete board position.
                break
            }
            offset += length
        }

        if offset > 0 {
            pending.removeFirst(offset)
        }
        // All recognized incomplete frames are shorter than a full snapshot,
        // so pending remains bounded independently of the connection's lifetime.
        return events
    }

    private static func position(from frame: ArraySlice<UInt8>) -> BoardPosition? {
        guard frame.count == positionFrameBytes else { return nil }
        let start = frame.startIndex
        var codes: [UInt8] = []
        codes.reserveCapacity(64)
        for byte in frame[(start + 1)..<(start + 65)] {
            let code: UInt8
            switch byte {
            case 0x40: code = 0
            case 0: code = 6
            case 1: code = 3
            case 2: code = 4
            case 3: code = 5
            case 4: code = 2
            case 5: code = 1
            case 8: code = 12
            case 9: code = 9
            case 10: code = 10
            case 11: code = 11
            case 12: code = 8
            case 13: code = 7
            default: return nil
            }
            codes.append(code)
        }
        // Turn and castling flags are defined boolean fields. Validate them to
        // catch framing damage, but BoardPosition intentionally stores only the
        // placement. EP and move counters are left uninterpreted.
        guard frame[(start + 65)..<(start + 70)].allSatisfy({ $0 <= 1 }) else { return nil }
        return BoardPosition(codes: codes)
    }
}
