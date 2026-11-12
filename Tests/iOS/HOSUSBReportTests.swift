import XCTest
@testable import HOSBoard

final class HOSUSBReportTests: XCTestCase {
    // Exact 32-byte position captured from the physical HOS board during the
    // October 14 calibration, wrapped in the driver/user-client ABI below.
    private let initialPayload: [UInt8] = [
        0x43, 0x25, 0x51, 0x34, 0x66, 0x66, 0x66, 0x66,
        0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0,
        0xcc, 0xcc, 0xcc, 0xcc, 0xa9, 0x8b, 0xb7, 0x9a
    ]

    private func snapshot(sequence: UInt64 = 0x0102030405060708,
                          status: UInt32 = 0, outputStatus: UInt32 = 0, flags: UInt32 = 3,
                          length: UInt32 = 32, payload: [UInt8]? = nil) -> Data {
        var data = Data(repeating: 0, count: 72)
        write(1, at: 0, bytes: 4, into: &data)
        write(72, at: 4, bytes: 4, into: &data)
        write(sequence, at: 8, bytes: 8, into: &data)
        write(UInt64(status), at: 16, bytes: 4, into: &data)
        write(UInt64(flags), at: 20, bytes: 4, into: &data)
        write(UInt64(length), at: 24, bytes: 4, into: &data)
        write(UInt64(outputStatus), at: 28, bytes: 4, into: &data)
        let report = payload ?? initialPayload
        for (offset, byte) in report.prefix(32).enumerated() { data[32 + offset] = byte }
        return data
    }

    private func write(_ value: UInt64, at offset: Int, bytes: Int, into data: inout Data) {
        for index in 0..<bytes { data[offset + index] = UInt8(truncatingIfNeeded: value >> (index * 8)) }
    }

    func testCalibratedStartingBoardSurvivesUserClientEnvelope() throws {
        let report = try XCTUnwrap(HOSUSBReport(data: snapshot()))
        XCTAssertEqual(report.sequence, 0x0102030405060708)
        XCTAssertEqual(report.status, 0)
        XCTAssertEqual(report.outputStatus, 0)
        XCTAssertTrue(report.connected)
        XCTAssertTrue(report.valid)
        XCTAssertEqual(report.bytes, initialPayload)
        let position = try XCTUnwrap(BoardPosition(report: report.bytes))
        XCTAssertEqual(position.placement, "rnbqkbnr/pppppppp/8/8/8/8/PPPPPPPP/RNBQKBNR")
        XCTAssertEqual(position.whiteCount, 16)
        XCTAssertEqual(position.blackCount, 16)
    }

    func testEnvelopeRejectsTruncationTrailingDataAndWrongABI() {
        let good = snapshot()
        for size in [0, 1, 31, 32, 64, 71] {
            XCTAssertNil(HOSUSBReport(data: Data(good.prefix(size))), "Length \(size)")
        }
        XCTAssertNil(HOSUSBReport(data: good + Data([0])))
        for version: UInt64 in [0, 2, UInt64(UInt32.max)] {
            var changed = good
            write(version, at: 0, bytes: 4, into: &changed)
            XCTAssertNil(HOSUSBReport(data: changed), "ABI version \(version)")
        }
        for size: UInt64 in [0, 32, 64, 71, 73, UInt64(UInt32.max)] {
            var changed = good
            write(size, at: 4, bytes: 4, into: &changed)
            XCTAssertNil(HOSUSBReport(data: changed), "Declared size \(size)")
        }
    }

    func testUnknownFlagsAndInvalidReportLengthsAreRejected() {
        for flags: UInt32 in [8, 0x100, UInt32.max] {
            XCTAssertNil(HOSUSBReport(data: snapshot(flags: flags)), "Flags \(flags)")
        }
        for length: UInt32 in [33, 64, UInt32.max] {
            XCTAssertNil(HOSUSBReport(data: snapshot(length: length)), "Report length \(length)")
            XCTAssertNil(HOSUSBReport(data: snapshot(flags: 1, length: length)))
        }
        for length: UInt32 in [0, 1, 31] {
            XCTAssertNil(HOSUSBReport(data: snapshot(flags: 3, length: length)), "A valid report must contain all 32 bytes")
        }
    }

    func testInvalidAndReadErrorSnapshotsRemainDistinctAtSameSequence() throws {
        let valid = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42)))
        let invalid = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42, flags: 1)))
        let readError = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42, status: 0xe00002bc, flags: 1)))
        XCTAssertEqual(valid.sequence, invalid.sequence)
        XCTAssertEqual(valid.sequence, readError.sequence)
        XCTAssertTrue(invalid.connected)
        XCTAssertFalse(invalid.valid)
        XCTAssertEqual(invalid.status, 0)
        XCTAssertFalse(readError.valid)
        XCTAssertEqual(readError.status, 0xe00002bc)
        XCTAssertNotEqual(valid, invalid, "A lost-validity notification must invalidate the cached board even without a new position sequence")
        XCTAssertNotEqual(invalid, readError, "A newly reported USB error must not be suppressed as a duplicate")
        XCTAssertEqual(readError, HOSUSBReport(data: snapshot(sequence: 42, status: 0xe00002bc, flags: 1)))
    }

    func testWaitingAndDisconnectedSnapshotsHaveNoPosition() throws {
        let waiting = try XCTUnwrap(HOSUSBReport(data: snapshot(flags: 1, length: 0)))
        XCTAssertTrue(waiting.connected)
        XCTAssertFalse(waiting.valid)
        XCTAssertTrue(waiting.bytes.isEmpty)
        XCTAssertNil(BoardPosition(report: waiting.bytes))
        let disconnected = try XCTUnwrap(HOSUSBReport(data: snapshot(flags: 0, length: 0)))
        XCTAssertFalse(disconnected.connected)
        XCTAssertFalse(disconnected.valid)
        XCTAssertTrue(disconnected.bytes.isEmpty)
        XCTAssertNotEqual(waiting, disconnected)
    }

    func testAsynchronousLEDFailurePreservesValidSensorPosition() throws {
        let normal = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42)))
        let failedLEDs = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42, outputStatus: 0xe00002bc)))
        XCTAssertEqual(failedLEDs.sequence, normal.sequence)
        XCTAssertEqual(failedLEDs.status, 0)
        XCTAssertEqual(failedLEDs.outputStatus, 0xe00002bc)
        XCTAssertTrue(failedLEDs.connected)
        XCTAssertTrue(failedLEDs.valid)
        XCTAssertEqual(failedLEDs.bytes, normal.bytes)
        XCTAssertNotNil(BoardPosition(report: failedLEDs.bytes))
        XCTAssertNotEqual(normal, failedLEDs, "An asynchronous LED error must not be suppressed by an unchanged position sequence")
        let failedInput = try XCTUnwrap(HOSUSBReport(data: snapshot(sequence: 42, status: 0xe00002bc, outputStatus: 0xe00002bc, flags: 1)))
        XCTAssertFalse(failedInput.valid)
        XCTAssertEqual(failedInput.status, 0xe00002bc)
        XCTAssertEqual(failedInput.outputStatus, 0xe00002bc)
        XCTAssertNotEqual(failedInput, failedLEDs, "Input validity and errors must still be decoded independently")
    }

    func testClockAndMalformedPieceReportsAreNeverBoardPositions() throws {
        var clock = [UInt8](repeating: 0, count: 32)
        clock[0] = 0xff
        clock[1] = 0xca
        let clockReport = try XCTUnwrap(HOSUSBReport(data: snapshot(payload: clock)))
        XCTAssertNil(BoardPosition(report: clockReport.bytes), "A well-formed ABI envelope must not turn clock traffic into a board")
        var malformed = initialPayload
        malformed[14] = 0x0d
        let malformedReport = try XCTUnwrap(HOSUSBReport(data: snapshot(payload: malformed)))
        XCTAssertNil(BoardPosition(report: malformedReport.bytes))
    }
}
