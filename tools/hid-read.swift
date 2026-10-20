import Foundation
import IOKit.hid

func emit(_ object: [String: Any]) {
    var record = object
    record["timestamp"] = ISO8601DateFormatter().string(from: Date())
    if let data = try? JSONSerialization.data(withJSONObject: record, options: [.sortedKeys]) {
        FileHandle.standardOutput.write(data)
        FileHandle.standardOutput.write(Data([10]))
    }
}

final class Capture {
    var previous: [UInt8]?
    let symbols = Array(".KQRNBPkqrnbp")
    func accept(_ bytes: [UInt8], reportID: UInt32, source: String) {
        let hex = bytes.map { String(format: "%02x", $0) }.joined()
        guard bytes.count == 32, bytes.first != 0xff else {
            emit(["event": "other_report", "report_id": reportID, "source": source, "hex": hex])
            return
        }
        let squares = bytes.flatMap { [$0 & 15, $0 >> 4] }
        guard squares != previous else { return }
        let changes: [[String: Any]] = squares.indices.compactMap { i in
            guard let previous = previous, previous[i] != squares[i] else { return nil }
            return ["index": i, "from": previous[i], "to": squares[i]]
        }
        let rows = (0..<8).map { row in
            String(squares[(row * 8)..<(row * 8 + 8)].map { code in
                Int(code) < symbols.count ? symbols[Int(code)] : Character("?")
            })
        }
        emit(["event": "position", "report_id": reportID, "source": source,
              "hex": hex, "squares": squares, "rows": rows, "changes": changes])
        previous = squares
    }
}

let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
let matching: [String: Any] = [kIOHIDVendorIDKey: 0x0925, kIOHIDProductIDKey: 0x1010,
                              kIOHIDPrimaryUsagePageKey: 0xff00, kIOHIDPrimaryUsageKey: 0xff01]
IOHIDManagerSetDeviceMatching(manager, matching as CFDictionary)
let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
guard devices.count == 1, let device = devices.first else {
    emit(["event": "error", "message": "Expected exactly one matching ZMARTFUN board", "count": devices.count])
    exit(1)
}
let status = IOHIDDeviceOpen(device, IOOptionBits(kIOHIDOptionsTypeNone))
guard status == kIOReturnSuccess else {
    emit(["event": "error", "message": "IOHIDDeviceOpen failed", "status": String(format: "0x%08x", status)])
    exit(1)
}
let size = (IOHIDDeviceGetProperty(device, kIOHIDMaxInputReportSizeKey as CFString) as? NSNumber)?.intValue ?? 32
guard size > 0 && size <= 4096 else {
    emit(["event": "error", "message": "Unexpected input report size", "size": size])
    IOHIDDeviceClose(device, 0)
    exit(1)
}
let capture = Capture()
let context = Unmanaged.passUnretained(capture).toOpaque()
let buffer = UnsafeMutablePointer<UInt8>.allocate(capacity: size)
buffer.initialize(repeating: 0, count: size)
let callback: IOHIDReportCallback = { context, result, _, _, reportID, report, reportLength in
    guard let context = context else { return }
    guard result == kIOReturnSuccess else {
        emit(["event": "error", "message": "Input report failed", "status": String(format: "0x%08x", result)])
        return
    }
    let capture = Unmanaged<Capture>.fromOpaque(context).takeUnretainedValue()
    capture.accept(Array(UnsafeBufferPointer(start: report, count: reportLength)), reportID: reportID, source: "callback")
}
IOHIDDeviceRegisterInputReportCallback(device, buffer, size, callback, context)
IOHIDDeviceRegisterRemovalCallback(device, { _, _, _ in
    emit(["event": "disconnected"])
    CFRunLoopStop(CFRunLoopGetCurrent())
}, nil)
IOHIDDeviceScheduleWithRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
emit(["event": "listening", "vendor_id": 0x0925, "product_id": 0x1010,
      "input_report_size": size, "maximum_seconds": 1200, "output_commands_sent": false])
CFRunLoopRunInMode(CFRunLoopMode.defaultMode, 1200, false)
IOHIDDeviceUnscheduleFromRunLoop(device, CFRunLoopGetCurrent(), CFRunLoopMode.defaultMode.rawValue)
IOHIDDeviceClose(device, 0)
buffer.deinitialize(count: size)
buffer.deallocate()
emit(["event": "stopped"])
