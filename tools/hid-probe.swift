#!/usr/bin/env swift
// Metadata-only HID inventory. This tool deliberately never opens a HID device,
// installs an input callback, reads reports, or sends output/feature reports.
// A matching USB identity is evidence of a connected device, not protocol support.

import Foundation
import IOKit.hid

struct Options {
    var vendor: Int?
    var product: Int?
}

let usage = """
Usage: hid-probe [--vendor VID] [--product PID]

List macOS HID metadata as JSON without opening devices or reading input.
VID/PID accept decimal or hexadecimal with a 0x prefix; range is 0...65535.
Example: hid-probe --vendor 0x0925 --product 0x1010

This tool has no watch, report-read, or report-write mode.
"""

func fail(_ message: String, code: Int32 = 2) -> Never {
    FileHandle.standardError.write(Data((message + "\n").utf8))
    exit(code)
}

func parseID(_ argument: String, option: String) -> Int {
    let hexadecimal = argument.lowercased().hasPrefix("0x")
    let digits = hexadecimal ? String(argument.dropFirst(2)) : argument
    let allowed = hexadecimal ? "0123456789abcdefABCDEF" : "0123456789"
    guard !digits.isEmpty,
          digits.allSatisfy({ allowed.contains($0) }),
          let value = Int(digits, radix: hexadecimal ? 16 : 10),
          (0...65535).contains(value) else {
        fail("Invalid \(option) value: \(argument). Expected 0...65535 or 0x0000...0xffff.")
    }
    return value
}

func parseOptions() -> Options {
    var options = Options()
    var index = 1
    let arguments = CommandLine.arguments
    while index < arguments.count {
        let option = arguments[index]
        if option == "--help" || option == "-h" {
            print(usage)
            exit(0)
        }
        guard option == "--vendor" || option == "--product" else {
            fail("Unknown option: \(option)\n\(usage)")
        }
        guard index + 1 < arguments.count else {
            fail("Missing value for \(option).\n\(usage)")
        }
        let value = parseID(arguments[index + 1], option: option)
        if option == "--vendor" {
            guard options.vendor == nil else { fail("--vendor may be supplied only once.") }
            options.vendor = value
        } else {
            guard options.product == nil else { fail("--product may be supplied only once.") }
            options.product = value
        }
        index += 2
    }
    return options
}

func property(_ device: IOHIDDevice, _ key: String) -> AnyObject? {
    IOHIDDeviceGetProperty(device, key as CFString)
}

func integer(_ device: IOHIDDevice, _ key: String) -> Int? {
    (property(device, key) as? NSNumber)?.intValue
}

func textProperty(_ device: IOHIDDevice, _ key: String) -> Any {
    (property(device, key) as? String).map { $0 as Any } ?? NSNull()
}

func optionalInteger(_ number: Int?) -> Any {
    number.map { $0 as Any } ?? NSNull()
}

func hexadecimal(_ number: Int?) -> Any {
    number.map { String(format: "0x%04x", $0) as Any } ?? NSNull()
}

func metadata(_ device: IOHIDDevice) -> [String: Any] {
    let vendor = integer(device, kIOHIDVendorIDKey)
    let product = integer(device, kIOHIDProductIDKey)
    let usagePage = integer(device, kIOHIDPrimaryUsagePageKey)
    let usage = integer(device, kIOHIDPrimaryUsageKey)
    let descriptor = property(device, kIOHIDReportDescriptorKey) as? Data
    return [
        "manufacturer": textProperty(device, kIOHIDManufacturerKey),
        "product": textProperty(device, kIOHIDProductKey),
        "transport": textProperty(device, kIOHIDTransportKey),
        "vendor_id": optionalInteger(vendor),
        "vendor_id_hex": hexadecimal(vendor),
        "product_id": optionalInteger(product),
        "product_id_hex": hexadecimal(product),
        "usage_page": optionalInteger(usagePage),
        "usage_page_hex": hexadecimal(usagePage),
        "usage": optionalInteger(usage),
        "usage_hex": hexadecimal(usage),
        "max_input_report_size": optionalInteger(integer(device, kIOHIDMaxInputReportSizeKey)),
        "max_output_report_size": optionalInteger(integer(device, kIOHIDMaxOutputReportSizeKey)),
        "max_feature_report_size": optionalInteger(integer(device, kIOHIDMaxFeatureReportSizeKey)),
        "report_descriptor_bytes": optionalInteger(descriptor?.count),
        "report_descriptor_hex": descriptor.map { data in
            data.map { String(format: "%02x", $0) }.joined() as Any
        } ?? NSNull(),
    ]
}

let options = parseOptions()
let manager = IOHIDManagerCreate(kCFAllocatorDefault, IOOptionBits(kIOHIDOptionsTypeNone))
var matching: [String: Any] = [:]
if let vendor = options.vendor { matching[kIOHIDVendorIDKey] = vendor }
if let product = options.product { matching[kIOHIDProductIDKey] = product }

// Setting the matching dictionary enumerates metadata. Do not call
// IOHIDManagerOpen or IOHIDDeviceOpen: opening is unnecessary for this inventory.
IOHIDManagerSetDeviceMatching(manager, matching.isEmpty ? nil : matching as CFDictionary)
let devices = IOHIDManagerCopyDevices(manager) as? Set<IOHIDDevice> ?? []
let inventory = devices.map(metadata).sorted {
    let lhs = String(describing: $0["vendor_id_hex"]!) + ":" +
        String(describing: $0["product_id_hex"]!) + ":" +
        String(describing: $0["product"]!) + ":" + String(describing: $0["usage_hex"]!)
    let rhs = String(describing: $1["vendor_id_hex"]!) + ":" +
        String(describing: $1["product_id_hex"]!) + ":" +
        String(describing: $1["product"]!) + ":" + String(describing: $1["usage_hex"]!)
    return lhs < rhs
}
let result: [String: Any] = [
    "schema_version": 1,
    "mode": "metadata_only",
    "devices_opened": false,
    "input_events_subscribed": false,
    "filter": [
        "vendor_id": optionalInteger(options.vendor),
        "product_id": optionalInteger(options.product),
    ],
    "device_count": inventory.count,
    "devices": inventory,
]
do {
    let output = try JSONSerialization.data(withJSONObject: result, options: [.prettyPrinted, .sortedKeys])
    FileHandle.standardOutput.write(output)
    FileHandle.standardOutput.write(Data("\n".utf8))
} catch {
    fail("Could not encode HID metadata: \(error)", code: 1)
}
