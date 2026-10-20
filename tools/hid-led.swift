import Foundation
import IOKit.hid

// Exercise a single known HOS LED command, then clear the board's LEDs.
func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(1)
}
let args = CommandLine.arguments
if args.count != 2 || args[1] == "--help" {
    print("Usage: hid-led <square|clear>\nExample: hid-led e4\nLights the selected square for 15 seconds, then clears all LEDs.")
    exit(args.count == 2 && args[1] == "--help" ? 0 : 2)
}
let square = args[1].lowercased()
let letters = Array("abcdefgh")
let chars = Array(square)
var command: UInt8 = 186
if square != "clear" {
    guard chars.count == 2, let file = letters.firstIndex(of: chars[0]),
          let rank = chars[1].wholeNumberValue, (1...8).contains(rank) else { fail("Invalid square: \(square)") }
    command = UInt8(100 + 8 * (rank - 1) + file)
}
let manager = IOHIDManagerCreate(kCFAllocatorDefault, 0)
IOHIDManagerSetDeviceMatching(manager, [kIOHIDVendorIDKey: 0x0925, kIOHIDProductIDKey: 0x1010,
                                      kIOHIDPrimaryUsagePageKey: 0xff00, kIOHIDPrimaryUsageKey: 0xff01] as CFDictionary)
let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
guard devices.count == 1, let device = devices.first else { fail("Expected exactly one matching board") }
let opened = IOHIDDeviceOpen(device, 0)
guard opened == kIOReturnSuccess else { fail(String(format: "Open failed: 0x%08x", opened)) }
func send(_ byte: UInt8) -> IOReturn {
    var byte = byte
    return IOHIDDeviceSetReport(device, kIOHIDReportTypeOutput, 0, &byte, 1)
}
let cleared = send(186)
guard cleared == kIOReturnSuccess else {
    IOHIDDeviceClose(device, 0)
    fail(String(format: "Clear failed: 0x%08x", cleared))
}
if square != "clear" {
    Thread.sleep(forTimeInterval: 0.1)
    let result = send(command)
    guard result == kIOReturnSuccess else {
        _ = send(186)
        IOHIDDeviceClose(device, 0)
        fail(String(format: "LED command failed: 0x%08x", result))
    }
    FileHandle.standardOutput.write(Data("Sent LED command for \(square), byte \(command). Clearing in 15 seconds.\n".utf8))
    Thread.sleep(forTimeInterval: 15)
    let result2 = send(186)
    IOHIDDeviceClose(device, 0)
    guard result2 == kIOReturnSuccess else { fail(String(format: "Final clear failed: 0x%08x", result2)) }
    print("LEDs cleared successfully.")
} else {
    IOHIDDeviceClose(device, 0)
    print("LEDs cleared successfully.")
}
