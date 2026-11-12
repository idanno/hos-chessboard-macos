import Foundation

/// Versioned user-client payload shared with Drivers/Shared/HOSUSBProtocol.h.
/// Decode explicitly so a mismatched driver cannot supply a truncated position.
struct HOSUSBReport: Equatable {
    static let byteCount = 72
    let sequence: UInt64
    let status: UInt32
    let outputStatus: UInt32
    let connected: Bool
    let valid: Bool
    let bytes: [UInt8]

    init?(data: Data) {
        guard data.count == Self.byteCount else { return nil }
        let buffer = Array(data)
        func integer(_ offset: Int, _ count: Int) -> UInt64 {
            (0..<count).reduce(0) { $0 | UInt64(buffer[offset + $1]) << ($1 * 8) }
        }
        guard integer(0, 4) == 1, integer(4, 4) == UInt64(Self.byteCount) else { return nil }
        let flags = integer(20, 4), length = integer(24, 4)
        guard flags & ~UInt64(7) == 0, length <= 32 else { return nil }
        sequence = integer(8, 8)
        status = UInt32(integer(16, 4))
        outputStatus = UInt32(integer(28, 4))
        connected = flags & 1 != 0
        valid = flags & 2 != 0
        guard !valid || length == 32 else { return nil }
        bytes = Array(buffer[32..<(32 + Int(length))])
    }
}
